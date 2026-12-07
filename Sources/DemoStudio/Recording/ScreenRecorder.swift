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
    private var compositor: FrameCompositor?
    /// Only set when the click zoom is on. Read on the sample queue, written to from the main
    /// thread through its own lock.
    private var zoomFollower: ZoomFollower?
    private var clickMonitor: ClickMonitor?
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
    /// Receives the same rendered frames that are appended to the movie, for live preview.
    var onCompositedFrame: ((CVPixelBuffer) -> Void)?

    // MARK: - Lifecycle

    /// - Parameters:
    ///   - cameraFrame: supplies the newest camera frame, or nil to record the screen alone.
    ///   - zoom: whether the frame pushes in on mouse clicks, which is baked into the file.
    ///   - excludedWindowIDs: windows that must not appear in the recording, which is how the
    ///     on-screen camera bubble is kept from being captured twice.
    ///   - audio: which audio sources to mix into the file.
    func startRecording(
        settings: RecordingSettings,
        overlay: CameraOverlaySettings = .default,
        zoom: ZoomFollowSettings = .default,
        background: BackgroundSettings = .default,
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
        let filter: SCContentFilter
        let areaRect: CGRect
        if let selectedWindow = settings.window {
            guard let window = content.windows.first(where: { $0.windowID == selectedWindow.windowID }) else {
                throw RecordingError.noWindowAvailable
            }
            filter = SCContentFilter(desktopIndependentWindow: window)
            areaRect = selectedWindow.frame
        } else {
            let excludedWindows = content.windows.filter { excludedWindowIDs.contains($0.windowID) }
            filter = SCContentFilter(display: display, excludingWindows: excludedWindows)
            areaRect = settings.region?.rect
                ?? CGRect(origin: .zero, size: filter.contentRect.size)
        }

        // Everything downstream is expressed against the recorded area, which is the region when
        // there is one and the whole display otherwise. Only the main display is recorded and its
        // AppKit frame starts at the origin, so a full-screen area is the content rect at (0, 0).
        let areaSizeInPoints = areaRect.size
        let scale = CGFloat(filter.pointPixelScale)
        let captureSize = settings.capturePixelSize(
            forNativePixelSize: CGSize(
                width: areaSizeInPoints.width * scale,
                height: areaSizeInPoints.height * scale
            )
        )
        let outputSize = settings.outputPixelSize(
            forNativePixelSize: CGSize(
                width: areaSizeInPoints.width * scale,
                height: areaSizeInPoints.height * scale
            )
        )
        // Every capture is composited onto a 16:9 background canvas, even without a camera or zoom.
        let hasCamera = overlay.isEnabled && cameraFrame != nil
        let shouldComposite = true

        let url = try OutputLocation.makeRecordingURL()
        try prepareWriter(
            at: url,
            outputSize: outputSize,
            settings: settings,
            composited: shouldComposite,
            audio: audio
        )

        if shouldComposite {
            compositor = FrameCompositor(
                videoSize: outputSize,
                sourceSize: captureSize,
                areaSize: areaSizeInPoints,
                overlay: hasCamera ? overlay : nil,
                background: background
            )
        }
        if hasCamera {
            cameraFrameProvider = cameraFrame
        }
        if zoom.isEnabled {
            zoomFollower = ZoomFollower(
                videoSize: captureSize,
                areaRect: areaRect,
                settings: zoom
            )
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
                captureSize: captureSize,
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

        // Started only once capture is live, so a click made while the stream was still coming
        // up cannot leave the very first frames already pushed in.
        if let zoomFollower {
            clickMonitor = await MainActor.run {
                let monitor = ClickMonitor()
                monitor.start(
                    onPress: { zoomFollower.registerPress(atScreenPoint: $0) },
                    onDrag: { zoomFollower.registerDrag(toScreenPoint: $0) }
                )
                return monitor
            }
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

        stopClickMonitoring()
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

    static func availableWindows() async throws -> [CaptureWindow] {
        let content = try await SCShareableContent.excludingDesktopWindows(
            false,
            onScreenWindowsOnly: true
        )
        let displayID = CGMainDisplayID()
        let display = content.displays.first { $0.displayID == displayID }
            ?? content.displays.first
        let screen = NSScreen.screens.first { candidate in
            (candidate.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
                .uint32Value == display?.displayID
        } ?? NSScreen.main

        guard let screen else { throw RecordingError.noDisplayAvailable }

        return content.windows.compactMap { window in
            guard window.isOnScreen,
                  window.owningApplication?.bundleIdentifier != Bundle.main.bundleIdentifier,
                  let title = window.title?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !title.isEmpty,
                  window.frame.width >= 120,
                  window.frame.height >= 80
            else { return nil }

            let frame = CGRect(
                x: screen.frame.minX + window.frame.minX,
                y: screen.frame.maxY - window.frame.maxY,
                width: window.frame.width,
                height: window.frame.height
            )
            return CaptureWindow(
                windowID: window.windowID,
                applicationName: window.owningApplication?.applicationName ?? "应用",
                title: title,
                frame: frame
            )
        }
        .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    private func mainDisplay(in content: SCShareableContent) throws -> SCDisplay {
        let mainDisplayID = CGMainDisplayID()
        let display = content.displays.first { $0.displayID == mainDisplayID }
            ?? content.displays.first
        guard let display else { throw RecordingError.noDisplayAvailable }
        return display
    }

    private func makeConfiguration(
        captureSize: CGSize,
        settings: RecordingSettings,
        displaySize: CGSize,
        captureSystemAudio: Bool
    ) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.width = Int(captureSize.width)
        configuration.height = Int(captureSize.height)
        configuration.minimumFrameInterval = settings.frameRate.minimumFrameInterval
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.showsCursor = true
        configuration.scalesToFit = false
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
        compositor = nil
        zoomFollower = nil
        cameraFrameProvider = nil
        hasStartedSession = false
        sessionStartTime = .zero
    }

    /// The click polling would outlive a recording that ends by itself, so the stream failure
    /// path comes through here too.
    private func stopClickMonitoring() {
        guard let monitor = clickMonitor else { return }
        clickMonitor = nil
        Task { @MainActor in monitor.stop() }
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

        if let compositor, let adaptor = pixelBufferAdaptor {
            appendComposited(
                sampleBuffer,
                at: presentationTime,
                compositor: compositor,
                adaptor: adaptor
            )
        } else {
            videoInput.append(sampleBuffer)
            if let image = CMSampleBufferGetImageBuffer(sampleBuffer) {
                onCompositedFrame?(image)
            }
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
        compositor: FrameCompositor,
        adaptor: AVAssetWriterInputPixelBufferAdaptor
    ) {
        guard let screenBuffer = CMSampleBufferGetImageBuffer(sampleBuffer),
              let pool = adaptor.pixelBufferPool
        else { return }

        var destination: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &destination) == kCVReturnSuccess,
              let destination
        else { return }

        compositor.render(
            screen: screenBuffer,
            camera: cameraFrameProvider?(),
            // Driven by the frame's own timestamp, so the move is paced by the recording rather
            // than by how fast this queue happens to be running.
            zoomCrop: zoomFollower?.cropRect(atFrameSeconds: presentationTime.seconds),
            into: destination
        )
        adaptor.append(destination, withPresentationTime: presentationTime)
        onCompositedFrame?(destination)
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
        stopClickMonitoring()
        onStreamFailure?(error)
    }
}
