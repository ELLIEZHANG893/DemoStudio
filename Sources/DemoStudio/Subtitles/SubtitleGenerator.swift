import Foundation

struct SubtitleJobResult: Sendable {
    var srtURL: URL
    var captionedVideoURL: URL?
    var segmentCount: Int
    var burnError: Error?
}

/// Runs transcription → SRT → optional burned-in MP4 for a finished recording.
enum SubtitleGenerator {
    static func generate(
        for videoURL: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> SubtitleJobResult {
        let transcriber = SpeechTranscriber()
        let segments = try await transcriber.transcribe(videoURL: videoURL) { value in
            progress(value * 0.7)
        }

        guard !segments.isEmpty else {
            throw RecordingError.subtitleEmpty
        }

        let srtURL = videoURL.deletingPathExtension().appendingPathExtension("srt")
        try SRTWriter.write(segments, to: srtURL)
        progress(0.78)

        let captionedURL = videoURL
            .deletingPathExtension()
            .appendingPathExtension("字幕")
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
                burnError: nil
            )
        } catch {
            progress(1)
            return SubtitleJobResult(
                srtURL: srtURL,
                captionedVideoURL: nil,
                segmentCount: segments.count,
                burnError: error
            )
        }
    }
}
