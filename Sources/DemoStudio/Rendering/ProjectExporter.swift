@preconcurrency import AVFoundation
import Foundation

enum ExportResolution: String, CaseIterable, Identifiable {
    case hd720
    case fullHD
    case quadHD
    case uhd4K

    var id: String { rawValue }

    var title: String {
        switch self {
        case .hd720: return "720p"
        case .fullHD: return "1080p"
        case .quadHD: return "1440p"
        case .uhd4K: return "4K"
        }
    }

    /// Always 16:9.
    var size: CGSize {
        switch self {
        case .hd720: return CGSize(width: 1280, height: 720)
        case .fullHD: return CGSize(width: 1920, height: 1080)
        case .quadHD: return CGSize(width: 2560, height: 1440)
        case .uhd4K: return CGSize(width: 3840, height: 2160)
        }
    }
}

/// How hard to compress. Screen demos are mostly still frames with sharp text, so H.264 at a
/// modest bitrate already looks clean; the system's "highest quality" preset spends several
/// times more bits than anyone can see.
enum ExportQuality: String, CaseIterable, Identifiable {
    case compact
    case standard
    case high

    var id: String { rawValue }

    var title: String {
        switch self {
        case .compact: return "小文件"
        case .standard: return "标准"
        case .high: return "高画质"
        }
    }

    var hint: String {
        switch self {
        case .compact: return "适合微信、邮件、网页嵌入，文字依然清晰"
        case .standard: return "适合大多数分享与上传平台"
        case .high: return "适合二次剪辑或画面变化很多的录制"
        }
    }

    /// Bits per pixel per frame at 1080p.
    fileprivate var bitsPerPixel: Double {
        switch self {
        case .compact: return 0.035
        case .standard: return 0.06
        case .high: return 0.11
        }
    }
}

struct ExportOptions: Equatable {
    var resolution: ExportResolution = .fullHD
    var frameRate: Int = 60
    var quality: ExportQuality = .standard
    var writesSRT = true

    static let audioBitRate = 160_000

    /// Larger frames need fewer bits per pixel, and lower frame rates need more per frame.
    var videoBitRate: Int {
        let size = resolution.size
        let pixels = size.width * size.height
        let sizeFactor = pow((1920.0 * 1080.0) / pixels, 0.25)
        let rateFactor = frameRate <= 30 ? 1.35 : 1.0
        let bits = pixels * Double(frameRate) * quality.bitsPerPixel * sizeFactor * rateFactor
        return max(1_500_000, Int(bits))
    }

    /// Upper estimate of the file size; still content usually comes out smaller.
    func estimatedBytes(duration: Double) -> Int64 {
        Int64(Double(videoBitRate + Self.audioBitRate) / 8 * max(duration, 0))
    }
}

/// Renders a project to MP4 with exactly the renderer the preview uses, encoding at a bitrate
/// chosen from `ExportOptions` instead of the system preset's.
final class ProjectExporter: @unchecked Sendable {
    private let lock = NSLock()
    private var reader: AVAssetReader?
    private var writer: AVAssetWriter?
    private var isCancelled = false

