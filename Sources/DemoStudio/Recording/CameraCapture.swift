// AVFoundation's capture classes predate Sendable annotations; the session is only ever
// touched on `sessionQueue`, so the warnings it raises here are noise.
@preconcurrency import AVFoundation
import CoreVideo
import Foundation

/// Runs an `AVCaptureSession` purely as a frame source: it hands the newest camera frame to
/// whoever asks, and offers a preview layer for the on-screen bubble.
///
/// Frames are intentionally not written to their own file yet. When the editor needs to move
/// the bubble after the fact, this class gains an `AVAssetWriter` alongside the existing
/// output and compositing moves to export time.
/// Safe to hand across queues because the session is only reconfigured on `sessionQueue` and
/// the shared frame is guarded by `frameLock`.
final class CameraCapture: NSObject, @unchecked Sendable {
    private let session = AVCaptureSession()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let sessionQueue = DispatchQueue(label: "com.demostudio.CameraCapture.session")
    private let frameQueue = DispatchQueue(label: "com.demostudio.CameraCapture.frames")

    private let frameLock = NSLock()
    private var newestFrame: CVPixelBuffer?

    private(set) var isRunning = false

    /// The bubble is at most 300pt at 2x, so 720p is already more detail than the overlay
    /// can show and costs far less than the camera's native format.
    private let preset: AVCaptureSession.Preset = .hd1280x720

    // MARK: - Lifecycle

    func start() async throws {
        guard !isRunning else { return }
        guard CameraPermission.status == .granted else {
            throw RecordingError.cameraPermissionDenied
        }
        guard let device = AVCaptureDevice.default(for: .video) else {
            throw RecordingError.cameraUnavailable
        }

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
    }
}
