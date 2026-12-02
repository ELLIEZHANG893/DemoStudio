import AVFoundation
import Foundation

/// Extracts App Store-safe M4A audio for Speech recognition.
///
/// `SFSpeechURLRecognitionRequest` accepts M4A directly. Keeping the original AAC
/// format avoids an `AVAudioFile`/`ExtAudioFile` crash seen while converting to WAV.
enum AudioExtractor {
    static func extractM4A(from videoURL: URL, to outputURL: URL) async throws {
        try await export(from: videoURL, timeRange: nil, to: outputURL)
    }

    static func extractM4A(
        from videoURL: URL,
        timeRange: CMTimeRange,
        to outputURL: URL
    ) async throws {
        try await export(from: videoURL, timeRange: timeRange, to: outputURL)
    }

    static func prepareForRecognition(from videoURL: URL, to outputURL: URL) async throws {
        try await extractM4A(from: videoURL, to: outputURL)
    }

    static func prepareChunkForRecognition(
        from sourceAudioURL: URL,
        timeRange: CMTimeRange,
        to outputURL: URL
    ) async throws {
        try await extractM4A(from: sourceAudioURL, timeRange: timeRange, to: outputURL)
    }

    private static func export(
        from sourceURL: URL,
        timeRange: CMTimeRange?,
        to outputURL: URL
    ) async throws {
        let asset = AVURLAsset(url: sourceURL)
        guard let session = AVAssetExportSession(
            asset: asset,
            presetName: AVAssetExportPresetAppleM4A
        ) else {
            throw RecordingError.subtitleAudioExtractFailed(underlying: nil)
        }

        try? FileManager.default.removeItem(at: outputURL)
        session.outputURL = outputURL
        session.outputFileType = .m4a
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
