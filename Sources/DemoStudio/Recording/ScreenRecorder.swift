@preconcurrency import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit

/// Captures the main display with ScreenCaptureKit and encodes it to H.264 MP4, optionally
/// compositing a camera bubble into every frame and mixing microphone + system audio into AAC.
///
/// Frames are written through `AVAssetWriter` rather than `SCRecordingOutput` so that the
/// pipeline can be intercepted per frame, which is what the camera overlay and the audio
/// mixing depend on.
final class ScreenRecorder: NSObject, @unchecked Sendable {
    /// Sample callbacks arrive here, and all writer state is only touched on this queue
    /// once capture has started.
    private let sampleQueue = DispatchQueue(label: "com.demostudio.ScreenRecorder.samples")

    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var audioMixer: AudioMixer?
    private var microphone: MicrophoneCapture?
    /// Only set when compositing, because a plain pass-through can append the capture buffer
    /// directly and skip a colour conversion.
    private var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var overlayRenderer: OverlayRenderer?
    /// Pulled once per screen frame. A closure rather than a concrete camera keeps the recorder
    /// independent of how frames are produced, which is also what makes it testable.
    private var cameraFrameProvider: (() -> CVPixelBuffer?)?
    private var hasStartedSession = false
    private var sessionStartTime: CMTime = .zero
    private var audioSettings = AudioCaptureSettings.default

    private var stream: SCStream?
    private var outputURL: URL?

    private(set) var isRecording = false

    /// Called when the stream dies on its own, for example if the display disconnects.
    var onStreamFailure: ((Error) -> Void)?

    // MARK: - Lifecycle

