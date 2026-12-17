@preconcurrency import AVFoundation
import CoreVideo
import Foundation

/// Tells the compositor which tracks hold the screen and the camera, and which renderer to use.
final class DemoCompositionInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid

    let screenTrackID: CMPersistentTrackID
    let cameraTrackID: CMPersistentTrackID?
    let renderer: SceneRenderer

    init(
        timeRange: CMTimeRange,
        screenTrackID: CMPersistentTrackID,
        cameraTrackID: CMPersistentTrackID?,
        renderer: SceneRenderer
    ) {
        self.timeRange = timeRange
        self.screenTrackID = screenTrackID
        self.cameraTrackID = cameraTrackID
        self.renderer = renderer
        var ids = [NSNumber(value: screenTrackID)]
        if let cameraTrackID { ids.append(NSNumber(value: cameraTrackID)) }
        requiredSourceTrackIDs = ids
    }
}

/// Hands every frame to `SceneRenderer`. AVFoundation drives it for both `AVPlayer` preview and
/// `AVAssetExportSession` export.
final class DemoVideoCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    private let queue = DispatchQueue(
        label: "com.demostudio.compositor",
        qos: .userInteractive,
        autoreleaseFrequency: .workItem
    )
    private var isCancelled = false
    private let lock = NSLock()

    let sourcePixelBufferAttributes: [String: any Sendable]? = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferMetalCompatibilityKey as String: true
    ]

    let requiredPixelBufferAttributesForRenderContext: [String: any Sendable] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferMetalCompatibilityKey as String: true
    ]

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        queue.async { [self] in
            lock.lock()
            let cancelled = isCancelled
            lock.unlock()
            if cancelled {
                request.finishCancelledRequest()
                return
            }
            guard let instruction = request.videoCompositionInstruction as? DemoCompositionInstruction,
                  let screen = request.sourceFrame(byTrackID: instruction.screenTrackID),
                  let output = request.renderContext.newPixelBuffer()
            else {
                request.finish(with: NSError(domain: "DemoStudio.Compositor", code: -1))
                return
            }
            let camera = instruction.cameraTrackID.flatMap { request.sourceFrame(byTrackID: $0) }
            autoreleasepool {
                instruction.renderer.render(
                    time: request.compositionTime.seconds,
                    screen: screen,
                    camera: camera,
                    into: output
                )
            }
            request.finish(withComposedVideoFrame: output)
        }
    }

    func cancelAllPendingVideoCompositionRequests() {
        lock.lock()
        isCancelled = true
        lock.unlock()
        queue.async { [self] in
            lock.lock()
            isCancelled = false
            lock.unlock()
        }
    }
}

/// Builds the AVFoundation objects for a project: one composition holding the untouched media,
/// and a video composition that renders the edits on top.
struct ProjectComposition {
    let asset: AVComposition
    let audioMix: AVAudioMix?
    let screenTrackID: CMPersistentTrackID
    let cameraTrackID: CMPersistentTrackID?
    let duration: CMTime

    static func make(package: URL, manifest: ProjectManifest) async throws -> ProjectComposition {
        let composition = AVMutableComposition()
        let screenAsset = AVURLAsset(url: package.appendingPathComponent(manifest.screen.file))
        guard let screenVideo = try await screenAsset.loadTracks(withMediaType: .video).first else {
            throw ProjectError.missingMedia(manifest.screen.file)
        }
        let screenDuration = try await screenAsset.load(.duration)
        let fullRange = CMTimeRange(start: .zero, duration: screenDuration)

        guard let screenTrack = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else { throw ExportError.compositionFailed }
        try screenTrack.insertTimeRange(fullRange, of: screenVideo, at: .zero)

        var audioParameters: [AVMutableAudioMixInputParameters] = []
        for audio in try await screenAsset.loadTracks(withMediaType: .audio) {
            if let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                try track.insertTimeRange(fullRange, of: audio, at: .zero)
                audioParameters.append(AVMutableAudioMixInputParameters(track: track))
            }
        }

        var cameraTrackID: CMPersistentTrackID?
        if let camera = manifest.camera {
            let url = package.appendingPathComponent(camera.file)
            if FileManager.default.fileExists(atPath: url.path) {
                let cameraAsset = AVURLAsset(url: url)
                let cameraDuration = try await cameraAsset.load(.duration)
                let offset = CMTime(seconds: max(0, camera.offset), preferredTimescale: 600)
                let available = CMTimeSubtract(screenDuration, offset)
                let length = CMTimeMinimum(cameraDuration, available)
                if length.seconds > 0.05 {
                    let range = CMTimeRange(start: .zero, duration: length)
                    if let video = try await cameraAsset.loadTracks(withMediaType: .video).first,
                       let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
                        try track.insertTimeRange(range, of: video, at: offset)
                        cameraTrackID = track.trackID
                    }
                    if camera.hasAudio,
                       let audio = try await cameraAsset.loadTracks(withMediaType: .audio).first,
                       let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                        try track.insertTimeRange(range, of: audio, at: offset)
                        let parameters = AVMutableAudioMixInputParameters(track: track)
                        parameters.setVolume(1.15, at: .zero)
                        audioParameters.append(parameters)
                    }
                }
            }
        }

        let mix = AVMutableAudioMix()
        mix.inputParameters = audioParameters

        return ProjectComposition(
            asset: composition,
            audioMix: audioParameters.isEmpty ? nil : mix,
            screenTrackID: screenTrack.trackID,
            cameraTrackID: cameraTrackID,
            duration: screenDuration
        )
    }

    func videoComposition(renderer: SceneRenderer, renderSize: CGSize, frameRate: Int) -> AVMutableVideoComposition {
        let instruction = DemoCompositionInstruction(
            timeRange: CMTimeRange(start: .zero, duration: duration),
            screenTrackID: screenTrackID,
            cameraTrackID: cameraTrackID,
            renderer: renderer
        )
        let videoComposition = AVMutableVideoComposition()
        videoComposition.customVideoCompositorClass = DemoVideoCompositor.self
        videoComposition.renderSize = renderSize
        videoComposition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(frameRate, 1)))
        videoComposition.instructions = [instruction]
        return videoComposition
    }
}

enum ExportError: LocalizedError {
    case compositionFailed
    case exporterUnavailable
    case failed(Error?)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .compositionFailed: return "无法读取录制素材。"
        case .exporterUnavailable: return "当前系统无法创建视频导出任务。"
        case .failed(let error): return "导出失败：\(error?.localizedDescription ?? "未知错误")"
        case .cancelled: return "导出已取消。"
        }
    }
}
