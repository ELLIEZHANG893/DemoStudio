import AppKit
import CoreImage
import CoreVideo
import Foundation
import QuartzCore

/// Borderless always-on-top window that shows the camera the way the recording will contain it,
/// and lets the user drag it anywhere inside the recorded area.
///
/// The window must never end up inside the capture itself, or the bubble would appear twice:
/// once from the screen and once from compositing. Two independent guards prevent that —
/// `sharingType = .none` keeps it out of every capture API, and the recorder additionally
/// excludes `captureWindowID` through `SCContentFilter`.
final class CameraBubbleWindow: NSPanel {
    /// Reports a finished drag as a bubble frame in points relative to the recorded area,
    /// origin bottom-left, which is the space `CameraOverlaySettings` stores.
    var onDragFinished: ((CGRect) -> Void)?

    /// Dragging is only offered while idle. During recording the bubble has to be
    /// click-through, or it would swallow clicks meant for whatever is being demonstrated.
    var isDraggable = true {
        didSet {
            ignoresMouseEvents = !isDraggable
            bubbleView.isDraggable = isDraggable
        }
    }

    private let bubbleView = BubbleView()
    private var settings = CameraOverlaySettings.default
    /// The recorded area in AppKit screen coordinates.
    private var area: CGRect = .zero
    private var shadowPadding: CGFloat = 0

    init() {
        super.init(
            contentRect: CGRect(x: 0, y: 0, width: 100, height: 100),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isOpaque = false
        backgroundColor = .clear
        // The shadow is drawn in-layer so it can match the one baked into the video.
        hasShadow = false
        level = .floating
        isMovableByWindowBackground = false
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        sharingType = .none
        contentView = bubbleView

        bubbleView.onDragChanged = { [weak self] translation in
            self?.moveBubble(by: translation)
        }
        bubbleView.onDragFinished = { [weak self] in
            self?.reportPosition()
        }
    }

    /// The `CGWindowID` the recorder needs in order to exclude this window from the capture.
    var captureWindowID: CGWindowID {
        CGWindowID(windowNumber)
    }

    /// Feeds the same pixel buffers the recorder composites, so beauty / lighting in the
    /// preview cannot drift from what ends up in the file.
    func setFrameProvider(_ provider: @escaping () -> CVPixelBuffer?) {
        bubbleView.frameProvider = provider
    }

    /// Positions and restyles the bubble inside `area`, given in AppKit screen coordinates.
    func apply(settings: CameraOverlaySettings, area: CGRect) {
        self.settings = settings
        self.area = area

        let bubble = settings.bubbleRect(inAreaSize: area.size)
        // A layer shadow would be clipped at the window edge, so the window is grown to leave
        // it room and the bubble is inset back inside.
        shadowPadding = settings.hasShadow ? (settings.shadowBlurInPoints * 2.5).rounded() : 0

        setFrame(windowFrame(forBubbleInArea: bubble), display: true)
        bubbleView.apply(
            settings: settings,
            edge: bubble.width,
            padding: shadowPadding
        )
    }

    // MARK: - Dragging

    /// `translation` is the cumulative offset from where the drag started, in screen points.
    private func moveBubble(by translation: CGSize) {
        guard area.width > 0, let startBubble = bubbleView.dragStartBubbleInArea else { return }

        let moved = startBubble.offsetBy(dx: translation.width, dy: translation.height)
        let snapped = settings.snap(rect: moved, inAreaSize: area.size)
        setFrame(windowFrame(forBubbleInArea: snapped), display: true)
    }

    private func reportPosition() {
        guard area.width > 0 else { return }
        let bubble = bubbleInArea(forWindowFrame: frame)
        onDragFinished?(bubble)
    }

    private func windowFrame(forBubbleInArea bubble: CGRect) -> CGRect {
        bubble
            .offsetBy(dx: area.minX, dy: area.minY)
            .insetBy(dx: -shadowPadding, dy: -shadowPadding)
    }

    private func bubbleInArea(forWindowFrame windowFrame: CGRect) -> CGRect {
        windowFrame
            .insetBy(dx: shadowPadding, dy: shadowPadding)
            .offsetBy(dx: -area.minX, dy: -area.minY)
    }

    /// Called by the view when a drag begins, so the move maths starts from a stable frame.
    fileprivate func currentBubbleInArea() -> CGRect {
        bubbleInArea(forWindowFrame: frame)
    }

    override func orderOut(_ sender: Any?) {
        bubbleView.stopDisplayLink()
        super.orderOut(sender)
    }

    override func orderFrontRegardless() {
        super.orderFrontRegardless()
        bubbleView.startDisplayLink()
    }
}

// MARK: - Bubble view

private final class BubbleView: NSView {
    var onDragChanged: ((CGSize) -> Void)?
    var onDragFinished: (() -> Void)?
    var isDraggable = true {
        didSet { window?.invalidateCursorRects(for: self) }
    }

