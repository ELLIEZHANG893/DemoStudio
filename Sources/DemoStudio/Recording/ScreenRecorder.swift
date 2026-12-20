@preconcurrency import AVFoundation
import AppKit
import CoreGraphics
import CoreMedia
import Foundation
import OSLog
import ScreenCaptureKit

private let log = Logger(subsystem: "com.demostudio.recorder", category: "ScreenRecorder")

/// Captures the chosen display, window or region with ScreenCaptureKit and writes it untouched —
/// no cursor, no background, no zoom — together with the mixed microphone and system audio.
/// Every effect is applied afterwards by the editor, so nothing here is irreversible.
final class ScreenRecorder: NSObject, @unchecked Sendable {
    struct Request {
        var target: CaptureTarget
        var settings: RecordingSettings
        var audio: AudioCaptureSettings
        var microphoneID: String?
        /// False hides the system pointer so the editor can draw a smooth, resizable one.
        var showsSystemCursor: Bool
        var excludedWindowIDs: Set<CGWindowID>
        var outputURL: URL
    }

    struct Started {
        /// The recorded area in global AppKit coordinates.
        var areaRect: CGRect
        var pixelSize: CGSize
    }

    struct Finished {
        var url: URL
        /// Host-clock seconds of the first written frame; every other track is aligned to it.
        var startHostTime: Double
        var duration: Double
    }

    private let sampleQueue = DispatchQueue(
        label: "com.demostudio.ScreenRecorder.samples",
        autoreleaseFrequency: .workItem
    )

    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var audioMixer: AudioMixer?
    private var microphone: MicrophoneCapture?
    private var hasStartedSession = false
    private var sessionStartTime: CMTime = .zero
    private var lastVideoTime: CMTime = .zero
    /// Only touched on `sampleQueue`. Cleared the moment a take ends, so finishing the file never
    /// depends on ScreenCaptureKit actually stopping the stream.
    private var acceptingSamples = false

    private var stream: SCStream?
    private var outputURL: URL?

    private(set) var isRecording = false

    /// Called when the stream dies on its own, for example if the display disconnects.
    var onStreamFailure: ((Error) -> Void)?
    /// Called once, on the sample queue, with the host time of the first frame.
    var onFirstFrame: ((Double) -> Void)?

    // MARK: - Lifecycle

