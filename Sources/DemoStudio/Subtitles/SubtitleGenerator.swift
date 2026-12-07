import Foundation

struct SubtitleJobResult: Sendable {
    var srtURL: URL
    var captionedVideoURL: URL?
    var segmentCount: Int
    var burnErrorDescription: String?
}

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

/// Runs transcription and exports edited timed cues to SRT or a burned-in MP4.
enum SubtitleGenerator {
    static func transcribe(
        for videoURL: URL,
        language: SubtitleLanguage = .automatic,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> [SubtitleSegment] {
        try await SpeechTranscriber().transcribe(
            videoURL: videoURL,
            language: language,
            progress: progress
        )
    }

    static func exportSRT(_ segments: [SubtitleSegment], beside videoURL: URL) throws -> URL {
        let srtURL = videoURL.deletingPathExtension().appendingPathExtension("srt")
        try SRTWriter.write(segments, to: srtURL)
        return srtURL
    }

    static func generate(
        for videoURL: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> SubtitleJobResult {
        let segments = try await transcribe(for: videoURL) { value in
            progress(value * 0.7)
        }

        guard !segments.isEmpty else {
            throw RecordingError.subtitleEmpty
        }

        let srtURL = videoURL.deletingPathExtension().appendingPathExtension("srt")
        try SRTWriter.write(segments, to: srtURL)
        progress(0.78)

        let baseName = videoURL.deletingPathExtension().lastPathComponent
        let captionedURL = videoURL
            .deletingLastPathComponent()
            .appendingPathComponent("\(baseName)-字幕")
            .appendingPathExtension("mp4")

        do {
            try await SubtitleBurner.burn(
                videoURL: videoURL,
                segments: segments,
                outputURL: captionedURL
            )
            progress(1)
            return SubtitleJobResult(
                srtURL: srtURL,
                captionedVideoURL: captionedURL,
                segmentCount: segments.count,
                burnErrorDescription: nil
            )
        } catch {
            progress(1)
            return SubtitleJobResult(
                srtURL: srtURL,
                captionedVideoURL: nil,
                segmentCount: segments.count,
                burnErrorDescription: (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
            )
        }
    }
}