    func export(
        package: URL,
        manifest: ProjectManifest,
        cursorTrack: CursorTrack?,
        options: ExportOptions,
        to outputURL: URL,
        progress: @escaping @MainActor (Double) -> Void
    ) async throws {
        let composition = try await ProjectComposition.make(package: package, manifest: manifest)
        // A renderer of its own, so preview edits made during the export cannot leak in.
        let renderer = SceneRenderer(package: package, manifest: manifest, cursorTrack: cursorTrack)
        let frameRate = min(options.frameRate, max(manifest.screen.frameRate, 24))
        let renderSize = options.resolution.size
        let videoComposition = composition.videoComposition(
            renderer: renderer,
            renderSize: renderSize,
            frameRate: frameRate
        )

        let start = max(0, manifest.edit.trimStart)
        let end = max(manifest.effectiveTrimEnd, start + 0.1)
        let timeRange = CMTimeRange(
            start: CMTime(seconds: start, preferredTimescale: 600),
            end: CMTime(seconds: end, preferredTimescale: 600)
        )

        try? FileManager.default.removeItem(at: outputURL)
        try FileManager.default.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        let asset = composition.asset
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = timeRange
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true

        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let videoOutput = AVAssetReaderVideoCompositionOutput(
            videoTracks: videoTracks,
            videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        )
        videoOutput.videoComposition = videoComposition
        videoOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOutput) else { throw ExportError.exporterUnavailable }
        reader.add(videoOutput)

        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(renderSize.width),
            AVVideoHeightKey: Int(renderSize.height),
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: options.videoBitRate,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoH264EntropyModeKey: AVVideoH264EntropyModeCABAC,
                AVVideoExpectedSourceFrameRateKey: frameRate,
                AVVideoMaxKeyFrameIntervalDurationKey: 2,
                AVVideoAllowFrameReorderingKey: true
            ]
        ])
        videoInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoInput) else { throw ExportError.exporterUnavailable }
        writer.add(videoInput)

        var audioPair: (AVAssetReaderAudioMixOutput, AVAssetWriterInput)?
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        if !audioTracks.isEmpty {
            let audioOutput = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false
            ])
            audioOutput.audioMix = composition.audioMix
            let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: ExportOptions.audioBitRate
            ])
            audioInput.expectsMediaDataInRealTime = false
            if reader.canAdd(audioOutput), writer.canAdd(audioInput) {
                reader.add(audioOutput)
                writer.add(audioInput)
                audioPair = (audioOutput, audioInput)
            }
        }

        lock.withLock {
            self.reader = reader
            self.writer = writer
        }
        defer {
            lock.withLock {
                self.reader = nil
                self.writer = nil
            }
        }
        if cancelled { throw ExportError.cancelled }

        guard reader.startReading() else { throw ExportError.failed(reader.error) }
        guard writer.startWriting() else {
            reader.cancelReading()
            throw ExportError.failed(writer.error)
        }
        writer.startSession(atSourceTime: timeRange.start)

        let duration = timeRange.duration.seconds
        let startSeconds = timeRange.start.seconds
        let progressBox = ProgressBox()

        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                await Self.pump(output: videoOutput, input: videoInput, label: "video") { time in
                    progressBox.value = min(max((time.seconds - startSeconds) / duration, 0), 0.99)
                }
            }
            if let (audioOutput, audioInput) = audioPair {
                group.addTask {
                    await Self.pump(output: audioOutput, input: audioInput, label: "audio") { _ in }
                }
            }
            group.addTask {
                while !Task.isCancelled {
                    await progress(progressBox.value)
                    try? await Task.sleep(for: .milliseconds(120))
                    if progressBox.done { break }
                }
            }
            // Stop the progress poller once both pumps return.
            var finished = 0
            let pumps = audioPair == nil ? 1 : 2
            for await _ in group {
                finished += 1
                if finished == pumps { progressBox.done = true }
            }
        }

        if cancelled || reader.status == .failed {
            let error = reader.error
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: outputURL)
            if cancelled { throw ExportError.cancelled }
            throw ExportError.failed(error)
        }

        await writer.finishWriting()
        guard writer.status == .completed else {
            try? FileManager.default.removeItem(at: outputURL)
            if cancelled { throw ExportError.cancelled }
            throw ExportError.failed(writer.error)
        }

        await progress(1)
        if options.writesSRT, !manifest.edit.captions.isEmpty {
            let shifted = manifest.edit.captions.compactMap { cue -> SubtitleSegment? in
                let s = max(cue.start, start)
                let e = min(cue.end, end)
                guard e > s else { return nil }
                return SubtitleSegment(start: s - start, end: e - start, text: cue.text)
            }
            try? SRTWriter.write(shifted, to: outputURL.deletingPathExtension().appendingPathExtension("srt"))
        }
    }

    func cancel() {
        let (reader, writer) = lock.withLock { () -> (AVAssetReader?, AVAssetWriter?) in
            isCancelled = true
            return (self.reader, self.writer)
        }
        reader?.cancelReading()
        if writer?.status == .writing { writer?.cancelWriting() }
    }

    private var cancelled: Bool { lock.withLock { isCancelled } }

    /// Copies samples from the reader output to the writer input until either runs dry.
    private static func pump(
        output: AVAssetReaderOutput,
        input: AVAssetWriterInput,
        label: String,
        onSample: @escaping @Sendable (CMTime) -> Void
    ) async {
        let queue = DispatchQueue(label: "com.demostudio.export.\(label)", autoreleaseFrequency: .workItem)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let once = OnceFlag()
            input.requestMediaDataWhenReady(on: queue) {
                while input.isReadyForMoreMediaData {
                    let sample: CMSampleBuffer? = autoreleasepool { output.copyNextSampleBuffer() }
                    guard let sample else {
                        input.markAsFinished()
                        if once.claim() { continuation.resume() }
                        return
                    }
                    onSample(CMSampleBufferGetPresentationTimeStamp(sample))
                    if !input.append(sample) {
                        if once.claim() { continuation.resume() }
                        return
                    }
                }
            }
        }
    }
}

private final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = 0.0
    private var _done = false
    var value: Double {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
    var done: Bool {
        get { lock.withLock { _done } }
        set { lock.withLock { _done = newValue } }
    }
}

private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var used = false
    func claim() -> Bool {
        lock.withLock {
            if used { return false }
            used = true
            return true
        }
    }
}
