import AVFoundation
import Foundation

/// Pulls the audio track out of a finished recording so Speech can read it.
enum AudioExtractor {
    static func extractM4A(from videoURL: URL, to outputURL: URL) async throws {
        try await export(
            from: videoURL,
            to: outputURL,
            preset: AVAssetExportPresetAppleM4A,
            fileType: .m4a,
            timeRange: nil
        )
    }

    static func extractM4A(
        from videoURL: URL,
        timeRange: CMTimeRange,
        to outputURL: URL
    ) async throws {
        try await export(
            from: videoURL,
            to: outputURL,
            preset: AVAssetExportPresetAppleM4A,
            fileType: .m4a,
            timeRange: timeRange
        )
    }

    private static func export(
        from sourceURL: URL,
        to outputURL: URL,
        preset: String,
        fileType: AVFileType,
        timeRange: CMTimeRange?
    ) async throws {
        let asset = AVURLAsset(url: sourceURL)
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw RecordingError.subtitleAudioExtractFailed(underlying: nil)
        }

        try? FileManager.default.removeItem(at: outputURL)
        session.outputURL = outputURL
        session.outputFileType = fileType
        if let timeRange {
            session.timeRange = timeRange
        }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            session.exportAsynchronously {
                continuation.resume()
            }
        }

        guard session.status == .completed else {
            throw RecordingError.subtitleAudioExtractFailed(underlying: session.error)
        }
    }
}
