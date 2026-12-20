// AVFoundation's capture classes predate Sendable annotations; the session is only ever
// touched on `sessionQueue`, so the warnings it raises here are noise.
@preconcurrency import AVFoundation
import CoreVideo
import Foundation
import OSLog

private let cameraLog = Logger(subsystem: "com.demostudio.recorder", category: "Camera")

/// Runs an `AVCaptureSession` as a frame source: it hands the newest camera frame to the
/// on-screen bubble and, while recording, writes every frame to the take's own `camera.mov`
/// so the bubble can be restyled in the editor afterwards.
/// Safe to hand across queues because the session is only reconfigured on `sessionQueue` and
/// the shared frame is guarded by `frameLock`.
final class CameraCapture: NSObject, @unchecked Sendable {
    fileprivate let session = AVCaptureSession()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let sessionQueue = DispatchQueue(label: "com.demostudio.CameraCapture.session")
    fileprivate let frameQueue = DispatchQueue(
        label: "com.demostudio.CameraCapture.frames",
        autoreleaseFrequency: .workItem
    )

    private let frameLock = NSLock()
    private var newestFrame: CVPixelBuffer?
    /// Only touched on `frameQueue`.
    fileprivate var fileWriter: FileWriter?

    private(set) var isRunning = false

    /// The bubble is at most 300pt at 2x, so 720p is already more detail than the overlay
    /// can show and costs far less than the camera's native format.
    private let preset: AVCaptureSession.Preset = .hd1280x720

    // MARK: - Lifecycle

    /// Cameras the user can pick from, built-in first.
    static var availableDevices: [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera, .deskViewCamera],
            mediaType: .video,
            position: .unspecified
        ).devices
    }

    private(set) var deviceID: String?

    func start(deviceID: String? = nil) async throws {
        if isRunning, deviceID == self.deviceID { return }
        if isRunning { stop() }
        guard CameraPermission.status == .granted else {
            throw RecordingError.cameraPermissionDenied
        }
        let chosen = deviceID.flatMap { AVCaptureDevice(uniqueID: $0) }
        guard let device = chosen ?? AVCaptureDevice.default(for: .video) else {
            throw RecordingError.cameraUnavailable
        }
        self.deviceID = device.uniqueID

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            sessionQueue.async { [self] in
                do {
                    try configure(device: device)
                    session.startRunning()
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }

        isRunning = true
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false

        sessionQueue.async { [self] in
            if session.isRunning { session.stopRunning() }
        }

        frameLock.lock()
        newestFrame = nil
        frameLock.unlock()
    }

    /// The newest frame, or nil before the camera has warmed up.
    var newestPixelBuffer: CVPixelBuffer? {
        frameLock.lock()
        defer { frameLock.unlock() }
        return newestFrame
    }

    /// Mirrored to match what the recording will contain, so the preview is not misleading.
    @MainActor
    func makePreviewLayer(mirrored: Bool) -> AVCaptureVideoPreviewLayer {
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        if let connection = layer.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = mirrored
        }
        return layer
    }

    // MARK: - Configuration

    private func configure(device: AVCaptureDevice) throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }

        if session.canSetSessionPreset(preset) {
            session.sessionPreset = preset
        }

        for input in session.inputs { session.removeInput(input) }
        for output in session.outputs { session.removeOutput(output) }

        let input: AVCaptureDeviceInput
        do {
            input = try AVCaptureDeviceInput(device: device)
        } catch {
            throw RecordingError.cameraSetupFailed(underlying: error)
        }

        guard session.canAddInput(input) else {
            throw RecordingError.cameraSetupFailed(underlying: nil)
        }
        session.addInput(input)

        videoOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        // Compositing only ever uses the newest frame, so stale ones are pure overhead.
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: frameQueue)

        guard session.canAddOutput(videoOutput) else {
            throw RecordingError.cameraSetupFailed(underlying: nil)
        }
        session.addOutput(videoOutput)

        // Mirroring is applied by the renderer instead, so the captured frames stay pristine.
        if let connection = videoOutput.connection(with: .video),
           connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = false
        }
    }
}

// MARK: - AVCaptureVideoDataOutputSampleBufferDelegate

extension CameraCapture: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        frameLock.lock()
        newestFrame = pixelBuffer
        frameLock.unlock()
        appendToFile(sampleBuffer, pixelBuffer: pixelBuffer)
    }
}

// MARK: - Writing to its own file

extension CameraCapture {
    /// Starts saving every camera frame to `url`, so the bubble can be repositioned and
    /// restyled in the editor after the take.
    func beginWriting(to url: URL) throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 1280,
            AVVideoHeightKey: 720,
            AVVideoScalingModeKey: AVVideoScalingModeResizeAspectFill,
            // The bubble never shows more than ~900px even in a 4K export.
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 3_000_000]
        ])
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else { throw RecordingError.cameraSetupFailed(underlying: nil) }
        writer.add(input)
        // The adaptor must exist before writing starts: creating one afterwards raises an
        // Objective-C exception, which on the main thread silently wedges the main queue.
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        guard writer.startWriting() else { throw RecordingError.cameraSetupFailed(underlying: writer.error) }
        frameQueue.sync {
            fileWriter = FileWriter(writer: writer, input: input, adaptor: adaptor)
        }
    }

    /// Finishes the file. Returns the host-clock time of its first frame, or nil when nothing
    /// was written.
    func finishWriting() async -> Double? {
        let current: FileWriter? = frameQueue.sync {
            let value = fileWriter
            fileWriter = nil
            value?.input.markAsFinished()
            return value
        }
        guard let current, let first = current.firstHostTime, current.writer.status == .writing else {
            if let current {
                cameraLog.error("camera file not usable: status \(current.writer.status.rawValue), error \(current.writer.error?.localizedDescription ?? "none"), frames started \(current.firstHostTime != nil)")
                current.writer.cancelWriting()
            }
            return nil
        }
        let writer = current.writer
        let finished = await withDeadline(seconds: 10) { done in
            writer.finishWriting { done() }
        }
        guard finished, writer.status == .completed else {
            cameraLog.error("camera file did not finish: \(finished), status \(writer.status.rawValue), \(writer.error?.localizedDescription ?? "none")")
            if !finished { writer.cancelWriting() }
            return nil
        }
        return first
    }

    func cancelWriting() {
        frameQueue.sync {
            fileWriter?.writer.cancelWriting()
            fileWriter = nil
        }
    }

    private func appendToFile(_ sampleBuffer: CMSampleBuffer, pixelBuffer: CVPixelBuffer) {
        guard var current = fileWriter, current.writer.status == .writing else { return }
        // Capture timestamps run on the session clock; the screen runs on the host clock.
        let sessionTime = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let hostTime: CMTime
        if let clock = session.synchronizationClock {
            hostTime = CMSyncConvertTime(sessionTime, from: clock, to: CMClockGetHostTimeClock())
        } else {
            hostTime = sessionTime
        }
        if current.firstHostTime == nil {
            current.writer.startSession(atSourceTime: hostTime)
            current.firstHostTime = hostTime.seconds
            fileWriter = current
        }
        if current.input.isReadyForMoreMediaData,
           !current.adaptor.append(pixelBuffer, withPresentationTime: hostTime) {
            cameraLog.error("camera frame append failed: \(current.writer.error?.localizedDescription ?? "unknown")")
        }
    }
}

struct FileWriter {
    let writer: AVAssetWriter
    let input: AVAssetWriterInput
    let adaptor: AVAssetWriterInputPixelBufferAdaptor
    var firstHostTime: Double?
}
