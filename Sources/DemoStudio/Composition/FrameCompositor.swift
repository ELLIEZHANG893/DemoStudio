import AppKit
import CoreGraphics
import CoreImage
import CoreVideo
import Foundation

/// Builds the frame that gets written: the screen image, optionally pushed in towards the last
/// click, with the camera bubble on top.
///
/// The zoom only moves the screen image. The bubble is an overlay rather than part of the
/// desktop, so it keeps its size and position no matter how far the camera has pushed in.
///
/// The bubble's mask, border ring and shadow only depend on the settings and the video size, so
/// they are rendered once up front and reused for every frame. Per frame the work is a crop, a
/// scale, a mask blend and two composites, all of which stay on the GPU.
final class FrameCompositor {
    /// Everything the bubble needs, precomputed. Nil when there is no camera, which happens when
    /// the zoom is the only reason to be compositing at all.
    private struct Bubble {
        let settings: CameraOverlaySettings
        let rect: CGRect
        /// Alpha mask that gives the bubble its shape.
        let mask: CIImage
        /// Drawn under the camera so the bubble lifts off the screen content.
        let shadow: CIImage?
        /// Drawn over the camera so the stroke is not clipped by the mask.
        let border: CIImage?
    }

    private let context: CIContext
    private let videoSize: CGSize
    private let bubble: Bubble?

