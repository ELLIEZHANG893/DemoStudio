import AVFoundation
import AppKit
import CoreMedia
import Foundation
import QuartzCore

/// Burns subtitle cues into a new MP4 next to the original recording.
enum SubtitleBurner {
    static func burn(
        videoURL: URL,
        segments: [SubtitleSegment],
        outputURL: URL
    ) async throws {
        let asset = AVURLAsset(url: videoURL)
        let duration = try await asset.load(.duration)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let videoTrack = videoTracks.first else {
            throw RecordingError.subtitleBurnFailed(underlying: nil)
        }

        let composition = AVMutableComposition()
        guard let compositionVideo = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw RecordingError.subtitleBurnFailed(underlying: nil)
        }

        let timeRange = CMTimeRange(start: .zero, duration: duration)
        try compositionVideo.insertTimeRange(timeRange, of: videoTrack, at: .zero)
        compositionVideo.preferredTransform = try await videoTrack.load(.preferredTransform)

        if let audioTrack = audioTracks.first,
           let compositionAudio = composition.addMutableTrack(
            withMediaType: .audio,
            preferredTrackID: kCMPersistentTrackID_Invalid
           )
        {
            try? compositionAudio.insertTimeRange(timeRange, of: audioTrack, at: .zero)
        }

        let naturalSize = try await videoTrack.load(.naturalSize)
        let transform = try await videoTrack.load(.preferredTransform)
        let renderSize = CGSizeAppliedByTransform(naturalSize, transform)
        let frameDuration = try await videoTrack.load(.minFrameDuration)
        let safeFrameDuration = frameDuration.isValid && frameDuration.value > 0
            ? frameDuration
            : CMTime(value: 1, timescale: 30)

        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = CGSize(
            width: abs(renderSize.width.rounded()),
            height: abs(renderSize.height.rounded())
        )
        videoComposition.frameDuration = safeFrameDuration

        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = timeRange
        let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: compositionVideo)
        layerInstruction.setTransform(transform, at: .zero)
        instruction.layerInstructions = [layerInstruction]
        videoComposition.instructions = [instruction]

        let parentLayer = CALayer()
        let videoLayer = CALayer()
        let size = videoComposition.renderSize
        parentLayer.frame = CGRect(origin: .zero, size: size)
        videoLayer.frame = parentLayer.bounds
        parentLayer.addSublayer(videoLayer)

        let totalSeconds = max(CMTimeGetSeconds(duration), 0.1)
        for segment in segments where segment.isValid {
            parentLayer.addSublayer(
                makeTextLayer(for: segment, canvasSize: size, totalDuration: totalSeconds)
            )
        }

        videoComposition.animationTool = AVVideoCompositionCoreAnimationTool(
            postProcessingAsVideoLayer: videoLayer,
            in: parentLayer
        )

        try? FileManager.default.removeItem(at: outputURL)
        guard let export = AVAssetExportSession(
            asset: composition,
            presetName: AVAssetExportPresetHighestQuality
        ) else {
            throw RecordingError.subtitleBurnFailed(underlying: nil)
        }
        export.outputURL = outputURL
        export.outputFileType = .mp4
        export.videoComposition = videoComposition

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            export.exportAsynchronously {
                continuation.resume()
            }
        }

        guard export.status == .completed else {
            throw RecordingError.subtitleBurnFailed(underlying: export.error)
        }
    }

    // MARK: - Text layers

    private static func makeTextLayer(
        for segment: SubtitleSegment,
        canvasSize: CGSize,
        totalDuration: TimeInterval
    ) -> CATextLayer {
        let fontSize = max(28, min(canvasSize.height * 0.045, 64))
        let horizontalPadding = canvasSize.width * 0.08
        let maxTextWidth = canvasSize.width - horizontalPadding * 2

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold),
            .foregroundColor: NSColor.white,
            .paragraphStyle: paragraph
        ]
        let attributed = NSAttributedString(string: segment.text, attributes: attributes)
        let bounding = attributed.boundingRect(
            with: CGSize(width: maxTextWidth, height: canvasSize.height * 0.3),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )

        let boxWidth = min(maxTextWidth, ceil(bounding.width) + fontSize * 1.2)
        let boxHeight = max(ceil(bounding.height) + fontSize * 0.7, fontSize * 1.4)
        let x = (canvasSize.width - boxWidth) / 2
        // Core Animation video composition uses a bottom-left origin.
        let y = canvasSize.height * 0.08

        let textLayer = CATextLayer()
        textLayer.contentsScale = 2
        textLayer.alignmentMode = .center
        textLayer.isWrapped = true
        textLayer.string = attributed
        textLayer.frame = CGRect(x: x, y: y, width: boxWidth, height: boxHeight)
        textLayer.backgroundColor = NSColor.black.withAlphaComponent(0.62).cgColor
        textLayer.cornerRadius = fontSize * 0.25
        textLayer.masksToBounds = true
        textLayer.opacity = 0

        let visibleDuration = max(0.15, segment.end - segment.start)
        let begin = max(0, segment.start)
        let end = min(totalDuration, segment.end)

        // One keyframe animation per cue: invisible → visible → invisible. Competing
        // fadeIn/fadeOut animations left opacity at 0 for the whole export.
        let opacity = CAKeyframeAnimation(keyPath: "opacity")
        opacity.duration = visibleDuration
        opacity.beginTime = AVCoreAnimationBeginTimeAtZero + begin
        opacity.values = [0, 1, 1, 0]
        opacity.keyTimes = [0, 0.02, 0.98, 1]
        opacity.fillMode = .forwards
        opacity.isRemovedOnCompletion = false
        textLayer.add(opacity, forKey: "opacity-\(begin)")

        // Safety net: hide the layer outside its window on the full timeline.
        if end < totalDuration - 0.01 {
            let hide = CABasicAnimation(keyPath: "opacity")
            hide.fromValue = 0
            hide.toValue = 0
            hide.beginTime = AVCoreAnimationBeginTimeAtZero + end
            hide.duration = max(0.01, totalDuration - end)
            hide.fillMode = .forwards
            hide.isRemovedOnCompletion = false
            textLayer.add(hide, forKey: "hide-\(begin)")
        }

        return textLayer
    }

    private static func CGSizeAppliedByTransform(_ size: CGSize, _ transform: CGAffineTransform) -> CGSize {
        let rect = CGRect(origin: .zero, size: size).applying(transform)
        return CGSize(width: abs(rect.width), height: abs(rect.height))
    }
}
