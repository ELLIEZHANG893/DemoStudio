import AppKit
import CoreGraphics
import CoreImage
import CoreVideo
import Foundation

/// Draws the camera bubble on top of a screen frame.
///
/// The mask, the border ring and the shadow only depend on the settings and the video size, so
/// they are rendered once up front and reused for every frame. Per frame the work is a crop,
/// a mask blend and two composites, all of which stay on the GPU.
final class OverlayRenderer {
    private let context: CIContext
    private let videoSize: CGSize
    private let settings: CameraOverlaySettings
    private let bubbleRect: CGRect

    /// Alpha mask that gives the bubble its shape.
    private let maskImage: CIImage
    /// Drawn under the camera so the bubble lifts off the screen content.
    private let shadowImage: CIImage?
    /// Drawn over the camera so the stroke is not clipped by the mask.
    private let borderImage: CIImage?

    /// - Parameter areaSize: the recorded area in points. The bubble keeps the same fraction of
    ///   the frame as it occupies on screen, so the recording matches the preview even when the
    ///   output is downscaled or only a region is being captured.
    init(videoSize: CGSize, areaSize: CGSize, settings: CameraOverlaySettings) {
        self.videoSize = videoSize
        self.settings = settings
        bubbleRect = settings.bubbleRect(inVideoSize: videoSize, areaSize: areaSize)
        let scale = settings.pixelsPerPoint(videoSize: videoSize, areaSize: areaSize)

        context = CIContext(options: [
            .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB) as Any,
            .cacheIntermediates: false
        ])

        let radius = settings.shape.cornerRadius(forEdge: bubbleRect.width)
        maskImage = Self.makeMask(rect: bubbleRect, cornerRadius: radius, videoSize: videoSize)
        shadowImage = settings.hasShadow
            ? Self.makeShadow(
                rect: bubbleRect,
                cornerRadius: radius,
                videoSize: videoSize,
                blur: settings.shadowBlurInPoints * scale
            )
            : nil
        borderImage = settings.hasBorder
            ? Self.makeBorder(
                rect: bubbleRect,
                cornerRadius: radius,
                videoSize: videoSize,
                lineWidth: settings.borderWidthInPoints * scale
            )
            : nil
    }

    /// Composites `camera` over `screen` and writes the result into `destination`.
    /// Passing a nil camera frame still produces a correct frame, just without the bubble,
    /// which is what happens while the camera is warming up.
    func render(screen: CVPixelBuffer, camera: CVPixelBuffer?, into destination: CVPixelBuffer) {
        var output = CIImage(cvPixelBuffer: screen)

        if let camera, let bubble = makeBubbleImage(from: camera) {
            if let shadowImage {
                output = shadowImage.composited(over: output)
            }
            output = bubble.composited(over: output)
            if let borderImage {
                output = borderImage.composited(over: output)
            }
        }

        context.render(
            output,
            to: destination,
            bounds: CGRect(origin: .zero, size: videoSize),
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)
        )
    }

    // MARK: - Camera frame

    /// Aspect-fills the camera frame into the bubble square, then applies the shape mask.
    private func makeBubbleImage(from camera: CVPixelBuffer) -> CIImage? {
        var image = CIImage(cvPixelBuffer: camera)
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return nil }

        if settings.isMirrored {
            image = image
                .transformed(by: CGAffineTransform(scaleX: -1, y: 1))
                .transformed(by: CGAffineTransform(translationX: extent.width, y: 0))
        }

        image = CameraLookFilter.apply(
            image,
            beauty: settings.beautyAmount,
            lighting: settings.lightingAmount
        )

        // Scale against the filtered frame — look filters preserve extent, but read it from the
        // image that will actually be transformed so a future filter cannot desync them.
        let filteredExtent = image.extent
        let scale = max(
            bubbleRect.width / filteredExtent.width,
            bubbleRect.height / filteredExtent.height
        )
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let scaledExtent = scaled.extent

        let offsetX = bubbleRect.minX - scaledExtent.minX - (scaledExtent.width - bubbleRect.width) / 2
        let offsetY = bubbleRect.minY - scaledExtent.minY - (scaledExtent.height - bubbleRect.height) / 2
        let positioned = scaled
            .transformed(by: CGAffineTransform(translationX: offsetX.rounded(), y: offsetY.rounded()))
            .cropped(to: bubbleRect)

        return positioned.applyingFilter("CIBlendWithAlphaMask", parameters: [
            kCIInputBackgroundImageKey: CIImage.empty(),
            kCIInputMaskImageKey: maskImage
        ])
    }

    // MARK: - Static decorations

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
