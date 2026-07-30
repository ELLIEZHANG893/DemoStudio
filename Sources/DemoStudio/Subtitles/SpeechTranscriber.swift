import AVFoundation
import Foundation
import Speech

/// Turns a finished recording's narration into timed subtitle cues via Apple's speech
/// recognizer (on-device when available, otherwise network).
final class SpeechTranscriber {
    private static let preferredLocaleIdentifiers = ["zh-CN", "zh-Hans", "en-US", "en-GB"]

    private let chunkDuration: TimeInterval = 45
    private let chunkOverlap: TimeInterval = 0.5
    private let recognitionTimeout: TimeInterval = 90

    func transcribe(
        videoURL: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> [SubtitleSegment] {
        let asset = AVURLAsset(url: videoURL)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard !audioTracks.isEmpty else {
            throw RecordingError.subtitleEmpty
        }

        guard let recognizer = Self.makeRecognizer() else {
            throw RecordingError.speechRecognizerUnavailable
        }
        guard recognizer.isAvailable else {
            throw RecordingError.speechRecognizerUnavailable
        }

        let workDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DemoStudio-Subtitles-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDirectory) }

        let fullAudioURL = workDirectory.appendingPathComponent("full.m4a")
        try await AudioExtractor.extractM4A(from: videoURL, to: fullAudioURL)

        let audioAsset = AVURLAsset(url: fullAudioURL)
        let duration = try await audioAsset.load(.duration)
        let totalSeconds = max(0.1, CMTimeGetSeconds(duration))

        var words: [SubtitleSegment] = []
        var cursor: TimeInterval = 0
        var chunkIndex = 0

        while cursor < totalSeconds - 0.05 {
            let end = min(cursor + chunkDuration, totalSeconds)
            let range = CMTimeRange(
                start: CMTime(seconds: cursor, preferredTimescale: 600),
                end: CMTime(seconds: end, preferredTimescale: 600)
            )

            let chunkURL = workDirectory.appendingPathComponent("chunk-\(chunkIndex).m4a")
            try await AudioExtractor.extractM4A(from: videoURL, timeRange: range, to: chunkURL)

            let chunkWords = try await recognizeFile(
                at: chunkURL,
                recognizer: recognizer,
                timeOffset: cursor
            )
            words.append(contentsOf: chunkWords)

            chunkIndex += 1
            progress(min(0.95, end / totalSeconds))

            if end >= totalSeconds { break }
            cursor = end - chunkOverlap
        }

        progress(1)

        let cues = SubtitleFormatting.makeCues(from: dedupeOverlapping(words))
        if !cues.isEmpty { return cues }

        // Some locales return timing only on the full string; fall back to one cue per chunk.
        return fallbackCues(from: words)
    }

    // MARK: - Recognition

    private func recognizeFile(
        at url: URL,
        recognizer: SFSpeechRecognizer,
        timeOffset: TimeInterval
    ) async throws -> [SubtitleSegment] {
        if recognizer.supportsOnDeviceRecognition {
            do {
                return try await runRecognition(
                    at: url,
                    recognizer: recognizer,
                    timeOffset: timeOffset,
                    requiresOnDevice: true
                )
            } catch RecordingError.speechRecognitionFailed {
                // On-device language packs are often missing even when supported.
            }
        }

        return try await runRecognition(
            at: url,
            recognizer: recognizer,
            timeOffset: timeOffset,
            requiresOnDevice: false
        )
    }

    private func runRecognition(
        at url: URL,
        recognizer: SFSpeechRecognizer,
        timeOffset: TimeInterval,
        requiresOnDevice: Bool
    ) async throws -> [SubtitleSegment] {
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.shouldReportPartialResults = false
        request.taskHint = .dictation
        request.requiresOnDeviceRecognition = requiresOnDevice

        return try await withCheckedThrowingContinuation { continuation in
            // The task MUST stay alive until the callback finishes; letting it deallocate
            // cancels recognition immediately and the continuation never resumes.
            let session = RecognitionSession()

            session.timeout = Task {
                try? await Task.sleep(for: .seconds(self.recognitionTimeout))
                if session.finishIfNeeded({ continuation.resume(throwing: RecordingError.speechRecognitionFailed(underlying: nil)) }) {
                    session.task?.cancel()
                }
            }

            session.task = recognizer.recognitionTask(with: request) { result, error in
                if let error {
                    let nsError = error as NSError
                    // No speech in this chunk — skip rather than fail the whole export.
                    if nsError.domain == "kAFAssistantErrorDomain", nsError.code == 1110 {
                        _ = session.finishIfNeeded { continuation.resume(returning: []) }
                        return
                    }
                    if nsError.domain == "kAFAssistantErrorDomain", nsError.code == 203 {
                        _ = session.finishIfNeeded { continuation.resume(returning: []) }
                        return
                    }
                    _ = session.finishIfNeeded {
                        continuation.resume(throwing: RecordingError.speechRecognitionFailed(underlying: error))
                    }
                    return
                }

                guard let result else { return }

                if result.isFinal {
                    let segments = Self.segments(from: result, timeOffset: timeOffset)
                    _ = session.finishIfNeeded { continuation.resume(returning: segments) }
                }
            }
        }
    }

    private static func segments(
        from result: SFSpeechRecognitionResult,
        timeOffset: TimeInterval
    ) -> [SubtitleSegment] {
        let timed = result.bestTranscription.segments.compactMap { segment -> SubtitleSegment? in
            let text = segment.substring.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return SubtitleSegment(
                start: timeOffset + segment.timestamp,
                end: timeOffset + segment.timestamp + max(segment.duration, 0.12),
                text: text
            )
        }
        if !timed.isEmpty { return timed }

        let fullText = result.bestTranscription.formattedString
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fullText.isEmpty else { return [] }

        return [SubtitleSegment(start: timeOffset, end: timeOffset + 3, text: fullText)]
    }

    private func fallbackCues(from words: [SubtitleSegment]) -> [SubtitleSegment] {
        words.filter(\.isValid)
    }

    private func dedupeOverlapping(_ words: [SubtitleSegment]) -> [SubtitleSegment] {
        let sorted = words.sorted { $0.start < $1.start }
        var result: [SubtitleSegment] = []
        for word in sorted {
            if let last = result.last,
               abs(last.start - word.start) < 0.12,
               last.text == word.text
            {
                continue
            }
            result.append(word)
        }
        return result
    }

    private static func makeRecognizer() -> SFSpeechRecognizer? {
        for identifier in preferredLocaleIdentifiers {
            if let recognizer = SFSpeechRecognizer(locale: Locale(identifier: identifier)),
               recognizer.isAvailable
            {
                return recognizer
            }
        }
        return SFSpeechRecognizer()
    }
}

// MARK: - Task lifetime

private final class RecognitionSession: @unchecked Sendable {
    var task: SFSpeechRecognitionTask?
    var timeout: Task<Void, Never>?
    private let lock = NSLock()
    private var finished = false

    /// Returns true when this call wins the race to finish the continuation.
    func finishIfNeeded(_ action: () -> Void) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return false }
        finished = true
        timeout?.cancel()
        action()
        return true
    }
}
