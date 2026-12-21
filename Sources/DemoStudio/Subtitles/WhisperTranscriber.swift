import AVFoundation
import CWhisper
import Foundation
import NaturalLanguage

/// Turns a recording's narration into timed subtitle cues with Whisper (large-v3-turbo via
/// whisper.cpp, on the GPU through Metal). Much better than Apple Speech on Chinese mixed with
/// English product names: on a real 3.5 min narration it got "Demo Studio", "GitHub" and
/// "token" right every time, where Apple Speech wrote 詹姆斯 / Koop / 偷看.
///
/// Silero voice-activity detection is always on: without it Whisper skips whole 30 s windows
/// or repeats itself on Chinese speech (21–29 % character errors instead of ~1 %).
struct WhisperTranscriber {
    func transcribe(
        videoURL: URL,
        language: SubtitleLanguage,
        vocabulary: [String],
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> [SubtitleSegment] {
        guard WhisperModelStore.isInstalled else { throw WhisperError.modelMissing }

        let samples = try await Self.loadSamples(from: videoURL)
        guard samples.count > 16_000 / 4 else { throw RecordingError.subtitleEmpty }
        progress(0.05)

        let requested = Self.languageCode(for: language)
        let job = WhisperJob(progress: progress)

        let (words, code) = try await withTaskCancellationHandler {
            try await Task.detached(priority: .userInitiated) {
                try job.run(samples: samples, languageCode: requested, vocabulary: vocabulary)
            }.value
        } onCancel: {
            job.cancel()
        }
        try Task.checkCancellation()

        let cues = Self.makeCues(from: words, chinese: code == "zh")
        progress(1)
        if cues.isEmpty { throw RecordingError.subtitleEmpty }
        return cues
    }

    // MARK: - Settings

    /// Whisper language code. "Automatic" is detected from the audio itself (not the system
    /// language: plenty of people narrate in Chinese on an English system).
    static func languageCode(for language: SubtitleLanguage) -> String {
        switch language {
        case .chinese: return "zh"
        case .english: return "en"
        case .automatic: return "auto"
        }
    }

    /// Whisper continues the style of its prompt: a Simplified Chinese sentence keeps it in
    /// Simplified characters with Chinese punctuation, and listing names teaches the spelling.
    static func prompt(languageCode: String, vocabulary: [String]) -> String {
        var seen = Set<String>()
        let words = (vocabulary + SpeechTranscriber.builtInVocabulary)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        switch languageCode {
        case "zh":
            return "以下是普通话的句子，使用简体中文。常用词：" + words.joined(separator: "、") + "。"
        case "en":
            return "Glossary: " + words.joined(separator: ", ") + "."
        default:
            return words.joined(separator: ", ")
        }
    }

    /// Simplified characters even if Whisper drifts into Traditional, and full-width
    /// punctuation next to Chinese text ("Demo Studio," → "Demo Studio，", but not "3.5").
    static func polishChinese(_ text: String) -> String {
        var result = text.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? text
        guard result.unicodeScalars.contains(where: { $0.properties.isIdeographic }) else { return result }
        let fullWidth: [Character: Character] = [",": "，", "?": "？", "!": "！", ";": "；", ":": "："]
        var characters = Array(result)
        for index in characters.indices {
            let previous = index > 0 ? characters[index - 1] : " "
            let next = index + 1 < characters.count ? characters[index + 1] : " "
            if let wide = fullWidth[characters[index]], !(previous.isNumber && next.isNumber) {
                characters[index] = wide
            } else if characters[index] == ".", previous.unicodeScalars.first?.properties.isIdeographic == true {
                characters[index] = "。"
            }
        }
        result = String(characters)
        return result
    }

    // MARK: - Cues

    /// Builds caption cues from Whisper's timed words. Whisper punctuates, so cues follow its
    /// clauses: split after punctuation or a pause, long clauses cut into even parts between
    /// words (never inside "Demo Studio"), and short neighbouring clauses joined back.
    static func makeCues(
        from words: [SubtitleSegment],
        chinese: Bool,
        maxWidth: Int = 32,
        maxDuration: TimeInterval = 5
    ) -> [SubtitleSegment] {
        let breakers = Set("。！？；，、：.!?;,:")
        let sentenceEnds = Set("。！？.!?")
        let pause: TimeInterval = 0.6

        var clauses: [[SubtitleSegment]] = []
        var current: [SubtitleSegment] = []
        for word in words {
            if let last = current.last, word.start - last.end > pause {
                clauses.append(current)
                current = []
            }
            current.append(word)
            if let mark = word.text.last, breakers.contains(mark) {
                clauses.append(current)
                current = []
            }
        }
        if !current.isEmpty { clauses.append(current) }

        var pieces: [[SubtitleSegment]] = []
        for clause in clauses {
            let total = clause.reduce(0) { $0 + width(of: $1.text) }
            let duration = (clause.last?.end ?? 0) - (clause.first?.start ?? 0)
            let parts = max(1, Int((Double(total) / Double(maxWidth)).rounded(.up)),
                            Int((duration / maxDuration).rounded(.up)))
            guard parts > 1 else {
                pieces.append(clause)
                continue
            }
            let target = Double(total) / Double(parts)
            let breakable = wordBoundaries(in: clause)
            var part: [SubtitleSegment] = []
            var partWidth = 0
            var made = 0
            for (index, word) in clause.enumerated() {
                let wordWidth = width(of: word.text)
                let due = Double(partWidth) + Double(wordWidth) / 2 > target
                // Cut between words ("设置" stays whole), unless a word runs on far too long.
                let overdue = Double(partWidth) > target * 1.4
                if !part.isEmpty, made < parts - 1, due && (breakable.contains(index) || overdue) {
                    pieces.append(part)
                    made += 1
                    part = []
                    partWidth = 0
                }
                part.append(word)
                partWidth += wordWidth
            }
            if !part.isEmpty { pieces.append(part) }
        }

        var merged: [[SubtitleSegment]] = []
        for piece in pieces {
            if let previous = merged.last, let previousLast = previous.last, let first = piece.first, let last = piece.last,
               !sentenceEnds.contains(previousLast.text.last ?? " "),
               first.start - previousLast.end <= pause,
               last.end - (previous.first?.start ?? first.start) <= maxDuration,
               (previous + piece).reduce(0, { $0 + width(of: $1.text) }) <= maxWidth * 3 / 4 {
                merged[merged.count - 1] += piece
            } else {
                merged.append(piece)
            }
        }

        var cues: [SubtitleSegment] = []
        for piece in merged {
            guard let first = piece.first, let last = piece.last else { continue }
            var text = piece.dropFirst().reduce(first.text) { SubtitleFormatting.joined($0, $1.text) }
            if chinese {
                text = polishChinese(text)
                // Chinese captions read cleaner without a trailing comma or full stop.
                while let mark = text.last, "，、；：。,;:".contains(mark) { text.removeLast() }
            }
            text = text.trimmingCharacters(in: .whitespaces)
            let start = first.start
            let end = max(last.end, start + 0.6)
            cues.append(SubtitleSegment(start: start, end: end, text: text))
        }
        for index in cues.indices.dropLast() where cues[index].end > cues[index + 1].start {
            cues[index].end = max(cues[index].start + 0.2, cues[index + 1].start)
        }
        return cues.filter(\.isValid)
    }

    /// Indexes of the pieces that start a word, by the system's Chinese/English segmenter.
    /// Whisper's pieces are tokens, often single characters of a two-character word.
    static func wordBoundaries(in clause: [SubtitleSegment]) -> Set<Int> {
        var text = ""
        var starts: [Int] = []
        for piece in clause {
            text = text.isEmpty ? piece.text : SubtitleFormatting.joined(text, piece.text)
            starts.append(text.utf16.count - piece.text.utf16.count)
        }
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        var boundaries = Set<Int>()
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            boundaries.insert(range.lowerBound.utf16Offset(in: text))
            boundaries.insert(range.upperBound.utf16Offset(in: text))
            return true
        }
        return Set(starts.indices.filter { boundaries.contains(starts[$0]) })
    }

