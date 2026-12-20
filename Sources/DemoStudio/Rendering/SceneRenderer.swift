import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreText
import CoreVideo
import Foundation
import Metal

/// Draws one finished frame: background, the recording in a rounded floating window with the
/// virtual camera move applied, the redrawn cursor and its click effect, the camera bubble and
/// the caption.
///
/// The preview and the exporter both go through this class, so what the editor shows is what
/// the exported file contains. Edits arrive on the main thread through `update(edit:)` and are
/// published as an immutable snapshot, so the render thread never sees a half-applied change.
final class SceneRenderer: @unchecked Sendable {
    /// Everything one frame needs, frozen.
    private final class Snapshot {
        let edit: EditState
        let cursorPath: CursorPath?
        let zoom: ZoomEvaluator
        let backgroundImageURL: URL?

        init(edit: EditState, cursorPath: CursorPath?, zoom: ZoomEvaluator, backgroundImageURL: URL?) {
            self.edit = edit
            self.cursorPath = cursorPath
            self.zoom = zoom
            self.backgroundImageURL = backgroundImageURL
        }
    }

    let package: URL
    let manifest: ProjectManifest
    let sourcePixelSize: CGSize
    let areaPointSize: CGSize

    private let track: CursorTrack?
    private let lock = NSLock()
    private var snapshot: Snapshot
    private let cache = ImageCache()

