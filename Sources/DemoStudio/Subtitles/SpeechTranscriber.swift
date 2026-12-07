import AVFoundation
import Foundation
import Speech

/// Turns a finished recording's narration into timed subtitle cues via Apple Speech.
///
/// Uses short overlapping M4A chunks (Chinese URL recognition behaves better this way).
/// No third-party CLI tools — App Store sandbox safe.
final class SpeechTranscriber {
    private static let preferredLocaleIdentifiers = ["zh-CN", "zh-Hans", "en-US", "en-GB"]

    private let chunkDuration: TimeInterval = 12
    private let chunkOverlap: TimeInterval = 1.0
    private let recognitionTimeout: TimeInterval = 90

    func transcribe(
        videoURL: URL,
        language: SubtitleLanguage = .automatic,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> [SubtitleSegment] {
        guard let recognizer = Self.makeRecognizer(language: language) else {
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
        try await AudioExtractor.prepareForRecognition(from: videoURL, to: fullAudioURL)

        let audioAsset = AVURLAsset(url: fullAudioURL)
        let duration = try await audioAsset.load(.duration)
        let totalSeconds = CMTimeGetSeconds(duration)
        guard totalSeconds.isFinite, totalSeconds > 0.15 else {
            throw RecordingError.subtitleEmpty
        }

        progress(0.08)

        var words: [SubtitleSegment] = []
        var cursor: TimeInterval = 0
        var chunkIndex = 0

        while cursor < totalSeconds - 0.05 {
            let end = min(cursor + chunkDuration, totalSeconds)
            let range = CMTimeRange(
                start: CMTime(seconds: cursor, preferredTimescale: 600),
                duration: CMTime(seconds: end - cursor, preferredTimescale: 600)
            )

            let chunkURL = workDirectory.appendingPathComponent("chunk-\(chunkIndex).m4a")
            try await AudioExtractor.prepareChunkForRecognition(
                from: fullAudioURL,
                timeRange: range,
                to: chunkURL
            )

            let chunkWords = try await recognizeFile(
                at: chunkURL,
                recognizer: recognizer,
                timeOffset: cursor,
                chunkDuration: end - cursor
            )
            words.append(contentsOf: chunkWords)

            chunkIndex += 1
            let fraction = end / totalSeconds
            progress(0.08 + min(0.85, fraction * 0.85))

            if end >= totalSeconds - 0.01 { break }
            cursor = max(0, end - chunkOverlap)
            if cursor >= end { break }
        }

        progress(1)
        let cues = SubtitleFormatting.makeCues(from: dedupeOverlapping(words))
        if cues.isEmpty {
            throw RecordingError.subtitleEmpty
        }
        return cues
    }

    // MARK: - Recognition

    private func recognizeFile(
        at url: URL,
        recognizer: SFSpeechRecognizer,
        timeOffset: TimeInterval,
        chunkDuration: TimeInterval
    ) async throws -> [SubtitleSegment] {
        do {
            let network = try await runRecognition(
                url: url,
                recognizer: recognizer,
                timeOffset: timeOffset,
                chunkDuration: chunkDuration,
                requireOnDevice: false
            )
            if !network.isEmpty {
                return network
            }
        } catch {
            // Fall through to on-device.
        }

        if recognizer.supportsOnDeviceRecognition {
            do {
                return try await runRecognition(
                    url: url,
                    recognizer: recognizer,
                    timeOffset: timeOffset,
                    chunkDuration: chunkDuration,
                    requireOnDevice: true
                )
            } catch {
                if Self.isBenignRecognitionError(error as NSError) {
                    return []
                }
                throw error
            }
        }

        return []
    }

    private func runRecognition(
        url: URL,
        recognizer: SFSpeechRecognizer,
        timeOffset: TimeInterval,
        chunkDuration: TimeInterval,
        requireOnDevice: Bool
    ) async throws -> [SubtitleSegment] {
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.shouldReportPartialResults = false
        request.taskHint = .dictation
        if #available(macOS 13.0, *) {
            request.addsPunctuation = true
        }
        if requireOnDevice {
            request.requiresOnDeviceRecognition = true
        }

        return try await withThrowingTaskGroup(of: [SubtitleSegment].self) { group in
            group.addTask {
                try await self.recognitionResult(
                    request: request,
                    recognizer: recognizer,
                    timeOffset: timeOffset,
                    chunkDuration: chunkDuration
                )
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(self.recognitionTimeout * 1_000_000_000))
                throw RecordingError.speechRecognitionFailed(underlying: nil)
            }

            let first = try await group.next()!
            group.cancelAll()
            return first
        }
    }