    /// - Parameters:
    ///   - cameraFrame: supplies the newest camera frame, or nil to record the screen alone.
    ///   - excludedWindowIDs: windows that must not appear in the recording, which is how the
    ///     on-screen camera bubble is kept from being captured twice.
    ///   - audio: which audio sources to mix into the file.
    func startRecording(
        settings: RecordingSettings,
        overlay: CameraOverlaySettings = .default,
        cameraFrame: (() -> CVPixelBuffer?)? = nil,
        excludedWindowIDs: Set<CGWindowID> = [],
        audio: AudioCaptureSettings = .default
    ) async throws -> URL {
        guard !isRecording else { throw RecordingError.alreadyRecording }
        guard ScreenPermission.isGranted else { throw RecordingError.permissionDenied }

        if audio.captureMicrophone {
            guard MicrophonePermission.status == .granted else {
                throw RecordingError.microphonePermissionDenied
            }
        }

        let content = try await shareableContent()
        let display = try mainDisplay(in: content)
        let excludedWindows = content.windows.filter { excludedWindowIDs.contains($0.windowID) }
        let filter = SCContentFilter(display: display, excludingWindows: excludedWindows)

        // Everything downstream is expressed against the recorded area, which is the region
        // when there is one and the whole display otherwise.
        let areaSizeInPoints = settings.region?.rect.size ?? filter.contentRect.size
        let scale = CGFloat(filter.pointPixelScale)
        let outputSize = settings.outputPixelSize(
            forNativePixelSize: CGSize(
                width: areaSizeInPoints.width * scale,
                height: areaSizeInPoints.height * scale
            )
        )
        let shouldComposite = overlay.isEnabled && cameraFrame != nil

        let url = try OutputLocation.makeRecordingURL()
        try prepareWriter(
            at: url,
            outputSize: outputSize,
            settings: settings,
            composited: shouldComposite,
            audio: audio
        )

        if shouldComposite {
            overlayRenderer = OverlayRenderer(
                videoSize: outputSize,
                areaSize: areaSizeInPoints,
                settings: overlay
            )
            cameraFrameProvider = cameraFrame
        }

        audioSettings = audio
        var activeMicrophone: MicrophoneCapture?
        if audio.captureMicrophone {
            let mic = MicrophoneCapture()
            try mic.start()
            // Mic-only mode needs each tap buffer written as it arrives; when system audio is
            // also on, the system-audio callback pulls from the ring instead.
            if !audio.captureSystemAudio {
                mic.onMicOnlyBuffer = { [weak self] buffer in
                    self?.sampleQueue.async {
                        guard let self, self.hasStartedSession, let mixer = self.audioMixer else {
                            return
                        }
                        mixer.appendMicrophoneOnly(buffer, sessionStartedAt: self.sessionStartTime)
                    }
                }
            }
            activeMicrophone = mic
            microphone = mic
        }

        if let audioInput {
            audioMixer = AudioMixer(
                audioInput: audioInput,
                microphone: activeMicrophone,
                settings: audio
            )
        }

        let stream = SCStream(
            filter: filter,
            configuration: makeConfiguration(
                outputSize: outputSize,
                settings: settings,
                displaySize: filter.contentRect.size,
                captureSystemAudio: audio.captureSystemAudio
            ),
            delegate: self
        )

        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
            if audio.captureSystemAudio {
                try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: sampleQueue)
            }
            try await stream.startCapture()
        } catch {
            activeMicrophone?.stop()
            microphone = nil
            audioMixer = nil
            discardWriter(deleting: url)
            throw error
        }

        self.stream = stream
        outputURL = url
        isRecording = true
        return url
    }

    func stopRecording() async throws -> URL {
        guard isRecording, let stream, let outputURL else { throw RecordingError.notRecording }

        isRecording = false
        self.stream = nil
        self.outputURL = nil

        // A failure here still leaves the already-written frames worth salvaging.
        try? await stream.stopCapture()

        microphone?.stop()
        microphone = nil

        guard let writer else { throw RecordingError.notRecording }

        // No more callbacks can arrive after stopCapture, but the last one may still be in
        // flight, so close the inputs on the sample queue.
        let didCaptureFrames = sampleQueue.sync {
            videoInput?.markAsFinished()
            audioMixer?.markAsFinished()
            return hasStartedSession
        }

        guard didCaptureFrames else {
            discardWriter(deleting: outputURL)
            throw RecordingError.noFramesCaptured
        }

        await withCheckedContinuation { continuation in
            writer.finishWriting { continuation.resume() }
        }

        let status = writer.status
        let writerError = writer.error
        clearWriterState()

        guard status == .completed else {
            try? FileManager.default.removeItem(at: outputURL)
            throw RecordingError.writerFinishFailed(underlying: writerError)
        }
        return outputURL
    }

    // MARK: - Capture configuration

    private func shareableContent() async throws -> SCShareableContent {
        do {
            return try await SCShareableContent.excludingDesktopWindows(
                false,
                onScreenWindowsOnly: true
            )
        } catch {
            // ScreenCaptureKit surfaces a missing TCC grant as a generic query failure.
            throw ScreenPermission.isGranted ? error : RecordingError.permissionDenied
        }
    }

    private func mainDisplay(in content: SCShareableContent) throws -> SCDisplay {
        let mainDisplayID = CGMainDisplayID()
        let display = content.displays.first { $0.displayID == mainDisplayID }
            ?? content.displays.first
        guard let display else { throw RecordingError.noDisplayAvailable }
        return display
    }

    private func makeConfiguration(
        outputSize: CGSize,
        settings: RecordingSettings,
        displaySize: CGSize,
        captureSystemAudio: Bool
    ) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.width = Int(outputSize.width)
        configuration.height = Int(outputSize.height)
        configuration.minimumFrameInterval = settings.frameRate.minimumFrameInterval
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.showsCursor = true
        configuration.scalesToFit = true
        configuration.queueDepth = 6
        configuration.capturesAudio = captureSystemAudio
        if captureSystemAudio {
            // Keep Demo Studio's own playback (if any) out of the recording.
            configuration.excludesCurrentProcessAudio = true
            configuration.sampleRate = Int(AudioCaptureSettings.sampleRate)
            configuration.channelCount = AudioCaptureSettings.channelCount
        }

        if let region = settings.region {
            // Only the main display is recorded, and its AppKit frame starts at the origin, so
            // the display's own frame is the content rect at (0, 0).
            configuration.sourceRect = region.sourceRect(
                inDisplayFrame: CGRect(origin: .zero, size: displaySize)
            )
        }

        return configuration
    }

    // MARK: - Writer

    private func prepareWriter(
        at url: URL,
        outputSize: CGSize,
        settings: RecordingSettings,
        composited: Bool,
        audio: AudioCaptureSettings
    ) throws {
        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        } catch {
            throw RecordingError.writerSetupFailed(underlying: error)
        }

        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: videoOutputSettings(outputSize: outputSize, settings: settings)
        )
        input.expectsMediaDataInRealTime = true

        guard writer.canAdd(input) else {
            throw RecordingError.writerSetupFailed(underlying: nil)
        }
        writer.add(input)

        if composited {
            pixelBufferAdaptor = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: input,
                sourcePixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                    kCVPixelBufferWidthKey as String: Int(outputSize.width),
                    kCVPixelBufferHeightKey as String: Int(outputSize.height),
                    kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary
                ]
            )
        }

        if audio.capturesAny {
            let audioTrack = AVAssetWriterInput(
                mediaType: .audio,
                outputSettings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: AudioCaptureSettings.sampleRate,
                    AVNumberOfChannelsKey: AudioCaptureSettings.channelCount,
                    AVEncoderBitRateKey: AudioCaptureSettings.aacBitRate
                ]
            )
            audioTrack.expectsMediaDataInRealTime = true
            guard writer.canAdd(audioTrack) else {
                throw RecordingError.writerSetupFailed(underlying: nil)
            }
            writer.add(audioTrack)
            audioInput = audioTrack
        }

        guard writer.startWriting() else {
            throw RecordingError.writerSetupFailed(underlying: writer.error)
        }

        self.writer = writer
        videoInput = input
        hasStartedSession = false
        sessionStartTime = .zero
    }

    private func videoOutputSettings(
        outputSize: CGSize,
        settings: RecordingSettings
    ) -> [String: Any] {
        let compression: [String: Any] = [
            AVVideoAverageBitRateKey: settings.averageBitRate(forOutputPixelSize: outputSize),
            AVVideoMaxKeyFrameIntervalKey: settings.frameRate.rawValue * 2,
            AVVideoExpectedSourceFrameRateKey: settings.frameRate.rawValue,
            AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            AVVideoAllowFrameReorderingKey: false
        ]

        return [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(outputSize.width),
            AVVideoHeightKey: Int(outputSize.height),
            AVVideoCompressionPropertiesKey: compression
        ]
    }

    private func discardWriter(deleting url: URL) {
        writer?.cancelWriting()
        clearWriterState()
        try? FileManager.default.removeItem(at: url)
    }

    private func clearWriterState() {
        writer = nil
        videoInput = nil
        audioInput = nil
        audioMixer = nil
        pixelBufferAdaptor = nil
        overlayRenderer = nil
        cameraFrameProvider = nil
        hasStartedSession = false
        sessionStartTime = .zero
    }
}

