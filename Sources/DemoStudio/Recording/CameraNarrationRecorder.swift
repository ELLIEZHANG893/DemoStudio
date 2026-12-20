@preconcurrency import AVFoundation
import Foundation

/// Records a camera-and-microphone take for the editor's post-recording picture-in-picture.
final class CameraNarrationRecorder: NSObject, @unchecked Sendable {
    let session = AVCaptureSession()

    private let queue = DispatchQueue(label: "com.demostudio.CameraNarrationRecorder")
    private let movieOutput = AVCaptureMovieFileOutput()
    private var finishContinuation: CheckedContinuation<URL, Error>?
    private var startContinuation: CheckedContinuation<Void, Error>?
    private(set) var isRecording = false

    func start() async throws {
        guard !isRecording else { return }
        guard CameraPermission.status == .granted else {
            throw RecordingError.cameraPermissionDenied
        }
        guard MicrophonePermission.status == .granted else {
            throw RecordingError.microphonePermissionDenied
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                do {
                    try configureSession()
                    session.startRunning()
                    let directory = FileManager.default.temporaryDirectory
                        .appendingPathComponent("DemoStudio-Narration", isDirectory: true)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let url = directory.appendingPathComponent("Narration-\(UUID().uuidString).mov")
                    startContinuation = continuation
                    movieOutput.startRecording(to: url, recordingDelegate: self)
                    isRecording = true
                } catch {
                    session.stopRunning()
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func stop() async throws -> URL {
        guard isRecording else { throw RecordingError.cameraSetupFailed(underlying: nil) }
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                finishContinuation = continuation
                movieOutput.stopRecording()
                isRecording = false
            }
        }
    }

    func stopSession() {
        queue.async { [session] in
            if session.isRunning { session.stopRunning() }
        }
    }

    private func configureSession() throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .high

        for input in session.inputs { session.removeInput(input) }
        for output in session.outputs { session.removeOutput(output) }

        guard let camera = AVCaptureDevice.default(for: .video),
              let microphone = AVCaptureDevice.default(for: .audio)
        else { throw RecordingError.cameraUnavailable }

        let cameraInput = try AVCaptureDeviceInput(device: camera)
        let microphoneInput = try AVCaptureDeviceInput(device: microphone)
        guard session.canAddInput(cameraInput), session.canAddInput(microphoneInput),
              session.canAddOutput(movieOutput)
        else { throw RecordingError.cameraSetupFailed(underlying: nil) }
        session.addInput(cameraInput)
        session.addInput(microphoneInput)
        session.addOutput(movieOutput)
        if let connection = movieOutput.connection(with: .video),
           connection.isVideoMirroringSupported {
            // The renderer mirrors at draw time, which is a setting the user can flip.
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = false
        }
    }
}

extension CameraNarrationRecorder: AVCaptureFileOutputRecordingDelegate {
    func fileOutput(
        _ output: AVCaptureFileOutput,
        didStartRecordingTo fileURL: URL,
        from connections: [AVCaptureConnection]
    ) {
        queue.async { [self] in
            startContinuation?.resume()
            startContinuation = nil
        }
    }

    func fileOutput(
        _ output: AVCaptureFileOutput,
        didFinishRecordingTo outputFileURL: URL,
        from connections: [AVCaptureConnection],
        error: Error?
    ) {
        queue.async { [self] in
            if session.isRunning { session.stopRunning() }
            if let error {
                startContinuation?.resume(throwing: error)
                finishContinuation?.resume(throwing: error)
            } else {
                startContinuation?.resume()
                finishContinuation?.resume(returning: outputFileURL)
            }
            startContinuation = nil
            finishContinuation = nil
        }
    }
}
