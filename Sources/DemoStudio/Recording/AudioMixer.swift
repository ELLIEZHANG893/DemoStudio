import AVFoundation
import CoreMedia
import Foundation

/// Turns microphone PCM and/or ScreenCaptureKit system-audio sample buffers into a single
/// AAC track on an `AVAssetWriterInput`.
///
/// When both sources are active, each system-audio chunk is the clock: matching mic frames
/// are pulled from the ring and mixed in, with the microphone gained a little higher so
/// narration stays on top. Mic-only mode writes each converted tap buffer as it arrives.
///
/// System-audio-only mode appends the SCStream buffers as-is — re-wrapping them is how an
/// earlier bug ended up with video files that contained no audio track at all.
final class AudioMixer {
    private let audioInput: AVAssetWriterInput
    private let microphone: MicrophoneCapture?
    private let captureMicrophone: Bool
    private let captureSystemAudio: Bool

    private let micGain: Float
    private let systemGain: Float

    /// Advanced after each mic-only append so timestamps stay contiguous.
    private var nextMicPTS: CMTime?

    /// Fixed Float32 stereo interleaved @ 48 kHz — the only format we ever hand the writer
    /// when we have remixed samples ourselves.
    private let mixFormat: AVAudioFormat
    private var mixFormatDescription: CMAudioFormatDescription?