// MARK: - SCStreamOutput

extension ScreenRecorder: SCStreamOutput {
    func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        switch type {
        case .screen:
            handleScreenSample(sampleBuffer)
        case .audio:
            handleAudioSample(sampleBuffer)
        default:
            break
        }
    }

    private func handleScreenSample(_ sampleBuffer: CMSampleBuffer) {
        guard CMSampleBufferDataIsReady(sampleBuffer),
              isFrameComplete(sampleBuffer),
              let writer,
              let videoInput,
              writer.status == .writing,
              // Dropping a frame is better than blocking the capture queue.
              videoInput.isReadyForMoreMediaData
        else { return }

        let presentationTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)

        if !hasStartedSession {
            writer.startSession(atSourceTime: presentationTime)
            sessionStartTime = presentationTime
            hasStartedSession = true
        }

        if let overlayRenderer, let adaptor = pixelBufferAdaptor {
            appendComposited(
                sampleBuffer,
                at: presentationTime,
                renderer: overlayRenderer,
                adaptor: adaptor
            )
        } else {
            videoInput.append(sampleBuffer)
        }
    }

    private func handleAudioSample(_ sampleBuffer: CMSampleBuffer) {
        guard hasStartedSession,
              let writer,
              writer.status == .writing,
              let audioMixer
        else { return }

        audioMixer.appendSystemAudio(sampleBuffer)
    }

    private func appendComposited(
        _ sampleBuffer: CMSampleBuffer,
        at presentationTime: CMTime,
        renderer: OverlayRenderer,
        adaptor: AVAssetWriterInputPixelBufferAdaptor
    ) {
        guard let screenBuffer = CMSampleBufferGetImageBuffer(sampleBuffer),
              let pool = adaptor.pixelBufferPool
        else { return }

        var destination: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &destination) == kCVReturnSuccess,
              let destination
        else { return }

        renderer.render(
            screen: screenBuffer,
            camera: cameraFrameProvider?(),
            into: destination
        )
        adaptor.append(destination, withPresentationTime: presentationTime)
    }

    /// SCStream also delivers idle, blank and suspended frames when nothing changes on
    /// screen. Writing those produces a corrupt-looking file, so only `.complete` frames pass.
    private func isFrameComplete(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(
            sampleBuffer,
            createIfNecessary: false
        ) as? [[SCStreamFrameInfo: Any]],
              let rawStatus = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: rawStatus)
        else { return false }

        return status == .complete
    }
}

// MARK: - SCStreamDelegate

extension ScreenRecorder: SCStreamDelegate {
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onStreamFailure?(error)
    }
}