    /// - Parameters:
    ///   - areaSize: the recorded area in points. The bubble keeps the same fraction of the frame
    ///     as it occupies on screen, so the recording matches the preview even when the output is
    ///     downscaled or only a region is being captured.
    ///   - overlay: nil composites the screen alone.
    init(videoSize: CGSize, areaSize: CGSize, overlay: CameraOverlaySettings?) {
        self.videoSize = videoSize
        context = CIContext(options: [
            .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB) as Any,
            .cacheIntermediates: false
        ])
        bubble = overlay.map { settings in
            Self.makeBubble(settings: settings, videoSize: videoSize, areaSize: areaSize)
        }
    }

    /// Composites one frame into `destination`.
    ///
    /// - Parameters:
    ///   - zoomCrop: the part of the screen image to fill the frame with, in video pixels with
    ///     the origin bottom-left. Nil keeps the screen at 1:1.
    ///   - camera: a nil frame still produces a correct frame, just without the bubble, which is
    ///     what happens while the camera is warming up.
    func render(
        screen: CVPixelBuffer,
        camera: CVPixelBuffer?,
        zoomCrop: CGRect?,
        into destination: CVPixelBuffer
    ) {
        var output = CIImage(cvPixelBuffer: screen)

        if let zoomCrop {
            output = pushIn(output, to: zoomCrop)
        }

        if let bubble, let camera, let image = makeBubbleImage(from: camera, bubble: bubble) {
            if let shadow = bubble.shadow {
                output = shadow.composited(over: output)
            }
            output = image.composited(over: output)
            if let border = bubble.border {
                output = border.composited(over: output)
            }
        }

        context.render(
            output,
            to: destination,
            bounds: CGRect(origin: .zero, size: videoSize),
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)
        )
    }

    // MARK: - Zoom

    /// Scales `crop` up until it fills the frame. Core Image's origin is bottom-left, the same
    /// convention the crop rect is expressed in, so no flip is involved.
    private func pushIn(_ image: CIImage, to crop: CGRect) -> CIImage {
        guard crop.width > 0, crop.height > 0 else { return image }
        let scale = videoSize.width / crop.width

        let transform = CGAffineTransform(scaleX: scale, y: scale)
            .concatenating(
                CGAffineTransform(translationX: -crop.minX * scale, y: -crop.minY * scale)
            )

        return image
            .transformed(by: transform)
            // The crop moves in sub-pixel steps, which is what keeps the motion smooth; extending
            // the outermost pixels covers the hairline that rounding can leave along an edge.
            .clampedToExtent()
            .cropped(to: CGRect(origin: .zero, size: videoSize))
    }

    // MARK: - Camera frame

    /// Aspect-fills the camera frame into the bubble square, then applies the shape mask.
    private func makeBubbleImage(from camera: CVPixelBuffer, bubble: Bubble) -> CIImage? {
        var image = CIImage(cvPixelBuffer: camera)
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return nil }

        if bubble.settings.isMirrored {
            image = image
                .transformed(by: CGAffineTransform(scaleX: -1, y: 1))
                .transformed(by: CGAffineTransform(translationX: extent.width, y: 0))
        }

        image = CameraLookFilter.apply(
            image,
            beauty: bubble.settings.beautyAmount,
            lighting: bubble.settings.lightingAmount
        )

        // Scale against the filtered frame — look filters preserve extent, but read it from the
        // image that will actually be transformed so a future filter cannot desync them.
        let filteredExtent = image.extent
        let scale = max(
            bubble.rect.width / filteredExtent.width,
            bubble.rect.height / filteredExtent.height
        )
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let scaledExtent = scaled.extent

        let offsetX = bubble.rect.minX - scaledExtent.minX
            - (scaledExtent.width - bubble.rect.width) / 2
        let offsetY = bubble.rect.minY - scaledExtent.minY
            - (scaledExtent.height - bubble.rect.height) / 2
        let positioned = scaled
            .transformed(by: CGAffineTransform(translationX: offsetX.rounded(), y: offsetY.rounded()))
            .cropped(to: bubble.rect)

        return positioned.applyingFilter("CIBlendWithAlphaMask", parameters: [
            kCIInputBackgroundImageKey: CIImage.empty(),
            kCIInputMaskImageKey: bubble.mask
        ])
    }

    // MARK: - Static decorations

    private static func makeBubble(
        settings: CameraOverlaySettings,
        videoSize: CGSize,
        areaSize: CGSize
    ) -> Bubble {
        let rect = settings.bubbleRect(inVideoSize: videoSize, areaSize: areaSize)
        let scale = settings.pixelsPerPoint(videoSize: videoSize, areaSize: areaSize)
        let radius = settings.shape.cornerRadius(forEdge: rect.width)

        return Bubble(
            settings: settings,
            rect: rect,
            mask: makeMask(rect: rect, cornerRadius: radius, videoSize: videoSize),
            shadow: settings.hasShadow
                ? makeShadow(
                    rect: rect,
                    cornerRadius: radius,
                    videoSize: videoSize,
                    blur: settings.shadowBlurInPoints * scale
                )
                : nil,
            border: settings.hasBorder
                ? makeBorder(
                    rect: rect,
                    cornerRadius: radius,
                    videoSize: videoSize,
                    lineWidth: settings.borderWidthInPoints * scale
                )
                : nil
        )
    }

    private static func makeMask(
        rect: CGRect,
        cornerRadius: CGFloat,
        videoSize: CGSize
    ) -> CIImage {
        let image = drawInVideoSpace(videoSize: videoSize) { context in
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.addPath(CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil))
            context.fillPath()
        }
        return image ?? CIImage.empty()
    }

    private static func makeBorder(
        rect: CGRect,
        cornerRadius: CGFloat,
        videoSize: CGSize,
        lineWidth: CGFloat
    ) -> CIImage? {
        drawInVideoSpace(videoSize: videoSize) { context in
            context.setStrokeColor(CGColor(gray: 1, alpha: 1))
            context.setLineWidth(lineWidth)
            // Inset by half the stroke so the ring stays inside the masked area.
            let path = CGPath(
                roundedRect: rect.insetBy(dx: lineWidth / 2, dy: lineWidth / 2),
                cornerWidth: max(0, cornerRadius - lineWidth / 2),
                cornerHeight: max(0, cornerRadius - lineWidth / 2),
                transform: nil
            )
            context.addPath(path)
            context.strokePath()
        }
    }

    private static func makeShadow(
        rect: CGRect,
        cornerRadius: CGFloat,
        videoSize: CGSize,
        blur: CGFloat
    ) -> CIImage? {
        drawInVideoSpace(videoSize: videoSize) { context in
            context.setShadow(
                offset: CGSize(width: 0, height: -blur * 0.35),
                blur: blur,
                color: CGColor(gray: 0, alpha: 0.45)
            )
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.addPath(CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil))
            context.fillPath()
        }
    }

    /// Renders into a transparent bitmap the size of the video, so the result can be
    /// composited without any further coordinate juggling.
    private static func drawInVideoSpace(
        videoSize: CGSize,
        _ draw: (CGContext) -> Void
    ) -> CIImage? {
        let width = Int(videoSize.width)
        let height = Int(videoSize.height)
        guard width > 0, height > 0,
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }

        draw(context)
        guard let image = context.makeImage() else { return nil }
        return CIImage(cgImage: image)
    }
}