    /// Display width: a Chinese character counts as two Latin letters.
    static func width(of text: String) -> Int {
        text.unicodeScalars.reduce(0) { $0 + ($1.isASCII ? 1 : 2) }
    }

    // MARK: - Audio

    /// 16 kHz mono Float32, the format Whisper expects, decoded straight from the recording.
    static func loadSamples(from url: URL) async throws -> [Float] {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { throw RecordingError.subtitleAudioExtractFailed(underlying: nil) }

        return try await Task.detached(priority: .userInitiated) {
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 16_000,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsNonInterleaved: false,
                AVLinearPCMIsBigEndianKey: false
            ])
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { throw RecordingError.subtitleAudioExtractFailed(underlying: nil) }
            reader.add(output)
            guard reader.startReading() else {
                throw RecordingError.subtitleAudioExtractFailed(underlying: reader.error)
            }

            var samples: [Float] = []
            while let buffer = output.copyNextSampleBuffer() {
                try Task.checkCancellation()
                guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
                let length = CMBlockBufferGetDataLength(block)
                let start = samples.count
                samples.append(contentsOf: repeatElement(0, count: length / MemoryLayout<Float>.size))
                samples.withUnsafeMutableBytes { raw in
                    _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length,
                                                   destination: raw.baseAddress! + start * MemoryLayout<Float>.size)
                }
            }
            guard reader.status == .completed else {
                throw RecordingError.subtitleAudioExtractFailed(underlying: reader.error)
            }
            return samples
        }.value
    }
}

