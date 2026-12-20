import AVFoundation
import Foundation
import Speech

/// Turns a finished recording's narration into timed subtitle cues via Apple Speech.
///
/// The narration is cut at natural pauses into 20–45 s passages: long enough to give the
/// recognizer sentence context, short enough for Apple's server limit, and never mid-word, so
/// there is no overlap to de-duplicate. Fixed 12 s chunks with overlap cut words in half and
/// repeated others at every seam.
/// No third-party CLI tools — App Store sandbox safe.
final class SpeechTranscriber {
    private static let preferredLocaleIdentifiers = ["zh-CN", "zh-Hans", "en-US", "en-GB"]

    private let minimumPassage: TimeInterval = 20
    private let maximumPassage: TimeInterval = 45
    private let recognitionTimeout: TimeInterval = 90

    /// Names a screen-recording narration often contains that the recognizer otherwise mangles.
    static let builtInVocabulary = [
        "Demo Studio", "GitHub", "Claude", "ChatGPT", "token", "API", "App", "AI",
        "macOS", "Xcode", "Figma", "Notion", "剪映", "录屏", "字幕", "摄像头", "壁纸"
    ]

    func transcribe(
        videoURL: URL,
        language: SubtitleLanguage = .automatic,
        vocabulary: [String] = [],
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> [SubtitleSegment] {
        var seen = Set<String>()
        let context = (vocabulary + Self.builtInVocabulary)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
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

        let cuts = (try? await Self.pauseCuts(
            in: fullAudioURL,
            duration: totalSeconds,
            minimum: minimumPassage,
            maximum: maximumPassage
        )) ?? Self.evenCuts(duration: totalSeconds, maximum: maximumPassage)

        progress(0.08)

        var words: [SubtitleSegment] = []
        for (chunkIndex, (cursor, end)) in zip(cuts, cuts.dropFirst()).enumerated() {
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
                context: context,
                timeOffset: cursor,
                chunkDuration: end - cursor
            )
            words.append(contentsOf: chunkWords)

            let fraction = end / totalSeconds
            progress(0.08 + min(0.85, fraction * 0.85))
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
        context: [String],
        timeOffset: TimeInterval,
        chunkDuration: TimeInterval
    ) async throws -> [SubtitleSegment] {
        do {
            let network = try await runRecognition(
                url: url,
                recognizer: recognizer,
                context: context,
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
                    context: context,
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
        context: [String],
        timeOffset: TimeInterval,
        chunkDuration: TimeInterval,
        requireOnDevice: Bool
    ) async throws -> [SubtitleSegment] {
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.shouldReportPartialResults = false
        request.taskHint = .dictation
        request.contextualStrings = context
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

    // MARK: - Passages

    /// Passage boundaries in seconds, each cut at the quietest moment (300 ms smoothed loudness)
    /// between `minimum` and `maximum` seconds after the previous cut.
    static func pauseCuts(
        in audioURL: URL,
        duration: TimeInterval,
        minimum: TimeInterval,
        maximum: TimeInterval
    ) async throws -> [TimeInterval] {
        let loudness = try await frameLoudness(of: audioURL)
        let framesPerSecond = 50.0
        guard loudness.count > 1 else { return evenCuts(duration: duration, maximum: maximum) }
        let window = 15
        var smooth = [Float](repeating: 0, count: loudness.count)
        var running: Float = 0
        for index in 0..<loudness.count {
            running += loudness[index]
            if index >= window { running -= loudness[index - window] }
            smooth[index] = running / Float(min(index + 1, window))
        }
        var cuts: [TimeInterval] = [0]
        var start = 0
        while Double(loudness.count - start) / framesPerSecond > maximum {
            let lower = start + Int(minimum * framesPerSecond)
            let upper = min(loudness.count - 1, start + Int(maximum * framesPerSecond))
            var best = upper
            var bestValue = Float.greatestFiniteMagnitude
            // `window` frames of smoothing lag behind; centre the cut on the quiet stretch.
            for index in lower...upper where smooth[index] < bestValue {
                bestValue = smooth[index]
                best = index
            }
            let cut = max(lower, best - window / 2)
            cuts.append(Double(cut) / framesPerSecond)
            start = cut
        }
        cuts.append(duration)
        return cuts
    }

    static func evenCuts(duration: TimeInterval, maximum: TimeInterval) -> [TimeInterval] {
        let count = max(1, Int((duration / maximum).rounded(.up)))
        return (0...count).map { duration * Double($0) / Double(count) }
    }

    /// RMS loudness of each 20 ms frame, read as 16 kHz mono.
    private static func frameLoudness(of url: URL) async throws -> [Float] {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return [] }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false
        ])
        reader.add(output)
        guard reader.startReading() else { return [] }
        let hop = 320
        var frames: [Float] = []
        var sum: Float = 0
        var count = 0
        var samples: [Float] = []
        while let buffer = output.copyNextSampleBuffer(),
              let block = CMSampleBufferGetDataBuffer(buffer) {
            let length = CMBlockBufferGetDataLength(block) / MemoryLayout<Float>.size
            if samples.count < length { samples = [Float](repeating: 0, count: length) }
            _ = samples.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: 0,
                                           dataLength: length * MemoryLayout<Float>.size,
                                           destination: $0.baseAddress!)
            }
            for index in 0..<length {
                sum += samples[index] * samples[index]
                count += 1
                if count == hop {
                    frames.append((sum / Float(hop)).squareRoot())
                    sum = 0
                    count = 0
                }
            }
        }
        return frames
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