    init(
        audioInput: AVAssetWriterInput,
        microphone: MicrophoneCapture?,
        settings: AudioCaptureSettings
    ) {
        self.audioInput = audioInput
        self.microphone = microphone
        self.captureMicrophone = settings.captureMicrophone
        self.captureSystemAudio = settings.captureSystemAudio
        self.micGain = AudioCaptureSettings.microphoneGain
        self.systemGain = AudioCaptureSettings.systemAudioGain

        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: AudioCaptureSettings.sampleRate,
            channels: AVAudioChannelCount(AudioCaptureSettings.channelCount),
            interleaved: true
        ) else {
            preconditionFailure("failed to create mix audio format")
        }
        mixFormat = format
        mixFormatDescription = format.formatDescription
    }

    func markAsFinished() {
        audioInput.markAsFinished()
    }

    // MARK: - System audio (drives the clock when enabled)

    func appendSystemAudio(_ sampleBuffer: CMSampleBuffer) {
        guard captureSystemAudio,
              CMSampleBufferDataIsReady(sampleBuffer),
              CMSampleBufferGetNumSamples(sampleBuffer) > 0,
              audioInput.isReadyForMoreMediaData
        else { return }

        // No mic in the mix — pass SCStream's buffer straight through. Remuxing it into a
        // hand-built PCM sample buffer previously failed silently and left the file mute.
        if !captureMicrophone {
            _ = audioInput.append(sampleBuffer)
            return
        }

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        var duration = CMSampleBufferGetDuration(sampleBuffer)
        let frameCount = CMSampleBufferGetNumSamples(sampleBuffer)
        if !duration.isValid || duration.value <= 0 {
            duration = CMTime(
                value: CMTimeValue(frameCount),
                timescale: CMTimeScale(AudioCaptureSettings.sampleRate)
            )
        }

        guard var systemPCM = Self.interleavedFloat32(from: sampleBuffer, frameCount: frameCount)
        else {
            // Keep system audio rather than dropping the whole chunk.
            _ = audioInput.append(sampleBuffer)
            return
        }

        applyGain(&systemPCM, gain: systemGain)

        if let microphone {
            var micPCM = microphone.pullInterleavedOrSilence(frameCount: frameCount)
            applyGain(&micPCM, gain: micGain)
            mixInPlace(system: &systemPCM, microphone: micPCM)
        }

        guard let mixed = makeSampleBuffer(
            interleavedFloat32: systemPCM,
            presentationTime: pts,
            duration: duration
        ) else {
            _ = audioInput.append(sampleBuffer)
            return
        }

        if !audioInput.append(mixed) {
            _ = audioInput.append(sampleBuffer)
        }
    }

    // MARK: - Microphone only

    func appendMicrophoneOnly(_ buffer: AVAudioPCMBuffer, sessionStartedAt start: CMTime) {
        guard captureMicrophone, !captureSystemAudio, audioInput.isReadyForMoreMediaData else {
            return
        }
        guard let channels = buffer.floatChannelData else { return }

        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0 else { return }
        let channelCount = Int(buffer.format.channelCount)
        var interleaved = [Float](repeating: 0, count: frameLength * 2)

        for frame in 0..<frameLength {
            let left = channels[0][frame]
            let right = channelCount > 1 ? channels[1][frame] : left
            interleaved[frame * 2] = left
            interleaved[frame * 2 + 1] = right
        }
        applyGain(&interleaved, gain: micGain)

        let pts = nextMicPTS ?? start
        let duration = CMTime(
            value: CMTimeValue(frameLength),
            timescale: CMTimeScale(AudioCaptureSettings.sampleRate)
        )
        guard let sampleBuffer = makeSampleBuffer(
            interleavedFloat32: interleaved,
            presentationTime: pts,
            duration: duration
        ) else { return }

        if audioInput.append(sampleBuffer) {
            nextMicPTS = CMTimeAdd(pts, duration)
        }
    }

    // MARK: - Mixing helpers

    private func applyGain(_ samples: inout [Float], gain: Float) {
        for index in samples.indices {
            samples[index] = max(-1, min(1, samples[index] * gain))
        }
    }

    private func mixInPlace(system: inout [Float], microphone: [Float]) {
        let count = min(system.count, microphone.count)
        for index in 0..<count {
            system[index] = max(-1, min(1, system[index] + microphone[index]))
        }
    }

    /// Builds a ready CMSampleBuffer whose block buffer memory is allocated up front.
    /// The previous path used `CMBlockBufferCreateWithMemoryBlock` without
    /// `kCMBlockBufferAssureMemoryNowFlag`, so `ReplaceDataBytes` wrote into nothing and
    /// every remixed append was silently discarded — leaving recordings with no audio track.
    private func makeSampleBuffer(
        interleavedFloat32 samples: [Float],
        presentationTime: CMTime,
        duration: CMTime
    ) -> CMSampleBuffer? {
        let frameCount = samples.count / AudioCaptureSettings.channelCount
        guard frameCount > 0,
              let formatDescription = mixFormatDescription,
              let pcmBuffer = AVAudioPCMBuffer(
                pcmFormat: mixFormat,
                frameCapacity: AVAudioFrameCount(frameCount)
              )
        else { return nil }

        pcmBuffer.frameLength = AVAudioFrameCount(frameCount)
        let byteCount = samples.count * MemoryLayout<Float>.size
        guard let dst = pcmBuffer.audioBufferList.pointee.mBuffers.mData else { return nil }
        samples.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            memcpy(dst, base, byteCount)
        }

        var sampleBuffer: CMSampleBuffer?
        var timing = CMSampleTimingInfo(
            duration: CMTime(
                value: 1,
                timescale: CMTimeScale(AudioCaptureSettings.sampleRate)
            ),
            presentationTimeStamp: presentationTime,
            decodeTimeStamp: .invalid
        )

        // Per-sample duration above; overall buffer duration is still tracked by frame count.
        _ = duration

        let createStatus = CMSampleBufferCreate(
            allocator: kCFAllocatorDefault,
            dataBuffer: nil,
            dataReady: false,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: formatDescription,
            sampleCount: frameCount,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 0,
            sampleSizeArray: nil,
            sampleBufferOut: &sampleBuffer
        )
        guard createStatus == noErr, let sampleBuffer else { return nil }

        let attachStatus = CMSampleBufferSetDataBufferFromAudioBufferList(
            sampleBuffer,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: 0,
            bufferList: pcmBuffer.audioBufferList
        )
        guard attachStatus == noErr else { return nil }
        return sampleBuffer
    }

    /// Converts a ScreenCaptureKit audio sample buffer into interleaved stereo Float32.
    private static func interleavedFloat32(
        from sampleBuffer: CMSampleBuffer,
        frameCount: Int
    ) -> [Float]? {
        guard frameCount > 0,
              let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(formatDescription)?.pointee
        else { return nil }

        let channelCount = max(1, Int(asbd.mChannelsPerFrame))
        let isFloat = asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let isNonInterleaved = asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        let bytesPerChannelSample = Int(asbd.mBitsPerChannel) / 8
        guard bytesPerChannelSample > 0 else { return nil }

        // Allocate an AudioBufferList big enough for non-interleaved channel buffers.
        let bufferCount = isNonInterleaved ? channelCount : 1
        let listByteSize = MemoryLayout<AudioBufferList>.size
            + MemoryLayout<AudioBuffer>.size * max(0, bufferCount - 1)
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: listByteSize,
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { raw.deallocate() }
        let listPointer = raw.bindMemory(to: AudioBufferList.self, capacity: 1)

        var blockBuffer: CMBlockBuffer?
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: listPointer,
            bufferListSize: listByteSize,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr else { return nil }

        var output = [Float](repeating: 0, count: frameCount * 2)
        let buffers = UnsafeMutableAudioBufferListPointer(listPointer)

        if isNonInterleaved {
            for channel in 0..<min(channelCount, 2) {
                guard let data = buffers[channel].mData else { continue }
                copyChannel(
                    from: data,
                    frameCount: frameCount,
                    isFloat: isFloat,
                    bitsPerChannel: Int(asbd.mBitsPerChannel),
                    into: &output,
                    destinationChannel: channel
                )
            }
            if channelCount == 1 {
                for frame in 0..<frameCount {
                    output[frame * 2 + 1] = output[frame * 2]
                }
            }
        } else {
            guard let data = buffers[0].mData else { return nil }
            if isFloat {
                let pointer = data.assumingMemoryBound(to: Float.self)
                if channelCount >= 2 {
                    for frame in 0..<frameCount {
                        output[frame * 2] = pointer[frame * channelCount]
                        output[frame * 2 + 1] = pointer[frame * channelCount + 1]
                    }
                } else {
                    for frame in 0..<frameCount {
                        let sample = pointer[frame]
                        output[frame * 2] = sample
                        output[frame * 2 + 1] = sample
                    }
                }
            } else if asbd.mBitsPerChannel == 16 {
                let pointer = data.assumingMemoryBound(to: Int16.self)
                let scale: Float = 1.0 / Float(Int16.max)
                if channelCount >= 2 {
                    for frame in 0..<frameCount {
                        output[frame * 2] = Float(pointer[frame * channelCount]) * scale
                        output[frame * 2 + 1] = Float(pointer[frame * channelCount + 1]) * scale
                    }
                } else {
                    for frame in 0..<frameCount {
                        let sample = Float(pointer[frame]) * scale
                        output[frame * 2] = sample
                        output[frame * 2 + 1] = sample
                    }
                }
            } else {
                return nil
            }
        }

        return output
    }

    private static func copyChannel(
        from data: UnsafeMutableRawPointer,
        frameCount: Int,
        isFloat: Bool,
        bitsPerChannel: Int,
        into output: inout [Float],
        destinationChannel: Int
    ) {
        if isFloat {
            let pointer = data.assumingMemoryBound(to: Float.self)
            for frame in 0..<frameCount {
                output[frame * 2 + destinationChannel] = pointer[frame]
            }
        } else if bitsPerChannel == 16 {
            let pointer = data.assumingMemoryBound(to: Int16.self)
            let scale: Float = 1.0 / Float(Int16.max)
            for frame in 0..<frameCount {
                output[frame * 2 + destinationChannel] = Float(pointer[frame]) * scale
            }
        }
    }
}