    func start(_ request: Request) async throws -> Started {
        guard !isRecording else { throw RecordingError.alreadyRecording }
        guard ScreenPermission.isGranted else { throw RecordingError.permissionDenied }
        if request.audio.captureMicrophone, MicrophonePermission.status != .granted {
            throw RecordingError.microphonePermissionDenied
        }

        let content = try await shareableContent()
        let filter: SCContentFilter
        let areaRect: CGRect
        var sourceRect: CGRect?

        switch request.target {
        case .window(let selected):
            guard let window = content.windows.first(where: { $0.windowID == selected.windowID }) else {
                throw RecordingError.noWindowAvailable
            }
            filter = SCContentFilter(desktopIndependentWindow: window)
            areaRect = NSScreen.appKitRect(fromGlobalCG: window.frame)
        case .display(let id), .region(let id, _):
            guard let display = content.displays.first(where: { $0.displayID == id })
                    ?? content.displays.first,
                  let screen = NSScreen.screen(for: display.displayID) ?? NSScreen.main
            else { throw RecordingError.noDisplayAvailable }
            let excluded = content.windows.filter { request.excludedWindowIDs.contains($0.windowID) }
            filter = SCContentFilter(display: display, excludingWindows: excluded)
            if case .region(_, let rect) = request.target {
                let clipped = rect.intersection(screen.frame)
                guard clipped.width >= 32, clipped.height >= 32 else { throw RecordingError.regionTooSmall }
                areaRect = clipped
                // sourceRect is in display points with a top-left origin.
                sourceRect = CGRect(
                    x: clipped.minX - screen.frame.minX,
                    y: screen.frame.maxY - clipped.maxY,
                    width: clipped.width,
                    height: clipped.height
                )
            } else {
                areaRect = screen.frame
            }
        }

        let scale = CGFloat(filter.pointPixelScale)
        let pixelSize = request.settings.capturePixelSize(
            forNativePixelSize: CGSize(width: areaRect.width * scale, height: areaRect.height * scale)
        )

        try prepareWriter(at: request.outputURL, size: pixelSize, settings: request.settings, audio: request.audio)

        var activeMicrophone: MicrophoneCapture?
        if request.audio.captureMicrophone {
            let mic = MicrophoneCapture()
            try mic.start(deviceID: request.microphoneID)
            if !request.audio.captureSystemAudio {
                mic.onMicOnlyBuffer = { [weak self] buffer in
                    self?.sampleQueue.async {
                        guard let self, self.acceptingSamples, self.hasStartedSession,
                              let mixer = self.audioMixer else { return }
                        mixer.appendMicrophoneOnly(buffer, sessionStartedAt: self.sessionStartTime)
                    }
                }
            }
            activeMicrophone = mic
            microphone = mic
        }
        if let audioInput {
            audioMixer = AudioMixer(audioInput: audioInput, microphone: activeMicrophone, settings: request.audio)
        }

        let configuration = SCStreamConfiguration()
        configuration.width = Int(pixelSize.width)
        configuration.height = Int(pixelSize.height)
        configuration.minimumFrameInterval = request.settings.frameRate.minimumFrameInterval
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.showsCursor = request.showsSystemCursor
        configuration.scalesToFit = true
        configuration.queueDepth = 6
        if let sourceRect { configuration.sourceRect = sourceRect }
        configuration.capturesAudio = request.audio.captureSystemAudio
        if request.audio.captureSystemAudio {
            configuration.excludesCurrentProcessAudio = true
            configuration.sampleRate = Int(AudioCaptureSettings.sampleRate)
            configuration.channelCount = AudioCaptureSettings.channelCount
        }

        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
            if request.audio.captureSystemAudio {
                try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: sampleQueue)
            }
            sampleQueue.sync { acceptingSamples = true }
            try await stream.startCapture()
        } catch {
            sampleQueue.sync { acceptingSamples = false }
            activeMicrophone?.stop()
            microphone = nil
            audioMixer = nil
            discardWriter(deleting: request.outputURL)
            throw error
        }

        self.stream = stream
        outputURL = request.outputURL
        isRecording = true
        log.notice("capture started: \(Int(pixelSize.width))x\(Int(pixelSize.height))")
        return Started(areaRect: areaRect, pixelSize: pixelSize)
    }

    func stop() async throws -> Finished {
        guard isRecording, let stream, let outputURL else { throw RecordingError.notRecording }
        isRecording = false
        self.stream = nil
        self.outputURL = nil
        // The screen only delivers frames when something changes, so the take ends now, not at
        // the last frame that happened to arrive.
        let stopTime = CMClockGetTime(CMClockGetHostTimeClock())

        // Close the file first. `stopCapture()` has been seen to never return, and nothing about
        // saving the take should hang on it.
        microphone?.stop()
        microphone = nil
        let state = sampleQueue.sync { () -> (Bool, CMTime, CMTime) in
            acceptingSamples = false
            videoInput?.markAsFinished()
            audioMixer?.markAsFinished()
            return (hasStartedSession, sessionStartTime, lastVideoTime)
        }
        Self.stopStream(stream)

        guard let writer else { throw RecordingError.notRecording }
        guard state.0 else {
            discardWriter(deleting: outputURL)
            throw RecordingError.noFramesCaptured
        }

        let endTime = CMTimeMaximum(state.2, stopTime)
        writer.endSession(atSourceTime: endTime)
        let finished = await withDeadline(seconds: 20) { done in
            writer.finishWriting { done() }
        }
        let status = writer.status
        let writerError = writer.error
        log.notice("writer finished: \(finished), status \(status.rawValue)")
        clearWriterState()

        guard finished, status == .completed else {
            if !finished { writer.cancelWriting() }
            try? FileManager.default.removeItem(at: outputURL)
            throw RecordingError.writerFinishFailed(underlying: writerError)
        }
        return Finished(
            url: outputURL,
            startHostTime: state.1.seconds,
            duration: max(0, (endTime - state.1).seconds)
        )
    }

    /// Stops and throws the take away.
    func cancel() async {
        guard isRecording, let stream, let outputURL else { return }
        isRecording = false
        self.stream = nil
        self.outputURL = nil
        microphone?.stop()
        microphone = nil
        sampleQueue.sync { acceptingSamples = false }
        Self.stopStream(stream)
        discardWriter(deleting: outputURL)
    }

    /// Asks ScreenCaptureKit to stop without waiting for it: samples are already ignored, so a
    /// stream that takes long (or forever) to wind down only costs a few idle callbacks.
    private static func stopStream(_ stream: SCStream) {
        Task.detached {
            let stopped = await withDeadline(seconds: 5) { done in
                stream.stopCapture { _ in done() }
            }
            if !stopped { log.error("SCStream.stopCapture did not return within 5 s") }
        }
    }

    // MARK: - Discovery

    private func shareableContent() async throws -> SCShareableContent {
        do {
            return try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw ScreenPermission.isGranted ? error : RecordingError.permissionDenied
        }
    }

    /// Normal application windows, front to back.
    static func availableWindows() async throws -> [CaptureWindow] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let ownBundle = Bundle.main.bundleIdentifier
        // CGWindowList is ordered front to back; ScreenCaptureKit's list is not.
        let order = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? [])
            .compactMap { $0[kCGWindowNumber as String] as? CGWindowID }
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })

        return content.windows.compactMap { window -> CaptureWindow? in
            guard window.isOnScreen,
                  window.windowLayer == 0,
                  window.owningApplication?.bundleIdentifier != ownBundle,
                  window.frame.width >= 120,
                  window.frame.height >= 80
            else { return nil }
            let title = window.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let appName = window.owningApplication?.applicationName ?? "应用"
            return CaptureWindow(
                windowID: window.windowID,
                applicationName: appName,
                title: title.isEmpty ? appName : title,
                frame: NSScreen.appKitRect(fromGlobalCG: window.frame),
                bundleIdentifier: window.owningApplication?.bundleIdentifier
            )
        }
        .sorted { (rank[$0.windowID] ?? .max) < (rank[$1.windowID] ?? .max) }
    }

    // MARK: - Writer

    private func prepareWriter(
        at url: URL,
        size: CGSize,
        settings: RecordingSettings,
        audio: AudioCaptureSettings
    ) throws {
        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        } catch {
            throw RecordingError.writerSetupFailed(underlying: error)
        }

        let compression: [String: Any] = [
            AVVideoAverageBitRateKey: settings.averageBitRate(forOutputPixelSize: size),
            // A key frame every second keeps scrubbing in the editor responsive.
            AVVideoMaxKeyFrameIntervalKey: settings.frameRate.rawValue,
            AVVideoExpectedSourceFrameRateKey: settings.frameRate.rawValue,
            AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            AVVideoAllowFrameReorderingKey: false
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: compression,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ]
        ])
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else { throw RecordingError.writerSetupFailed(underlying: nil) }
        writer.add(input)

        if audio.capturesAny {
            let audioTrack = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: AudioCaptureSettings.sampleRate,
                AVNumberOfChannelsKey: AudioCaptureSettings.channelCount,
                AVEncoderBitRateKey: AudioCaptureSettings.aacBitRate
            ])
            audioTrack.expectsMediaDataInRealTime = true
            guard writer.canAdd(audioTrack) else { throw RecordingError.writerSetupFailed(underlying: nil) }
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
        hasStartedSession = false
        sessionStartTime = .zero
        lastVideoTime = .zero
    }
}

