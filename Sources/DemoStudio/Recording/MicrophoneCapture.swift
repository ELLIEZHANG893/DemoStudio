import AVFoundation
import CoreMedia
import Foundation

/// Captures the default microphone into a short ring buffer of interleaved stereo Float32
/// frames at 48 kHz, which is the format the audio mixer expects.
///
/// Uses `AVCaptureSession` rather than `AVAudioEngine`. Engine's `prepare()` / `installTap`
/// raise Objective-C exceptions that Swift `do/catch` cannot catch, which previously aborted
/// the whole app the moment recording started with the mic on.
final class MicrophoneCapture: NSObject {
    private let session = AVCaptureSession()
    private let audioOutput = AVCaptureAudioDataOutput()
    private let sessionQueue = DispatchQueue(label: "com.demostudio.MicrophoneCapture.session")
    private let sampleQueue = DispatchQueue(
        label: "com.demostudio.MicrophoneCapture.samples",
        autoreleaseFrequency: .workItem
    )
    private let lock = NSLock()

    private let targetFormat: AVAudioFormat
    private var converter: AVAudioConverter?

    /// Interleaved stereo Float32, sized for one second at the target rate.
    private var ring: [Float]
    private var writeIndex = 0
    private var availableFrames = 0

    private let capacityFrames: Int
    private(set) var isRunning = false

    /// Fired on the sample queue when the mic is the sole audio source and the recorder
    /// should write each chunk as it arrives. Unused while system audio is driving the clock.
    var onMicOnlyBuffer: ((AVAudioPCMBuffer) -> Void)?

