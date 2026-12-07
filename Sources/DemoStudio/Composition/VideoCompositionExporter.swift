import AVFoundation
import CoreGraphics
import Foundation

/// Trims a recording and optionally layers a separately recorded camera narration over it.
enum VideoCompositionExporter {
    static func export(
        sourceURL: URL,
        narrationURL: URL?,
        trimStart: TimeInterval,
        trimEnd: TimeInterval,
        to outputURL: URL
    ) async throws {
        let source = AVURLAsset(url: sourceURL)
        guard let sourceVideo = source.tracks(withMediaType: .video).first else {
            throw RecordingError.subtitleBurnFailed(underlying: nil)
        }
        let sourceDuration = CMTimeGetSeconds(source.duration)
        let start = max(0, min(trimStart, sourceDuration))
        let end = max(start, min(trimEnd, sourceDuration))
        guard end - start > 0.1 else { throw RecordingError.subtitleBurnFailed(underlying: nil) }

        let trimRange = CMTimeRange(
            start: CMTime(seconds: start, preferredTimescale: 600),
            duration: CMTime(seconds: end - start, preferredTimescale: 600)
        )
        let composition = AVMutableComposition()
        guard let screenTrack = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else { throw RecordingError.subtitleBurnFailed(underlying: nil) }
        try screenTrack.insertTimeRange(trimRange, of: sourceVideo, at: .zero)

        var cameraTrack: AVMutableCompositionTrack?
        var cameraSource: AVAssetTrack?
        if let narrationURL {
            let narration = AVURLAsset(url: narrationURL)
            if let video = narration.tracks(withMediaType: .video).first,
               let target = composition.addMutableTrack(
                withMediaType: .video,
                preferredTrackID: kCMPersistentTrackID_Invalid
               ) {
                let duration = min(end - start, CMTimeGetSeconds(narration.duration))
                if duration > 0.1 {
                    try target.insertTimeRange(
                        CMTimeRange(start: .zero, duration: CMTime(seconds: duration, preferredTimescale: 600)),
                        of: video,
                        at: .zero
                    )
                    cameraTrack = target
                    cameraSource = video
                }
            }
            if let audio = narration.tracks(withMediaType: .audio).first,
               let target = composition.addMutableTrack(
                withMediaType: .audio,
                preferredTrackID: kCMPersistentTrackID_Invalid
               ) {
                let duration = min(end - start, CMTimeGetSeconds(narration.duration))
                if duration > 0.1 {
                    try target.insertTimeRange(
                        CMTimeRange(start: .zero, duration: CMTime(seconds: duration, preferredTimescale: 600)),
                        of: audio,
                        at: .zero
                    )
                }
            }
        }

        if let audio = source.tracks(withMediaType: .audio).first,
           let target = composition.addMutableTrack(
            withMediaType: .audio,
            preferredTrackID: kCMPersistentTrackID_Invalid
           ) {
            try target.insertTimeRange(trimRange, of: audio, at: .zero)
        }

        let screenGeometry = normalizedGeometry(of: sourceVideo)
        let renderSize = CGSize(
            width: max(2, screenGeometry.size.width.rounded(.up)),
            height: max(2, screenGeometry.size.height.rounded(.up))
        )
        let screenRect = CGRect(origin: .zero, size: renderSize)
        let screenLayer = AVMutableVideoCompositionLayerInstruction(assetTrack: screenTrack)
        screenLayer.setTransform(
            fitTransform(screenGeometry, into: screenRect, mode: .fit),
            at: .zero
        )

        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: trimRange.duration)
        var layers: [AVVideoCompositionLayerInstruction] = []
        if let cameraTrack, let cameraSource {
            let inset = renderSize.width * 0.035
            let pipRect = CGRect(
                x: renderSize.width - renderSize.width * 0.28 - inset,
                y: inset,
                width: renderSize.width * 0.28,
                height: renderSize.height * 0.30
            )
            let cameraLayer = AVMutableVideoCompositionLayerInstruction(assetTrack: cameraTrack)
            cameraLayer.setTransform(
                fitTransform(normalizedGeometry(of: cameraSource), into: pipRect, mode: .fill),
                at: .zero
            )
            layers.append(cameraLayer)
        }
        layers.append(screenLayer)
        instruction.layerInstructions = layers

        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = renderSize
        videoComposition.frameDuration = CMTime(value: 1, timescale: 30)
        videoComposition.instructions = [instruction]

        try? FileManager.default.removeItem(at: outputURL)
        guard let exporter = AVAssetExportSession(
            asset: composition,
            presetName: AVAssetExportPresetHighestQuality
        ) else { throw RecordingError.subtitleBurnFailed(underlying: nil) }
        exporter.outputURL = outputURL
        exporter.outputFileType = .mp4
        exporter.videoComposition = videoComposition
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            exporter.exportAsynchronously {
                if exporter.status == .completed {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: RecordingError.subtitleBurnFailed(underlying: exporter.error))
                }
            }
        }
    }

    private enum FitMode { case fit, fill }

    private struct Geometry {
        let size: CGSize
        let normalizedTransform: CGAffineTransform
    }

    private static func normalizedGeometry(of track: AVAssetTrack) -> Geometry {
        let natural = CGRect(origin: .zero, size: track.naturalSize)
        let transformed = natural.applying(track.preferredTransform).standardized
        let normalized = track.preferredTransform.concatenating(
            CGAffineTransform(translationX: -transformed.minX, y: -transformed.minY)
        )
        return Geometry(size: transformed.size, normalizedTransform: normalized)
    }

    private static func fitTransform(_ geometry: Geometry, into target: CGRect, mode: FitMode) -> CGAffineTransform {
        let scaleX = target.width / max(1, geometry.size.width)
        let scaleY = target.height / max(1, geometry.size.height)
        let scale = mode == .fit ? min(scaleX, scaleY) : max(scaleX, scaleY)
        let width = geometry.size.width * scale
        let height = geometry.size.height * scale
        let translation = CGAffineTransform(
            translationX: target.midX - width / 2,
            y: target.midY - height / 2
        )
        return geometry.normalizedTransform
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(translation)
    }
}