    /// Where the bubble was when the current drag started, in area coordinates.
    private(set) var dragStartBubbleInArea: CGRect?

    var frameProvider: (() -> CVPixelBuffer?)? {
        didSet { startDisplayLink() }
    }

    /// Hosts the filtered preview so the shape mask never fights a capture-session layer.
    private let bubbleLayer = CALayer()
    private let previewLayer = CALayer()
    private let ciContext = CIContext(options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB) as Any,
        .cacheIntermediates: false
    ])

    private var settings = CameraOverlaySettings.default
    private var padding: CGFloat = 0
    private var dragStartMouse: CGPoint?
    private var displayLink: CVDisplayLink?
    private let renderLock = NSLock()
    private var lastRenderTime: CFTimeInterval = 0
    private let minimumRenderInterval: CFTimeInterval = 1.0 / 30.0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.addSublayer(bubbleLayer)
        bubbleLayer.addSublayer(previewLayer)
        bubbleLayer.masksToBounds = false
        previewLayer.contentsGravity = .resizeAspectFill
        previewLayer.masksToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    deinit {
        stopDisplayLink()
    }

    override var isFlipped: Bool { false }

    func apply(settings: CameraOverlaySettings, edge: CGFloat, padding: CGFloat) {
        self.settings = settings
        self.padding = padding

        let radius = settings.shape.cornerRadius(forEdge: edge)
        bubbleLayer.cornerRadius = radius
        bubbleLayer.borderWidth = settings.hasBorder ? settings.borderWidthInPoints : 0
        bubbleLayer.borderColor = CGColor(gray: 1, alpha: 1)
        previewLayer.cornerRadius = radius

        if settings.hasShadow {
            bubbleLayer.shadowColor = CGColor(gray: 0, alpha: 1)
            bubbleLayer.shadowOpacity = 0.45
            bubbleLayer.shadowRadius = settings.shadowBlurInPoints
            bubbleLayer.shadowOffset = CGSize(
                width: 0,
                height: -settings.shadowBlurInPoints * 0.35
            )
        } else {
            bubbleLayer.shadowOpacity = 0
        }

        layoutBubble()
        renderLatestFrame()
    }

    override func layout() {
        super.layout()
        layoutBubble()
    }

    private func layoutBubble() {
        let inner = bounds.insetBy(dx: padding, dy: padding)
        bubbleLayer.frame = inner
        previewLayer.frame = CGRect(origin: .zero, size: inner.size)
    }

    // MARK: - Filtered preview

    func startDisplayLink() {
        guard displayLink == nil, frameProvider != nil, window?.isVisible == true else {
            return
        }

        var link: CVDisplayLink?
        CVDisplayLinkCreateWithActiveCGDisplays(&link)
        guard let link else { return }

        CVDisplayLinkSetOutputCallback(link, { _, _, _, _, _, context in
            guard let context else { return kCVReturnSuccess }
            let view = Unmanaged<BubbleView>.fromOpaque(context).takeUnretainedValue()
            view.renderLatestFrame()
            return kCVReturnSuccess
        }, Unmanaged.passUnretained(self).toOpaque())

        CVDisplayLinkStart(link)
        displayLink = link
    }

    func stopDisplayLink() {
        if let displayLink {
            CVDisplayLinkStop(displayLink)
            self.displayLink = nil
        }
    }

    private func renderLatestFrame() {
        let now = CACurrentMediaTime()
        guard now - lastRenderTime >= minimumRenderInterval else { return }
        lastRenderTime = now

        guard let buffer = frameProvider?() else { return }
        // Skip overlapping renders; a dropped preview frame is fine.
        guard renderLock.try() else { return }
        defer { renderLock.unlock() }

        var image = CIImage(cvPixelBuffer: buffer)
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return }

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

        guard let cgImage = ciContext.createCGImage(image, from: image.extent) else { return }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.previewLayer.contents = cgImage
            CATransaction.commit()
        }
    }

    // MARK: - Mouse

    override func resetCursorRects() {
        guard isDraggable else { return }
        addCursorRect(bounds.insetBy(dx: padding, dy: padding), cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        guard isDraggable, let window = window as? CameraBubbleWindow else { return }
        dragStartMouse = NSEvent.mouseLocation
        dragStartBubbleInArea = window.currentBubbleInArea()
        NSCursor.closedHand.push()
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDraggable, let dragStartMouse else { return }
        let now = NSEvent.mouseLocation
        onDragChanged?(CGSize(
            width: now.x - dragStartMouse.x,
            height: now.y - dragStartMouse.y
        ))
    }

    override func mouseUp(with event: NSEvent) {
        guard isDraggable, dragStartMouse != nil else { return }
        NSCursor.pop()
        dragStartMouse = nil
        dragStartBubbleInArea = nil
        onDragFinished?()
    }
}