enum WhisperError: LocalizedError {
    case modelMissing
    case modelLoadFailed
    case recognitionFailed(Int32)

    var errorDescription: String? {
        switch self {
        case .modelMissing: return "Whisper 识别模型还没有下载"
        case .modelLoadFailed: return "无法加载 Whisper 识别模型，可以在字幕面板里删除后重新下载"
        case .recognitionFailed(let code): return "Whisper 识别失败（\(code)）"
        }
    }
}

/// One whisper_full run. A class so the C callbacks can reach it through `user_data`.
private final class WhisperJob: @unchecked Sendable {
    private let progress: @Sendable (Double) -> Void
    private let lock = NSLock()
    private var cancelled = false

    init(progress: @escaping @Sendable (Double) -> Void) {
        self.progress = progress
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    func report(_ percent: Int32) {
        progress(0.05 + 0.93 * min(1, max(0, Double(percent) / 100)))
    }

    func run(samples: [Float], languageCode requested: String, vocabulary: [String]) throws -> ([SubtitleSegment], String) {
        whisper_log_set({ _, _, _ in }, nil)

        var contextParams = whisper_context_default_params()
        contextParams.use_gpu = true
        contextParams.flash_attn = true
        let modelPath = WhisperModelStore.location(of: WhisperModelStore.speechModel).path
        guard let context = whisper_init_from_file_with_params(modelPath, contextParams) else {
            throw WhisperError.modelLoadFailed
        }
        defer { whisper_free(context) }

        let threads = Int32(min(8, max(1, ProcessInfo.processInfo.activeProcessorCount)))
        let languageCode = requested == "auto" ? Self.detectLanguage(context, samples: samples, threads: threads) : requested
        if isCancelled { throw CancellationError() }
        let prompt = WhisperTranscriber.prompt(languageCode: languageCode, vocabulary: vocabulary)
        let vadPath = WhisperModelStore.location(of: WhisperModelStore.voiceActivityModel).path
        let unmanaged = Unmanaged.passUnretained(self).toOpaque()

        let status: Int32 = languageCode.withCString { language in
            prompt.withCString { initialPrompt in
                vadPath.withCString { vadModel in
                    var params = whisper_full_default_params(WHISPER_SAMPLING_BEAM_SEARCH)
                    params.beam_search.beam_size = 5
                    params.greedy.best_of = 5
                    params.n_threads = threads
                    params.language = language
                    params.translate = false
                    params.initial_prompt = initialPrompt
                    params.token_timestamps = true
                    params.print_progress = false
                    params.print_realtime = false
                    params.print_timestamps = false
                    params.print_special = false
                    params.vad = true
                    params.vad_model_path = vadModel
                    params.progress_callback = { _, _, percent, userData in
                        guard let userData else { return }
                        Unmanaged<WhisperJob>.fromOpaque(userData).takeUnretainedValue().report(percent)
                    }
                    params.progress_callback_user_data = unmanaged
                    params.abort_callback = { userData in
                        guard let userData else { return false }
                        return Unmanaged<WhisperJob>.fromOpaque(userData).takeUnretainedValue().isCancelled
                    }
                    params.abort_callback_user_data = unmanaged
                    return samples.withUnsafeBufferPointer { buffer in
                        whisper_full(context, params, buffer.baseAddress, Int32(buffer.count))
                    }
                }
            }
        }
        if isCancelled { throw CancellationError() }
        guard status == 0 else { throw WhisperError.recognitionFailed(status) }
        return (Self.words(from: context), languageCode)
    }

    /// Whisper's own language guess on 30 s of audio starting where the speech starts, so the
    /// matching prompt (and Chinese punctuation) can be chosen. Falls back to "auto".
    private static func detectLanguage(_ context: OpaquePointer, samples: [Float], threads: Int32) -> String {
        let window = 1_600
        var start = 0
        var index = 0
        while index + window <= samples.count {
            var energy: Float = 0
            for sample in samples[index..<(index + window)] { energy += sample * sample }
            if (energy / Float(window)).squareRoot() > 0.01 {
                start = max(0, index - 8_000)
                break
            }
            index += window
        }
        let slice = Array(samples[start..<min(samples.count, start + 30 * 16_000)])
        guard slice.count > 16_000,
              slice.withUnsafeBufferPointer({ whisper_pcm_to_mel(context, $0.baseAddress, Int32($0.count), threads) }) == 0
        else { return "auto" }
        let id = whisper_lang_auto_detect(context, 0, threads, nil)
        guard id >= 0, let name = whisper_lang_str(id) else { return "auto" }
        return String(cString: name)
    }

    /// Word-level pieces with times, ready for `SubtitleFormatting.makeCues`: one piece per
    /// Chinese token, Latin tokens merged into whole words ("Git" + "Hub" → "GitHub").
    private static func words(from context: OpaquePointer) -> [SubtitleSegment] {
        let endOfText = whisper_token_eot(context)
        var words: [SubtitleSegment] = []
        var pending: [UInt8] = []
        var pendingStart: TimeInterval = 0

        for segment in 0..<whisper_full_n_segments(context) {
            let segmentText = String(cString: whisper_full_get_segment_text(context, segment))
            // Whisper occasionally reads its own prompt back on silence; drop that segment.
            if segmentText.contains("以下是普通话") || segmentText.contains("常用词") { continue }

            for token in 0..<whisper_full_n_tokens(context, segment) {
                guard whisper_full_get_token_id(context, segment, token) < endOfText,
                      let cText = whisper_full_get_token_text(context, segment, token) else { continue }
                let start = TimeInterval(whisper_full_get_token_t0(context, segment, token)) / 100
                let end = TimeInterval(whisper_full_get_token_t1(context, segment, token)) / 100

                // A Chinese character can be split across tokens; wait until the bytes decode.
                if pending.isEmpty { pendingStart = start }
                pending.append(contentsOf: UnsafeBufferPointer(start: UnsafeRawPointer(cText).assumingMemoryBound(to: UInt8.self),
                                                                count: strlen(cText)))
                guard let piece = String(bytes: pending, encoding: .utf8) else {
                    if pending.count < 8 { continue }
                    pending.removeAll()
                    continue
                }
                pending.removeAll()
                append(piece, start: pendingStart, end: max(end, pendingStart), to: &words)
            }
            pending.removeAll()
        }
        return words
    }

    private static func append(_ piece: String, start: TimeInterval, end: TimeInterval, to words: inout [SubtitleSegment]) {
        let trimmed = piece.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let startsWord = piece.first?.isWhitespace ?? true
        if !startsWord, let last = words.last, isLatin(last.text.last), isLatin(trimmed.first) {
            words[words.count - 1].text += trimmed
            words[words.count - 1].end = max(last.end, end)
        } else {
            words.append(SubtitleSegment(start: start, end: end, text: trimmed))
        }
    }

    private static func isLatin(_ character: Character?) -> Bool {
        guard let character, character.isASCII else { return false }
        return character.isLetter || character.isNumber || character == "'" || character == "-"
    }
}