// MARK: - SCStreamOutput

extension ScreenRecorder: SCStreamOutput {
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        switch type {
        case .screen: handleScreenSample(sampleBuffer)
        case .audio: handleAudioSample(sampleBuffer)
        default: break
        }
    }

    private func handleScreenSample(_ sampleBuffer: CMSampleBuffer) {
        guard acceptingSamples,
              CMSampleBufferDataIsReady(sampleBuffer),
              isFrameComplete(sampleBuffer),
              let writer,
              let videoInput,
              writer.status == .writing,
              videoInput.isReadyForMoreMediaData
        else { return }

        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        if !hasStartedSession {
            writer.startSession(atSourceTime: time)
            sessionStartTime = time
            hasStartedSession = true
            onFirstFrame?(time.seconds)
        }
        if videoInput.append(sampleBuffer) {
            lastVideoTime = time
        }
    }

    private func handleAudioSample(_ sampleBuffer: CMSampleBuffer) {
        guard acceptingSamples, hasStartedSession, let writer, writer.status == .writing,
              let audioMixer else { return }
        audioMixer.appendSystemAudio(sampleBuffer)
    }

    /// SCStream also delivers idle frames when nothing changes; only complete ones are written.
    private func isFrameComplete(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let rawStatus = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: rawStatus)
        else { return false }
        return status == .complete
    }
}

// MARK: - SCStreamDelegate

extension ScreenRecorder: SCStreamDelegate {
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        log.error("stream stopped with error: \(error.localizedDescription)")
        onStreamFailure?(error)
    }
}

/// Runs a callback-style operation and waits for it, but never longer than `seconds`.
/// Returns false when the deadline won. The operation keeps running; only the wait ends.
func withDeadline(seconds: Double, _ operation: @escaping @Sendable (_ done: @escaping @Sendable () -> Void) -> Void) async -> Bool {
    final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Bool, Never>?
        init(_ continuation: CheckedContinuation<Bool, Never>) { self.continuation = continuation }
        func resume(_ value: Bool) {
            lock.lock()
            let pending = continuation
            continuation = nil
            lock.unlock()
            pending?.resume(returning: value)
        }
    }
    return await withCheckedContinuation { continuation in
        let once = Once(continuation)
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { once.resume(false) }
        operation { once.resume(true) }
    }
}
