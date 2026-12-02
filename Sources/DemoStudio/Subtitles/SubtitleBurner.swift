import AVFoundation
import AppKit
import CoreMedia
import CoreText
import Foundation

/// Burns subtitle cues into a new MP4 next to the original recording.
///
/// Draws captions with Core Graphics onto each decoded frame, then muxes the
/// original AAC audio back in. Writing audio concurrently with the reader/writer
/// loop previously produced captioned files with no audio track at all.
enum SubtitleBurner {
    static func burn(
        videoURL: URL,
        segments: [SubtitleSegment],
        outputURL: URL
    ) async throws {
        try await Task.detached(priority: .userInitiated) {
            try Self.burnSync(videoURL: videoURL, segments: segments, outputURL: outputURL)
        }.value
    }

    private static func burnSync(
        videoURL: URL,
        segments: [SubtitleSegment],
        outputURL: URL
    ) throws {
        let validSegments = segments.filter(\.isValid)
        guard !validSegments.isEmpty else {
            throw RecordingError.subtitleEmpty
        }

        let tempVideoURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("DemoStudio-burn-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: tempVideoURL) }

        try writeCaptionedVideoOnly(
            videoURL: videoURL,
            segments: validSegments,
            outputURL: tempVideoURL
        )
        try muxOriginalAudio(
            videoURL: tempVideoURL,
            audioFrom: videoURL,
            outputURL: outputURL
        )
    }

    // MARK: - Video with captions (no audio)

    private static func writeCaptionedVideoOnly(
        videoURL: URL,
        segments: [SubtitleSegment],
        outputURL: URL
    ) throws {
        let asset = AVURLAsset(url: videoURL)
        let videoTracks = asset.tracks(withMediaType: .video)
        guard let videoTrack = videoTracks.first else {
            throw RecordingError.subtitleBurnFailed(underlying: nil)
        }

        let naturalSize = videoTrack.naturalSize
        let transform = videoTrack.preferredTransform
        let transformed = CGRect(origin: .zero, size: naturalSize).applying(transform)
        var width = Int(abs(transformed.width).rounded())
        var height = Int(abs(transformed.height).rounded())
        if width % 2 != 0 { width -= 1 }
        if height % 2 != 0 { height -= 1 }
        width = max(2, width)
        height = max(2, height)
        let renderSize = CGSize(width: width, height: height)

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw RecordingError.subtitleBurnFailed(underlying: error)
        }

        let videoOutput = AVAssetReaderTrackOutput(
            track: videoTrack,
            outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ]
        )
        videoOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOutput) else {
            throw RecordingError.subtitleBurnFailed(underlying: nil)
        }
        reader.add(videoOutput)

        try? FileManager.default.removeItem(at: outputURL)
        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        } catch {
            throw RecordingError.subtitleBurnFailed(underlying: error)
        }

        let fps = Double(videoTrack.nominalFrameRate)
        let safeFPS = fps > 1 ? fps : 30
        let writerVideo = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: max(2_000_000, width * height * 4),
                    AVVideoExpectedSourceFrameRateKey: safeFPS,
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
                ]
            ]
        )
        writerVideo.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: writerVideo,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                // Lets Core Image write straight into the buffer instead of copying it back
                // through the CPU on every frame.
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary
            ]
        )
        guard writer.canAdd(writerVideo) else {
            throw RecordingError.subtitleBurnFailed(underlying: nil)
        }
        writer.add(writerVideo)

        guard reader.startReading() else {
            throw RecordingError.subtitleBurnFailed(underlying: reader.error)
        }
        guard writer.startWriting() else {
            throw RecordingError.subtitleBurnFailed(underlying: writer.error)
        }
        writer.startSession(atSourceTime: .zero)

        // Built once and reused for every frame. A CIContext carries its own Metal device,
        // shader cache and texture heap, so building one per frame walked a long recording
        // straight into tens of gigabytes.
        let renderContext = CIContext(options: [
            .workingColorSpace: NSNull(),
            .cacheIntermediates: false
        ])
        let captionStyle = CaptionStyle(renderSize: renderSize)

        var pixelBufferPool = adaptor.pixelBufferPool
        while let sample = videoOutput.copyNextSampleBuffer() {
            autoreleasepool {
                guard let imageBuffer = CMSampleBufferGetImageBuffer(sample) else { return }
                let pts = CMSampleBufferGetPresentationTimeStamp(sample)
                let seconds = CMTimeGetSeconds(pts)

                while !writerVideo.isReadyForMoreMediaData {
                    Thread.sleep(forTimeInterval: 0.002)
                }

                var outputBuffer: CVPixelBuffer?
                if let pool = pixelBufferPool {
                    CVPixelBufferPoolCreatePixelBuffer(nil, pool, &outputBuffer)
                }
                if outputBuffer == nil {
                    CVPixelBufferCreate(
                        nil,
                        width,
                        height,
                        kCVPixelFormatType_32BGRA,
                        [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary,
                        &outputBuffer
                    )
                    pixelBufferPool = adaptor.pixelBufferPool
                }
                guard let outputBuffer else { return }

                copyFrame(
                    source: imageBuffer,
                    destination: outputBuffer,
                    transform: transform,
                    renderSize: renderSize,
                    context: renderContext
                )
                // Only the frames that actually carry a cue pay for the CPU drawing, and for
                // the GPU sync that reading the buffer back forces.
                if let cue = segments.last(where: { seconds + 0.001 >= $0.start && seconds < $0.end }) {
                    drawCaption(cue, into: outputBuffer, style: captionStyle)
                }
                _ = adaptor.append(outputBuffer, withPresentationTime: pts)
            }
        }

        writerVideo.markAsFinished()
        let finish = DispatchSemaphore(value: 0)
        writer.finishWriting { finish.signal() }
        finish.wait()
        reader.cancelReading()

        guard writer.status == .completed else {
            throw RecordingError.subtitleBurnFailed(underlying: writer.error)
        }
    }

    // MARK: - Mux original audio

    private static func muxOriginalAudio(
        videoURL: URL,
        audioFrom originalURL: URL,
        outputURL: URL
    ) throws {
        let videoAsset = AVURLAsset(url: videoURL)
        let audioAsset = AVURLAsset(url: originalURL)
        let composition = AVMutableComposition()

        guard let sourceVideo = videoAsset.tracks(withMediaType: .video).first,
              let compositionVideo = composition.addMutableTrack(
                withMediaType: .video,
                preferredTrackID: kCMPersistentTrackID_Invalid
              )
        else {
            throw RecordingError.subtitleBurnFailed(underlying: nil)
        }

        let duration = videoAsset.duration
        let timeRange = CMTimeRange(start: .zero, duration: duration)
        try compositionVideo.insertTimeRange(timeRange, of: sourceVideo, at: .zero)
        compositionVideo.preferredTransform = sourceVideo.preferredTransform

        if let sourceAudio = audioAsset.tracks(withMediaType: .audio).first,
           let compositionAudio = composition.addMutableTrack(
            withMediaType: .audio,
            preferredTrackID: kCMPersistentTrackID_Invalid
           )
        {
            let audioDuration = min(duration, audioAsset.duration)
            let audioRange = CMTimeRange(start: .zero, duration: audioDuration)
            try? compositionAudio.insertTimeRange(audioRange, of: sourceAudio, at: .zero)
        }

        try? FileManager.default.removeItem(at: outputURL)

        // Prefer passthrough so we keep the original AAC bitstream when possible.
        let preset = AVAssetExportPresetPassthrough
        guard let export = AVAssetExportSession(asset: composition, presetName: preset)
            ?? AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality)
        else {
            throw RecordingError.subtitleBurnFailed(underlying: nil)
        }
        export.outputURL = outputURL
        export.outputFileType = .mp4

        let semaphore = DispatchSemaphore(value: 0)
        export.exportAsynchronously { semaphore.signal() }
        semaphore.wait()

        if export.status == .completed {
            return
        }

        // Passthrough can fail when track layouts differ; fall back to a re-encode.
        try? FileManager.default.removeItem(at: outputURL)
        guard let fallback = AVAssetExportSession(
            asset: composition,
            presetName: AVAssetExportPresetHighestQuality
        ) else {
            throw RecordingError.subtitleBurnFailed(underlying: export.error)
        }
        fallback.outputURL = outputURL
        fallback.outputFileType = .mp4
        let again = DispatchSemaphore(value: 0)
        fallback.exportAsynchronously { again.signal() }
        again.wait()

        guard fallback.status == .completed else {
            throw RecordingError.subtitleBurnFailed(underlying: fallback.error ?? export.error)
        }
    }

    // MARK: - Drawing

    /// Everything about a caption that depends only on the frame size, worked out once rather
    /// than on each of the thousands of frames.
    private struct CaptionStyle {
        let renderSize: CGSize
        let fontSize: CGFloat
        let colorSpace: CGColorSpace
        let attributes: [NSAttributedString.Key: Any]

        init(renderSize: CGSize) {
            self.renderSize = renderSize
            fontSize = max(32, min(renderSize.height * 0.055, 72))
            colorSpace = CGColorSpaceCreateDeviceRGB()
            attributes = [
                .font: CTFontCreateWithName("PingFangSC-Semibold" as CFString, fontSize, nil),
                .foregroundColor: NSColor.white,
                .strokeColor: NSColor.black,
                .strokeWidth: -3.0
            ]
        }
    }

    private static func copyFrame(
        source: CVPixelBuffer,
        destination: CVPixelBuffer,
        transform: CGAffineTransform,
        renderSize: CGSize,
        context: CIContext
    ) {
        var image = CIImage(cvPixelBuffer: source).transformed(by: transform)
        image = image.transformed(
            by: CGAffineTransform(
                translationX: -image.extent.origin.x,
                y: -image.extent.origin.y
            )
        )
        let bounds = CGRect(origin: .zero, size: renderSize)
        // Buffers come back from a pool still holding an earlier frame, so anything the video
        // does not cover has to be painted over rather than left behind.
        let opaque = image.composited(over: CIImage(color: .black).cropped(to: bounds))
        context.render(opaque, to: destination, bounds: bounds, colorSpace: nil)
    }

    private static func drawCaption(
        _ cue: SubtitleSegment,
        into destination: CVPixelBuffer,
        style: CaptionStyle
    ) {
        CVPixelBufferLockBaseAddress(destination, [])
        defer { CVPixelBufferUnlockBaseAddress(destination, []) }

        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(destination),
            width: CVPixelBufferGetWidth(destination),
            height: CVPixelBufferGetHeight(destination),
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(destination),
            space: style.colorSpace,
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue
                | CGImageAlphaInfo.premultipliedFirst.rawValue
        ) else { return }

        let renderSize = style.renderSize
        let fontSize = style.fontSize
        let attributed = NSAttributedString(string: cue.text, attributes: style.attributes)
        let maxTextWidth = renderSize.width * 0.84
        let bounding = attributed.boundingRect(
            with: CGSize(width: maxTextWidth, height: renderSize.height * 0.3),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )

        let boxWidth = min(maxTextWidth, max(ceil(bounding.width) + fontSize * 1.3, fontSize * 4))
        let boxHeight = max(ceil(bounding.height) + fontSize * 0.85, fontSize * 1.6)
        let boxRect = CGRect(
            x: (renderSize.width - boxWidth) / 2,
            y: renderSize.height * 0.06,
            width: boxWidth,
            height: boxHeight
        )

        context.setFillColor(NSColor.black.withAlphaComponent(0.75).cgColor)
        context.addPath(
            CGPath(
                roundedRect: boxRect,
                cornerWidth: fontSize * 0.3,
                cornerHeight: fontSize * 0.3,
                transform: nil
            )
        )
        context.fillPath()

        let textRect = boxRect.insetBy(dx: fontSize * 0.35, dy: fontSize * 0.22)
        let framesetter = CTFramesetterCreateWithAttributedString(attributed)
        let frame = CTFramesetterCreateFrame(
            framesetter,
            CFRangeMake(0, attributed.length),
            CGPath(rect: textRect, transform: nil),
            nil
        )
        context.saveGState()
        CTFrameDraw(frame, context)
        context.restoreGState()
    }
}