    static let sharedContext: CIContext = {
        let options: [CIContextOption: Any] = [
            .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB) as Any,
            .cacheIntermediates: false
        ]
        if let device = MTLCreateSystemDefaultDevice() {
            return CIContext(mtlDevice: device, options: options)
        }
        return CIContext(options: options)
    }()

    private static let outputColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    init(package: URL, manifest: ProjectManifest, cursorTrack: CursorTrack?) {
        self.package = package
        self.manifest = manifest
        track = cursorTrack
        sourcePixelSize = CGSize(width: manifest.screen.pixelWidth, height: manifest.screen.pixelHeight)
        areaPointSize = CGSize(width: manifest.screen.pointWidth, height: manifest.screen.pointHeight)
        snapshot = Self.makeSnapshot(
            edit: manifest.edit,
            track: cursorTrack,
            duration: manifest.duration,
            reusing: nil,
            package: package
        )
    }

    var cursorPath: CursorPath? {
        lock.lock()
        defer { lock.unlock() }
        return snapshot.cursorPath
    }

    func update(edit: EditState) {
        lock.lock()
        let previous = snapshot
        lock.unlock()
        let next = Self.makeSnapshot(
            edit: edit,
            track: track,
            duration: manifest.duration,
            reusing: previous,
            package: package
        )
        lock.lock()
        snapshot = next
        lock.unlock()
    }

    private static func makeSnapshot(
        edit: EditState,
        track: CursorTrack?,
        duration: Double,
        reusing previous: Snapshot?,
        package: URL
    ) -> Snapshot {
        var path: CursorPath?
        if let track, track.sampleCount > 0 {
            if let previous, let old = previous.cursorPath, old.smoothing == edit.cursor.smoothing {
                path = old
            } else {
                path = CursorPath(track: track, duration: duration, smoothing: edit.cursor.smoothing)
            }
        }
        let zoom = ZoomEvaluator(segments: edit.zoomSegments, style: edit.zoom, cursor: path)
        let imageURL = edit.background.imageFile.map { package.appendingPathComponent($0) }
        return Snapshot(edit: edit, cursorPath: path, zoom: zoom, backgroundImageURL: imageURL)
    }

    // MARK: - Rendering

    func render(
        time: Double,
        screen: CVPixelBuffer,
        camera: CVPixelBuffer?,
        into destination: CVPixelBuffer
    ) {
        let size = CGSize(
            width: CVPixelBufferGetWidth(destination),
            height: CVPixelBufferGetHeight(destination)
        )
        let image = compose(
            time: time,
            screen: CIImage(cvPixelBuffer: screen),
            camera: camera.map { CIImage(cvPixelBuffer: $0) },
            outputSize: size
        )
        Self.sharedContext.render(
            image,
            to: destination,
            bounds: CGRect(origin: .zero, size: size),
            colorSpace: Self.outputColorSpace
        )
    }

    /// The camera state the zoom track produces at `time`, for drawing overlays in the editor.
    func cameraState(at time: Double) -> CameraState {
        lock.lock()
        let current = snapshot
        lock.unlock()
        return current.zoom.state(at: time)
    }

    /// Where the recording sits inside a canvas of `outputSize`.
    func screenFrame(outputSize: CGSize, edit: EditState? = nil) -> CGRect {
        lock.lock()
        let style = edit?.background ?? snapshot.edit.background
        lock.unlock()
        return Self.screenFrame(style: style, source: sourcePixelSize, outputSize: outputSize)
    }

    static func screenFrame(style: BackgroundStyle, source: CGSize, outputSize: CGSize) -> CGRect {
        let unit = outputSize.height / 1080
        let padding = style.kind == .none ? 0 : style.padding * unit
        let available = CGRect(origin: .zero, size: outputSize).insetBy(dx: padding, dy: padding)
        guard source.width > 0, source.height > 0, available.width > 0, available.height > 0 else {
            return CGRect(origin: .zero, size: outputSize)
        }
        let scale = min(available.width / source.width, available.height / source.height)
        let width = (source.width * scale).rounded()
        let height = (source.height * scale).rounded()
        return CGRect(
            x: (available.midX - width / 2).rounded(),
            y: (available.midY - height / 2).rounded(),
            width: width,
            height: height
        )
    }

    func compose(time: Double, screen: CIImage, camera: CIImage?, outputSize: CGSize) -> CIImage {
        lock.lock()
        let current = snapshot
        lock.unlock()

        let edit = current.edit
        let style = edit.background
        let unit = outputSize.height / 1080
        let canvas = CGRect(origin: .zero, size: outputSize)
        let frame = Self.screenFrame(style: style, source: sourcePixelSize, outputSize: outputSize)
        let radius = style.kind == .none ? 0 : min(style.cornerRadius * unit, frame.height / 2)
        let cameraState = current.zoom.state(at: time)
        let viewport = cameraState.viewport

        // 1. Screen through the virtual camera.
        let sourceExtent = screen.extent
        let sx = frame.width / (sourceExtent.width * viewport.width)
        let sy = frame.height / (sourceExtent.height * viewport.height)
        let transform = CGAffineTransform(
            a: sx, b: 0, c: 0, d: sy,
            tx: frame.minX - (sourceExtent.minX + viewport.minX * sourceExtent.width) * sx,
            ty: frame.minY - (sourceExtent.minY + viewport.minY * sourceExtent.height) * sy
        )
        var content = screen.clampedToExtent().transformed(by: transform)

        // 2. Cursor, drawn into the screen layer so the rounded mask clips it like real content.
        if edit.cursor.isVisible, !manifest.screen.cursorIsBakedIn, let path = current.cursorPath {
            content = drawCursor(
                over: content,
                time: time,
                path: path,
                style: edit.cursor,
                frame: frame,
                viewport: viewport
            )
        }

        content = content.cropped(to: frame)
        if radius > 0.5 {
            let mask = cache.image(for: "mask|\(frame)|\(radius)") {
                Self.drawImage(size: outputSize) { context in
                    context.setFillColor(CGColor(gray: 1, alpha: 1))
                    context.addPath(CGPath(roundedRect: frame, cornerWidth: radius, cornerHeight: radius, transform: nil))
                    context.fillPath()
                }
            }
            content = content.applyingFilter("CIBlendWithAlphaMask", parameters: [
                kCIInputBackgroundImageKey: CIImage.empty(),
                kCIInputMaskImageKey: mask
            ])
        }

        // 3. Background and the window's shadow.
        var output = backgroundImage(style: style, size: outputSize, imageURL: current.backgroundImageURL)
        if style.kind != .none, style.shadow > 0.01 {
            let shadow = cache.image(for: "shadow|\(frame)|\(radius)|\(style.shadow)") {
                Self.drawImage(size: outputSize) { context in
                    let path = CGPath(roundedRect: frame, cornerWidth: radius, cornerHeight: radius, transform: nil)
                    let strength = CGFloat(style.shadow)
                    // A wide soft ambient shadow plus a tighter contact shadow.
                    context.setShadow(
                        offset: CGSize(width: 0, height: -28 * unit * strength),
                        blur: 90 * unit * strength,
                        color: CGColor(gray: 0, alpha: 0.42 * strength)
                    )
                    context.setFillColor(CGColor(gray: 0, alpha: 1))
                    context.addPath(path)
                    context.fillPath()
                    context.setShadow(
                        offset: CGSize(width: 0, height: -6 * unit),
                        blur: 18 * unit,
                        color: CGColor(gray: 0, alpha: 0.25 * strength)
                    )
                    context.addPath(path)
                    context.fillPath()
                }
            }
            output = shadow.composited(over: output)
        }
        output = content.composited(over: output)

        // 4. Camera bubble.
        if let camera, edit.camera.isVisible {
            output = drawCamera(camera, layout: edit.camera, over: output, outputSize: outputSize)
        }

        // 5. Caption.
        if edit.captionStyle.isVisible,
           let cue = edit.captions.first(where: { time >= $0.start && time < $0.end }),
           !cue.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let fontSize = edit.captionStyle.fontSize * unit
            let caption = cache.image(for: "caption|\(cue.text)|\(fontSize)|\(outputSize.width)") {
                Self.drawCaption(cue.text, fontSize: fontSize, maxWidth: outputSize.width * 0.78)
            }
            let x = ((outputSize.width - caption.extent.width) / 2).rounded()
            let y = (outputSize.height * 0.06).rounded()
            output = caption.transformed(by: CGAffineTransform(translationX: x, y: y)).composited(over: output)
        }

        return output.cropped(to: canvas)
    }

    // MARK: - Background

    private func backgroundImage(style: BackgroundStyle, size: CGSize, imageURL: URL?) -> CIImage {
        let rect = CGRect(origin: .zero, size: size)
        switch style.kind {
        case .none:
            return CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: rect)
        case .solid:
            let c = style.solidColor
            return CIImage(color: CIColor(red: c.red, green: c.green, blue: c.blue)).cropped(to: rect)
        case .image:
            if let imageURL {
                let image = cache.image(for: "bgimage|\(imageURL.path)|\(size)") {
                    guard let source = CIImage(contentsOf: imageURL),
                          source.extent.width > 0, source.extent.height > 0
                    else { return CIImage(color: CIColor(red: 0.1, green: 0.1, blue: 0.12)).cropped(to: rect) }
                    let scale = max(size.width / source.extent.width, size.height / source.extent.height)
                    let scaled = source.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                    return Self.resident(scaled
                        .transformed(by: CGAffineTransform(
                            translationX: (size.width - scaled.extent.width) / 2 - scaled.extent.minX,
                            y: (size.height - scaled.extent.height) / 2 - scaled.extent.minY
                        ))
                        .cropped(to: rect))
                }
                return image
            }
            fallthrough
        case .wallpaper:
            let preset = WallpaperPreset.preset(id: style.wallpaperID)
            return cache.image(for: "wallpaper|\(preset.id)|\(size)") {
                Self.drawWallpaper(preset, size: size)
            }
        }
    }

    static func drawWallpaper(_ preset: WallpaperPreset, size: CGSize) -> CIImage {
        drawImage(size: size, opaque: true) { context in
            context.setFillColor(preset.base.cgColor)
            context.fill(CGRect(origin: .zero, size: size))
            let space = CGColorSpace(name: CGColorSpace.sRGB)!
            for blob in preset.blobs {
                let center = CGPoint(x: blob.center.x * size.width, y: blob.center.y * size.height)
                let radius = blob.radius * size.width
                var clear = blob.color
                clear.alpha = 0
                guard let gradient = CGGradient(
                    colorsSpace: space,
                    colors: [blob.color.cgColor, clear.cgColor] as CFArray,
                    locations: [0, 1]
                ) else { continue }
                context.drawRadialGradient(
                    gradient,
                    startCenter: center, startRadius: 0,
                    endCenter: center, endRadius: radius,
                    options: []
                )
            }
        }
    }

    // MARK: - Cursor

    private func drawCursor(
        over content: CIImage,
        time: Double,
        path: CursorPath,
        style: CursorStyle,
        frame: CGRect,
        viewport: CGRect
    ) -> CIImage {
        var opacity = 1.0
        if style.hidesWhenIdle {
            let idle = path.idleDuration(at: time)
            if idle > style.idleDelay {
                opacity = max(0, 1 - (idle - style.idleDelay) / 0.35)
            }
        }

        let position = path.position(at: time)
        func map(_ point: NormalizedPoint) -> CGPoint {
            CGPoint(
                x: frame.minX + (point.x - viewport.minX) / viewport.width * frame.width,
                y: frame.minY + (point.y - viewport.minY) / viewport.height * frame.height
            )
        }
        // Output pixels per recorded point at the current zoom.
        let pixelsPerPoint = frame.width / (areaPointSize.width * viewport.width)

        var output = content

        // Click effect, under the pointer.
        if style.clickEffect != .none,
           let recent = path.recentClick(at: time, within: 0.55) {
            let progress = recent.age / 0.55
            let center = map(recent.click.point)
            let baseRadius = 26 * pixelsPerPoint * min(style.size, 2.5) / 1.6
            let ring = cache.image(for: "click|\(style.clickEffect.rawValue)|\(style.clickColor)") {
                Self.drawClickEffect(style.clickEffect, color: style.clickColor)
            }
            let radius = baseRadius * (0.35 + 0.65 * ZoomEvaluator.ease(min(progress * 1.3, 1)))
            let scale = radius * 2 / ring.extent.width
            let alpha = (1 - progress) * (style.clickEffect == .pulse ? 0.55 : 0.9)
            let effect = ring
                .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                .transformed(by: CGAffineTransform(translationX: center.x - radius, y: center.y - radius))
                .applyingFilter("CIColorMatrix", parameters: [
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(alpha))
                ])
            output = effect.composited(over: output)
        }

        guard opacity > 0.01 else { return output }

        // Pointer shape.
        let shape = currentShape(at: time, path: path, appearance: style.appearance)
        // A quick press-down squash makes clicks visible even without an effect.
        var pressScale = 1.0
        if let recent = path.recentClick(at: time, within: 0.25) {
            pressScale = 1 - 0.18 * sin(.pi * recent.age / 0.25)
        }
        let scale = pixelsPerPoint * style.size * pressScale
        let pixelsPerImagePixel = scale * shape.pointHeight / shape.image.extent.height
        let point = map(position)
        let hotX = shape.hotSpot.x * scale
        let hotYFromBottom = (shape.pointHeight - shape.hotSpot.y) * scale
        var cursor = shape.image
            .transformed(by: CGAffineTransform(scaleX: pixelsPerImagePixel, y: pixelsPerImagePixel))
            .transformed(by: CGAffineTransform(
                translationX: point.x - hotX,
                y: point.y - hotYFromBottom
            ))
        if opacity < 0.999 {
            cursor = cursor.applyingFilter("CIColorMatrix", parameters: [
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(opacity))
            ])
        }
        return cursor.composited(over: output)
    }

    private struct ShapeImage {
        var image: CIImage
        /// Size and hot spot in points, hot spot from the top-left.
        var pointHeight: Double
        var hotSpot: CGPoint
    }

    private func currentShape(at time: Double, path: CursorPath, appearance: CursorAppearance) -> ShapeImage {
        if appearance == .system,
           let id = path.shapeID(at: time),
           let shape = path.track.shapes[id] {
            let url = package.appendingPathComponent(shape.file)
            let image = cache.image(for: "shape|\(shape.file)") {
                CIImage(contentsOf: url).map(Self.resident) ?? CIImage.empty()
            }
            if image.extent.height > 0 {
                return ShapeImage(
                    image: image,
                    pointHeight: shape.height,
                    hotSpot: CGPoint(x: shape.hotSpotX, y: shape.hotSpotY)
                )
            }
        }
        let arrow = cache.image(for: "arrow") { Self.drawArrow() }
        return ShapeImage(image: arrow, pointHeight: Self.arrowPointSize.height, hotSpot: Self.arrowHotSpot)
    }

    private static let arrowPointSize = CGSize(width: 18, height: 25)
    private static let arrowHotSpot = CGPoint(x: 3, y: 2.5)

    /// An original arrow drawn as a vector at 8× so it stays crisp when zoomed.
    private static func drawArrow() -> CIImage {
        let scale: CGFloat = 8
        let size = CGSize(width: arrowPointSize.width * scale, height: arrowPointSize.height * scale)
        return drawImage(size: size) { context in
            // Drawn in top-left-origin points.
            context.translateBy(x: 0, y: size.height)
            context.scaleBy(x: scale, y: -scale)
            let origin = arrowHotSpot
            let path = CGMutablePath()
            let points: [CGPoint] = [
                CGPoint(x: 0, y: 0),
                CGPoint(x: 0, y: 16.2),
                CGPoint(x: 3.9, y: 12.5),
                CGPoint(x: 6.5, y: 18.4),
                CGPoint(x: 9.1, y: 17.3),
                CGPoint(x: 6.6, y: 11.6),
                CGPoint(x: 11.8, y: 11.6)
            ].map { CGPoint(x: $0.x + origin.x, y: $0.y + origin.y) }
            path.addLines(between: points)
            path.closeSubpath()

            // Shadow geometry is in device pixels, unaffected by the flipped, scaled CTM.
            context.setShadow(offset: CGSize(width: 0, height: -6), blur: 16,
                              color: CGColor(gray: 0, alpha: 0.38))
            context.setLineJoin(.round)
            context.setLineWidth(1.6)
            context.setStrokeColor(CGColor(gray: 1, alpha: 1))
            context.addPath(path)
            context.strokePath()
            context.setShadow(offset: .zero, blur: 0, color: nil)
            context.setFillColor(CGColor(gray: 0.05, alpha: 1))
            context.addPath(path)
            context.fillPath()
        }
    }

    private static func drawClickEffect(_ effect: ClickEffect, color: RGBAColor) -> CIImage {
        let edge: CGFloat = 256
        return drawImage(size: CGSize(width: edge, height: edge)) { context in
            let rect = CGRect(x: 0, y: 0, width: edge, height: edge)
            switch effect {
            case .ripple:
                context.setStrokeColor(color.cgColor)
                context.setLineWidth(edge * 0.07)
                context.strokeEllipse(in: rect.insetBy(dx: edge * 0.06, dy: edge * 0.06))
                var fill = color
                fill.alpha = 0.18
                context.setFillColor(fill.cgColor)
                context.fillEllipse(in: rect.insetBy(dx: edge * 0.06, dy: edge * 0.06))
            case .pulse:
                let space = CGColorSpace(name: CGColorSpace.sRGB)!
                var clear = color
                clear.alpha = 0
                if let gradient = CGGradient(
                    colorsSpace: space,
                    colors: [color.cgColor, clear.cgColor] as CFArray,
                    locations: [0.2, 1]
                ) {
                    let center = CGPoint(x: edge / 2, y: edge / 2)
                    context.drawRadialGradient(gradient, startCenter: center, startRadius: 0,
                                               endCenter: center, endRadius: edge / 2, options: [])
                }
            case .none:
                break
            }
        }
    }

    // MARK: - Camera

    static func cameraRect(layout: CameraLayout, outputSize: CGSize) -> CGRect {
        let edge = (layout.size * outputSize.height).rounded()
        let margin = (outputSize.height * 0.045).rounded()
        let width = layout.shape == .circle ? edge : (edge * 4 / 3).rounded()
        let x: CGFloat
        let y: CGFloat
        switch layout.corner {
        case .topLeft: x = margin; y = outputSize.height - margin - edge
        case .topRight: x = outputSize.width - margin - width; y = outputSize.height - margin - edge
        case .bottomLeft: x = margin; y = margin
        case .bottomRight: x = outputSize.width - margin - width; y = margin
        }
        return CGRect(x: x, y: y, width: width, height: edge)
    }

    private func drawCamera(_ camera: CIImage, layout: CameraLayout, over output: CIImage, outputSize: CGSize) -> CIImage {
        let rect = Self.cameraRect(layout: layout, outputSize: outputSize)
        let radius = layout.shape == .circle ? rect.height / 2 : rect.height * 0.16
        var image = camera
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return output }
        if layout.isMirrored {
            image = image
                .transformed(by: CGAffineTransform(scaleX: -1, y: 1))
                .transformed(by: CGAffineTransform(translationX: extent.minX * 2 + extent.width, y: 0))
        }
        image = CameraLookFilter.apply(image, beauty: layout.beauty, lighting: layout.lighting)
        let filtered = image.extent
        let scale = max(rect.width / filtered.width, rect.height / filtered.height)
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let positioned = scaled
            .transformed(by: CGAffineTransform(
                translationX: rect.midX - scaled.extent.midX,
                y: rect.midY - scaled.extent.midY
            ))
            .cropped(to: rect)

        let key = "\(rect)|\(radius)|\(layout.hasShadow)|\(layout.hasBorder)"
        let mask = cache.image(for: "cammask|\(key)") {
            Self.drawImage(size: outputSize) { context in
                context.setFillColor(CGColor(gray: 1, alpha: 1))
                context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
                context.fillPath()
            }
        }
        var result = output
        if layout.hasShadow {
            let unit = outputSize.height / 1080
            let shadow = cache.image(for: "camshadow|\(key)") {
                Self.drawImage(size: outputSize) { context in
                    context.setShadow(offset: CGSize(width: 0, height: -10 * unit), blur: 36 * unit,
                                      color: CGColor(gray: 0, alpha: 0.45))
                    context.setFillColor(CGColor(gray: 0, alpha: 1))
                    context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
                    context.fillPath()
                }
            }
            result = shadow.composited(over: result)
        }
        result = positioned.applyingFilter("CIBlendWithAlphaMask", parameters: [
            kCIInputBackgroundImageKey: CIImage.empty(),
            kCIInputMaskImageKey: mask
        ]).composited(over: result)
        if layout.hasBorder {
            let lineWidth = max(3, rect.height * 0.025)
            let border = cache.image(for: "camborder|\(key)") {
                Self.drawImage(size: outputSize) { context in
                    context.setStrokeColor(CGColor(gray: 1, alpha: 1))
                    context.setLineWidth(lineWidth)
                    let inset = rect.insetBy(dx: lineWidth / 2, dy: lineWidth / 2)
                    let r = max(0, radius - lineWidth / 2)
                    context.addPath(CGPath(roundedRect: inset, cornerWidth: r, cornerHeight: r, transform: nil))
                    context.strokePath()
                }
            }
            result = border.composited(over: result)
        }
        return result
    }

    // MARK: - Captions

    private static func drawCaption(_ text: String, fontSize: CGFloat, maxWidth: CGFloat) -> CIImage {
        let font = CTFontCreateUIFontForLanguage(.system, fontSize, nil)
            ?? CTFontCreateWithName("PingFang SC" as CFString, fontSize, nil)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping
        let attributed = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
            .paragraphStyle: paragraph
        ])
        let framesetter = CTFramesetterCreateWithAttributedString(attributed)
        let paddingX = fontSize * 0.7
        let paddingY = fontSize * 0.38
        let textSize = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter,
            CFRange(location: 0, length: attributed.length),
            nil,
            CGSize(width: maxWidth - paddingX * 2, height: .greatestFiniteMagnitude),
            nil
        )
        let size = CGSize(
            width: (textSize.width + paddingX * 2).rounded(.up),
            height: (textSize.height + paddingY * 2).rounded(.up)
        )
        return drawImage(size: size) { context in
            let rect = CGRect(origin: .zero, size: size)
            let radius = min(fontSize * 0.45, size.height / 2)
            context.setFillColor(CGColor(gray: 0, alpha: 0.72))
            context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.fillPath()
            let textRect = CGRect(
                x: paddingX,
                y: paddingY,
                width: size.width - paddingX * 2,
                height: textSize.height.rounded(.up)
            )
            let ctFrame = CTFramesetterCreateFrame(
                framesetter,
                CFRange(location: 0, length: attributed.length),
                CGPath(rect: textRect, transform: nil),
                nil
            )
            CTFrameDraw(ctFrame, context)
        }
    }

    // MARK: - Drawing helper

    /// Draws into an IOSurface-backed buffer, so Core Image samples it on the GPU directly.
    /// A CGImage-backed CIImage is re-uploaded to the GPU on every frame it is rendered in,
    /// which made the full-frame masks, shadows and wallpaper cost most of each export frame.
    static func drawImage(size: CGSize, opaque: Bool = false, _ draw: (CGContext) -> Void) -> CIImage {
        let width = max(1, Int(size.width.rounded(.up)))
        let height = max(1, Int(size.height.rounded(.up)))
        guard let buffer = makeSurfaceBuffer(width: width, height: height),
              let space = CGColorSpace(name: CGColorSpace.sRGB)
        else { return CIImage.empty() }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer),
              let context = CGContext(
                data: base,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                space: space,
                bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | (opaque
                    ? CGImageAlphaInfo.noneSkipFirst.rawValue
                    : CGImageAlphaInfo.premultipliedFirst.rawValue)
              )
        else { return CIImage.empty() }
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.setShouldAntialias(true)
        context.interpolationQuality = .high
        draw(context)
        context.flush()
        return CIImage(cvPixelBuffer: buffer, options: [.colorSpace: space])
    }

    /// Renders `image` once into an IOSurface-backed buffer at its own extent, so later frames
    /// sample GPU memory instead of re-uploading a file-backed bitmap.
    static func resident(_ image: CIImage) -> CIImage {
        let extent = image.extent.integral
        guard extent.width > 0, extent.height > 0, extent.width < 16_384, extent.height < 16_384,
              let buffer = makeSurfaceBuffer(width: Int(extent.width), height: Int(extent.height)),
              let space = CGColorSpace(name: CGColorSpace.sRGB)
        else { return image }
        let moved = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        sharedContext.render(moved, to: buffer, bounds: CGRect(origin: .zero, size: extent.size), colorSpace: space)
        return CIImage(cvPixelBuffer: buffer, options: [.colorSpace: space])
            .transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
    }

    private static func makeSurfaceBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        let attributes: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ]
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
                            attributes as CFDictionary, &buffer)
        return buffer
    }
}

/// Decorations that only depend on settings and sizes, kept between frames.
private final class ImageCache: @unchecked Sendable {
    private let lock = NSLock()
    private var images: [String: CIImage] = [:]
    private var order: [String] = []
    private let limit = 48

    func image(for key: String, make: () -> CIImage) -> CIImage {
        lock.lock()
        if let hit = images[key] {
            lock.unlock()
            return hit
        }
        lock.unlock()
        let made = make()
        lock.lock()
        images[key] = made
        order.append(key)
        if order.count > limit {
            let evicted = order.removeFirst()
            images[evicted] = nil
        }
        lock.unlock()
        return made
    }
}
