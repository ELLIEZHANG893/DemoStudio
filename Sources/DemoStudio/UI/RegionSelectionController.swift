import AppKit

/// Presents a full-screen overlay for drawing the recording region, and resolves to the chosen
/// rectangle in AppKit screen coordinates, or nil when the user cancels.
@MainActor
final class RegionSelectionController {
    private var window: RegionSelectionWindow?

    var isSelecting: Bool { window != nil }

    func selectRegion(on screen: NSScreen, initial: CGRect?) async -> CGRect? {
        // A second overlay would fight the first for key status.
        guard window == nil else { return nil }

        return await withCheckedContinuation { continuation in
            let window = RegionSelectionWindow(screen: screen, initial: initial) { [weak self] rect in
                self?.dismiss()
                continuation.resume(returning: rect)
            }
            self.window = window

            // The overlay has to be key to receive the Escape key.
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(window.contentView)
        }
    }

    private func dismiss() {
        window?.orderOut(nil)
        window = nil
    }
}

// MARK: - Window

private final class RegionSelectionWindow: NSWindow {
    private let onFinish: (CGRect?) -> Void

    init(screen: NSScreen, initial: CGRect?, onFinish: @escaping (CGRect?) -> Void) {
        self.onFinish = onFinish

        // Must be NSWindow's designated initializer. The `screen:` convenience variant funnels
        // into it internally, which traps in a subclass that does not implement it, and the
        // screen frame is already in global coordinates so it is redundant anyway.
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )

        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        // Above the camera bubble and any full-screen app, so the whole display is selectable.
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true

        let view = RegionSelectionView(
            // The overlay is placed exactly over the screen, so view coordinates and screen
            // coordinates differ only by the screen's origin.
            initialSelection: initial?.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY),
            onFinish: { [weak self] rect in
                guard let self else { return }
                let inScreen = rect?.offsetBy(dx: self.frame.minX, dy: self.frame.minY)
                self.onFinish(inScreen)
            }
        )
        view.frame = CGRect(origin: .zero, size: screen.frame.size)
        contentView = view
    }

    override var canBecomeKey: Bool { true }
}

// MARK: - View

private final class RegionSelectionView: NSView {
    private let onFinish: (CGRect?) -> Void
    private var anchor: CGPoint?
    private var selection: CGRect?

    /// Ignores an accidental click that produces a sliver instead of a usable region.
    private let minimumEdge: CGFloat = 16

    init(initialSelection: CGRect?, onFinish: @escaping (CGRect?) -> Void) {
        self.onFinish = onFinish
        selection = initialSelection
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { false }
    override var acceptsFirstResponder: Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.45).setFill()
        bounds.fill()

        guard let selection, selection.width > 0, selection.height > 0 else {
            drawHint()
            return
        }

        // Punch the selection out of the dim layer so the content underneath is seen as-is.
        NSColor.clear.setFill()
        selection.fill(using: .copy)

        NSColor.white.setStroke()
        let border = NSBezierPath(rect: selection.insetBy(dx: -0.5, dy: -0.5))
        border.lineWidth = 1.5
        border.stroke()

        drawSizeLabel(for: selection)
    }

    private func drawHint() {
        let text = "拖动选择录制区域 · Esc 取消"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 15, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let size = (text as NSString).size(withAttributes: attributes)
        let origin = CGPoint(
            x: (bounds.width - size.width) / 2,
            y: bounds.height * 0.62
        )
        drawPill(around: CGRect(origin: origin, size: size))
        (text as NSString).draw(at: origin, withAttributes: attributes)
    }

    private func drawSizeLabel(for selection: CGRect) {
        let text = "\(Int(selection.width)) × \(Int(selection.height))"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let size = (text as NSString).size(withAttributes: attributes)

        // Sits above the selection, or inside it when there is no room above.
        let preferredY = selection.maxY + 10
        let y = preferredY + size.height > bounds.maxY ? selection.maxY - size.height - 10 : preferredY
        let origin = CGPoint(x: selection.midX - size.width / 2, y: y)

        drawPill(around: CGRect(origin: origin, size: size))
        (text as NSString).draw(at: origin, withAttributes: attributes)
    }

    private func drawPill(around rect: CGRect) {
        let pill = rect.insetBy(dx: -10, dy: -6)
        NSColor.black.withAlphaComponent(0.65).setFill()
        NSBezierPath(roundedRect: pill, xRadius: 7, yRadius: 7).fill()
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        anchor = convert(event.locationInWindow, from: nil)
        selection = nil
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let anchor else { return }
        let current = convert(event.locationInWindow, from: nil)
        selection = CGRect(
            x: min(anchor.x, current.x),
            y: min(anchor.y, current.y),
            width: abs(current.x - anchor.x),
            height: abs(current.y - anchor.y)
        )
        .intersection(bounds)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        anchor = nil
        guard let selection,
              selection.width >= minimumEdge,
              selection.height >= minimumEdge
        else {
            // A plain click means "I changed my mind", which is friendlier than leaving the
            // overlay up with an unusable one-pixel region.
            onFinish(nil)
            return
        }
        onFinish(selection.integral)
    }

    // MARK: Keyboard

    override func cancelOperation(_ sender: Any?) {
        onFinish(nil)
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: onFinish(nil)                     // Escape
        case 36, 76: confirmCurrentSelection()     // Return, Enter
        default: super.keyDown(with: event)
        }
    }

    private func confirmCurrentSelection() {
        guard let selection,
              selection.width >= minimumEdge,
              selection.height >= minimumEdge
        else { return }
        onFinish(selection.integral)
    }
}