    override init() {
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: AudioCaptureSettings.sampleRate,
            channels: AVAudioChannelCount(AudioCaptureSettings.channelCount),
            interleaved: false
        ) else {
            preconditionFailure("failed to create mic target format")
        }
        targetFormat = format
        capacityFrames = Int(AudioCaptureSettings.sampleRate)
        ring = [Float](repeating: 0, count: capacityFrames * Int(format.channelCount))
        super.init()
    }

    func start(deviceID: String? = nil) throws {
        guard !isRunning else { return }
        guard MicrophonePermission.status == .granted else {
            throw RecordingError.microphonePermissionDenied
        }
        let chosen = deviceID.flatMap { AVCaptureDevice(uniqueID: $0) }
        guard let device = chosen ?? AVCaptureDevice.default(for: .audio) else {
            throw RecordingError.microphoneUnavailable
        }

        try sessionQueue.sync {
            try configure(device: device)
            session.startRunning()
        }
        isRunning = true
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        onMicOnlyBuffer = nil

        sessionQueue.sync {
            if session.isRunning { session.stopRunning() }
            for input in session.inputs { session.removeInput(input) }
            for output in session.outputs { session.removeOutput(output) }
        }

        lock.lock()
        writeIndex = 0
        availableFrames = 0
        converter = nil
        lock.unlock()
    }

    /// Removes up to `frameCount` of the oldest interleaved stereo frames from the ring.
    func pullInterleaved(frameCount: Int) -> [Float]? {
        lock.lock()
        defer { lock.unlock() }

        guard frameCount > 0, availableFrames >= frameCount else { return nil }

        let channels = Int(targetFormat.channelCount)
        var output = [Float](repeating: 0, count: frameCount * channels)
        let readStart = (writeIndex - availableFrames + capacityFrames) % capacityFrames

        for frame in 0..<frameCount {
            let index = (readStart + frame) % capacityFrames
            for channel in 0..<channels {
                output[frame * channels + channel] = ring[index * channels + channel]
            }
        }

        availableFrames -= frameCount
        return output
    }

    /// Like `pullInterleaved`, but pads with silence when the ring is short so a system-audio
    /// chunk can still be written without dropping the whole mix.
    func pullInterleavedOrSilence(frameCount: Int) -> [Float] {
        let channels = Int(targetFormat.channelCount)
        var output = [Float](repeating: 0, count: frameCount * channels)

        lock.lock()
        defer { lock.unlock() }

        let framesToCopy = min(frameCount, availableFrames)
        let silentPrefix = frameCount - framesToCopy
        let readStart = (writeIndex - availableFrames + capacityFrames) % capacityFrames

        for frame in 0..<framesToCopy {
            let index = (readStart + frame) % capacityFrames
            let outFrame = silentPrefix + frame
            for channel in 0..<channels {
                output[outFrame * channels + channel] = ring[index * channels + channel]
            }
        }

        availableFrames -= framesToCopy
        return output
    }

    // MARK: - Session

    private func configure(device: AVCaptureDevice) throws {
        session.beginConfiguration()
        defer { session.commitConfiguration() }

        for input in session.inputs { session.removeInput(input) }
        for output in session.outputs { session.removeOutput(output) }

        let input: AVCaptureDeviceInput
        do {
            input = try AVCaptureDeviceInput(device: device)
        } catch {
            throw RecordingError.microphoneSetupFailed(underlying: error)
        }

        guard session.canAddInput(input) else {
            throw RecordingError.microphoneSetupFailed(underlying: nil)
        }
        session.addInput(input)

        audioOutput.setSampleBufferDelegate(self, queue: sampleQueue)
        guard session.canAddOutput(audioOutput) else {
            throw RecordingError.microphoneSetupFailed(underlying: nil)
        }
        session.addOutput(audioOutput)
    }

    // MARK: - Conversion

    private func ingest(_ sampleBuffer: CMSampleBuffer) {
        guard let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer)
        else { return }

        var asbd = AudioStreamBasicDescription()
        guard let asbdPointer = CMAudioFormatDescriptionGetStreamBasicDescription(formatDescription)
        else { return }
        asbd = asbdPointer.pointee
        guard asbd.mSampleRate > 0, asbd.mChannelsPerFrame > 0,
              let sourceFormat = AVAudioFormat(streamDescription: &asbd)
        else { return }

        let frameCount = AVAudioFrameCount(CMSampleBufferGetNumSamples(sampleBuffer))
        guard frameCount > 0,
              let sourceBuffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: frameCount)
        else { return }
        sourceBuffer.frameLength = frameCount

        do {
            try sampleBuffer.copyPCMData(
                fromRange: 0..<Int(frameCount),
                into: sourceBuffer.mutableAudioBufferList
            )
        } catch {
            return
        }

        lock.lock()
        if converter == nil || converter?.inputFormat != sourceFormat {
            converter = AVAudioConverter(from: sourceFormat, to: targetFormat)
        }
        let activeConverter = converter
        lock.unlock()

        guard let activeConverter else { return }

        let ratio = targetFormat.sampleRate / sourceFormat.sampleRate
        let capacity = AVAudioFrameCount(Double(frameCount) * ratio) + 32
        guard let converted = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity)
        else { return }

        var error: NSError?
        var supplied = false
        let inputBlock: AVAudioConverterInputBlock = { _, outStatus in
            if supplied {
                outStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            outStatus.pointee = .haveData
            return sourceBuffer
        }
        let status = activeConverter.convert(to: converted, error: &error, withInputFrom: inputBlock)
        guard error == nil, status != .error, converted.frameLength > 0 else { return }

        push(converted)
        onMicOnlyBuffer?(converted)
    }

    private func push(_ buffer: AVAudioPCMBuffer) {
        guard let channels = buffer.floatChannelData else { return }
        let frameLength = Int(buffer.frameLength)
        let channelCount = Int(buffer.format.channelCount)

        lock.lock()
        defer { lock.unlock() }

        for frame in 0..<frameLength {
            for channel in 0..<min(channelCount, 2) {
                ring[writeIndex * 2 + channel] = channels[channel][frame]
            }
            if channelCount == 1 {
                ring[writeIndex * 2 + 1] = channels[0][frame]
            }
            writeIndex = (writeIndex + 1) % capacityFrames
            availableFrames = min(availableFrames + 1, capacityFrames)
        }
    }
}

// MARK: - AVCaptureAudioDataOutputSampleBufferDelegate

extension MicrophoneCapture: AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard isRunning, CMSampleBufferDataIsReady(sampleBuffer) else { return }
        ingest(sampleBuffer)
    }
}
