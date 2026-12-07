import AppKit
import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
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
    private let sourceSize: CGSize
    private let screenContentRect: CGRect
    private let backgroundImage: CIImage
    private let screenMask: CIImage
    private let screenShadow: CIImage?
    private let bubble: Bubble?

    /// - Parameters:
    ///   - sourceSize: the aspect-preserving ScreenCaptureKit frame size before it is placed on
    ///     the landscape canvas.
    ///   - areaSize: the recorded area in points. The bubble keeps the same scale as its preview.
    ///   - overlay: nil composites the screen alone.
    init(
        videoSize: CGSize,
        sourceSize: CGSize,
        areaSize: CGSize,
        overlay: CameraOverlaySettings?,
        background: BackgroundSettings = .default
    ) {
        self.videoSize = videoSize
        self.sourceSize = sourceSize
        context = CIContext(options: [
            .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB) as Any,
            .cacheIntermediates: false
        ])
        let margin = background.isEnabled ? min(videoSize.width, videoSize.height) * 0.065 : 0
        screenContentRect = CGRect(origin: .zero, size: videoSize).insetBy(
            dx: margin,
            dy: margin
        )
        backgroundImage = background.isEnabled
            ? Self.makeBackground(settings: background, size: videoSize)
            : CIImage(color: CIColor(red: 0.035, green: 0.04, blue: 0.055)).cropped(
                to: CGRect(origin: .zero, size: videoSize)
            )
        let radius = background.isEnabled ? min(videoSize.width, videoSize.height) * 0.018 : 0
        screenMask = Self.makeMask(
            rect: screenContentRect,
            cornerRadius: radius,
            videoSize: videoSize
        )
        screenShadow = background.isEnabled
            ? Self.makeShadow(
                rect: screenContentRect,
                cornerRadius: radius,
                videoSize: videoSize,
                blur: min(videoSize.width, videoSize.height) * 0.025
            )
            : nil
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
        var screenImage = CIImage(cvPixelBuffer: screen)

        if let zoomCrop {
            screenImage = pushIn(screenImage, to: zoomCrop)
        }

        screenImage = aspectFit(screenImage, in: screenContentRect)
        var output = backgroundImage
        if let screenShadow { output = screenShadow.composited(over: output) }
        let maskedScreen = screenImage.applyingFilter("CIBlendWithAlphaMask", parameters: [
            kCIInputBackgroundImageKey: CIImage.empty(),
            kCIInputMaskImageKey: screenMask
        ])
        output = maskedScreen.composited(over: output)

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

    /// Scales `crop` up until it fills the captured source frame. Core Image's origin is
    /// bottom-left, the same convention the crop rect is expressed in.
    private func pushIn(_ image: CIImage, to crop: CGRect) -> CIImage {
        guard crop.width > 0, crop.height > 0 else { return image }
        let scale = sourceSize.width / crop.width

        let transform = CGAffineTransform(scaleX: scale, y: scale)
            .concatenating(
                CGAffineTransform(translationX: -crop.minX * scale, y: -crop.minY * scale)
            )

        return image
            .transformed(by: transform)
            // The crop moves in sub-pixel steps, which is what keeps the motion smooth; extending
            // the outermost pixels covers the hairline that rounding can leave along an edge.
            .clampedToExtent()
            .cropped(to: CGRect(origin: .zero, size: sourceSize))
    }

    /// Keeps the full source visible inside the framed 16:9 canvas.
    private func aspectFit(_ image: CIImage, in rect: CGRect) -> CIImage {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return image }
        let scale = min(rect.width / extent.width, rect.height / extent.height)
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let scaledExtent = scaled.extent
        let positioned = scaled.transformed(by: CGAffineTransform(
            translationX: rect.minX + (rect.width - scaledExtent.width) / 2 - scaledExtent.minX,
            y: rect.minY + (rect.height - scaledExtent.height) / 2 - scaledExtent.minY
        ))
        return positioned.cropped(to: rect)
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

    private static func makeBackground(settings: BackgroundSettings, size: CGSize) -> CIImage {
        let rect = CGRect(origin: .zero, size: size)
        if settings.preset == .custom,
           let path = settings.customImagePath,
           let source = CIImage(contentsOf: URL(fileURLWithPath: path)),
           source.extent.width > 0,
           source.extent.height > 0 {
            let scale = max(size.width / source.extent.width, size.height / source.extent.height)
            let scaled = source.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let extent = scaled.extent
            return scaled
                .transformed(by: CGAffineTransform(
                    translationX: (size.width - extent.width) / 2 - extent.minX,
                    y: (size.height - extent.height) / 2 - extent.minY
                ))
                .cropped(to: rect)
        }

        let colors: (CIColor, CIColor)
        switch settings.preset {
        case .warm:
            colors = (CIColor(red: 0.99, green: 0.82, blue: 0.64), CIColor(red: 0.66, green: 0.45, blue: 0.62))
        case .lilac:
            colors = (CIColor(red: 0.88, green: 0.82, blue: 0.98), CIColor(red: 0.60, green: 0.62, blue: 0.88))
        case .ocean:
            colors = (CIColor(red: 0.58, green: 0.83, blue: 0.90), CIColor(red: 0.20, green: 0.38, blue: 0.65))
        case .custom:
            colors = (CIColor(red: 0.99, green: 0.82, blue: 0.64), CIColor(red: 0.66, green: 0.45, blue: 0.62))
        }

        let gradient = CIFilter.linearGradient()
        gradient.point0 = CGPoint(x: 0, y: 0)
        gradient.point1 = CGPoint(x: size.width, y: size.height)
        gradient.color0 = colors.0
        gradient.color1 = colors.1
        return gradient.outputImage?.cropped(to: rect)
            ?? CIImage(color: colors.0).cropped(to: rect)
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