    private func recognitionResult(
        request: SFSpeechURLRecognitionRequest,
        recognizer: SFSpeechRecognizer,
        timeOffset: TimeInterval,
        chunkDuration: TimeInterval
    ) async throws -> [SubtitleSegment] {
        try await withCheckedThrowingContinuation { continuation in
            let lock = NSLock()
            var finished = false
            let retainer = RecognitionTaskRetainer()

            retainer.task = recognizer.recognitionTask(with: request) { result, error in
                lock.lock()
                defer { lock.unlock() }
                if finished { return }

                if let error {
                    let nsError = error as NSError
                    if Self.isBenignRecognitionError(nsError) {
                        finished = true
                        retainer.task = nil
                        continuation.resume(returning: [])
                        return
                    }
                    finished = true
                    retainer.task = nil
                    continuation.resume(
                        throwing: RecordingError.speechRecognitionFailed(underlying: error)
                    )
                    return
                }

                guard let result, result.isFinal else { return }
                finished = true
                retainer.task = nil

                let transcript = result.bestTranscription.formattedString
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let timed = result.bestTranscription.segments.compactMap { segment -> SubtitleSegment? in
                    let text = segment.substring.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { return nil }
                    let duration = segment.duration > 0.001 ? segment.duration : 0.12
                    return SubtitleSegment(
                        start: timeOffset + segment.timestamp,
                        end: timeOffset + segment.timestamp + duration,
                        text: text
                    )
                }

                let timestampsUnusable = timed.isEmpty
                    || timed.allSatisfy { $0.start <= timeOffset + 0.001 }
                    || (timed.count > 1 && timed.map(\.start).allSatisfy { abs($0 - timed[0].start) < 0.02 })

                if timestampsUnusable, !transcript.isEmpty {
                    continuation.resume(
                        returning: SubtitleFormatting.estimateCues(
                            from: transcript,
                            in: chunkDuration,
                            offset: timeOffset
                        )
                    )
                } else {
                    continuation.resume(returning: timed)
                }
            }
        }
    }

    private static func isBenignRecognitionError(_ error: NSError) -> Bool {
        if error.domain == "kAFAssistantErrorDomain" {
            return [1110, 1101, 1107, 203, 216, 301].contains(error.code)
        }
        if error.domain == NSURLErrorDomain, error.code == NSURLErrorCancelled {
            return true
        }
        return false
    }

    private func dedupeOverlapping(_ words: [SubtitleSegment]) -> [SubtitleSegment] {
        let sorted = words.sorted { $0.start < $1.start }
        var result: [SubtitleSegment] = []
        for word in sorted {
            if let last = result.last,
               abs(last.start - word.start) < 0.15,
               last.text == word.text
            {
                continue
            }
            result.append(word)
        }
        return result
    }

    private static func makeRecognizer(language: SubtitleLanguage) -> SFSpeechRecognizer? {
        let identifiers: [String]
        if let selected = language.localeIdentifier {
            identifiers = [selected]
        } else {
            let systemLanguage = Locale.current.language.languageCode?.identifier
            let systemPreference: String?
            switch systemLanguage {
            case "zh": systemPreference = "zh-CN"
            case "en": systemPreference = Locale.current.identifier
            default: systemPreference = nil
            }
            identifiers = ([systemPreference].compactMap { $0 } + preferredLocaleIdentifiers)
        }
        for identifier in identifiers {
            if let recognizer = SFSpeechRecognizer(locale: Locale(identifier: identifier)),
               recognizer.isAvailable
            {
                return recognizer
            }
        }
        return SFSpeechRecognizer()
    }
}

private final class RecognitionTaskRetainer: @unchecked Sendable {
    var task: SFSpeechRecognitionTask?
}
