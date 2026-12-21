import Foundation

enum SubtitleLanguage: String, CaseIterable, Identifiable {
    case automatic
    case chinese
    case english

    var id: String { rawValue }
    var title: String {
        switch self {
        case .automatic: return "自动"
        case .chinese: return "中文"
        case .english: return "English"
        }
    }

    var localeIdentifier: String? {
        switch self {
        case .automatic: return nil
        case .chinese: return "zh-CN"
        case .english: return "en-US"
        }
    }
}

/// Which recognizer turns narration into captions.
enum CaptionEngine: String, CaseIterable, Identifiable {
    /// Apple Speech: nothing to download, weaker on Chinese mixed with English names.
    case apple
    /// Whisper large-v3-turbo on device: far more accurate, needs a one-time model download.
    case whisper

    var id: String { rawValue }
    var title: String {
        switch self {
        case .apple: return "系统识别"
        case .whisper: return "Whisper 高精度"
        }
    }
}

/// Runs transcription and exports timed cues to SRT. Burn-in happens in `SceneRenderer`.
enum SubtitleGenerator {
    static func transcribe(
        for videoURL: URL,
        engine: CaptionEngine = .apple,
        language: SubtitleLanguage = .automatic,
        vocabulary: [String] = [],
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> [SubtitleSegment] {
        if engine == .whisper {
            return try await WhisperTranscriber().transcribe(
                videoURL: videoURL,
                language: language,
                vocabulary: vocabulary,
                progress: progress
            )
        }
        return try await SpeechTranscriber().transcribe(
            videoURL: videoURL,
            language: language,
            vocabulary: vocabulary,
            progress: progress
        )
    }

    static func exportSRT(_ segments: [SubtitleSegment], beside videoURL: URL) throws -> URL {
        let srtURL = videoURL.deletingPathExtension().appendingPathExtension("srt")
        try SRTWriter.write(segments, to: srtURL)
        return srtURL
    }
}
