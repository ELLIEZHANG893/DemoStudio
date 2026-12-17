import AppKit

/// A borderless, click-through window that is invisible to screen capture.
class OverlayWindow: NSWindow {
    init(frame: CGRect, level: NSWindow.Level) {
        super.init(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        self.level = level
        ignoresMouseEvents = true
        sharingType = .none
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
    }
}

// MARK: - Target highlight

/// Marks the area that will be recorded while the toolbar is up: everything else dims slightly
/// and the area gets an outline, so there is never any doubt about what ends up in the video.
@MainActor
final class TargetHighlightWindow {
    private var windows: [OverlayWindow] = []

    func show(around area: CGRect, label: String) {
        orderOut(nil)
        for screen in NSScreen.screens where screen.frame.intersects(area) || area.isEmpty {
            let window = OverlayWindow(frame: screen.frame, level: .floating)
            let view = HighlightView(frame: CGRect(origin: .zero, size: screen.frame.size))
            view.area = area.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
            view.coversWholeScreen = area.insetBy(dx: -2, dy: -2).contains(screen.frame)
            window.contentView = view
            window.orderFrontRegardless()
            windows.append(window)
        }
    }

    func orderOut(_ sender: Any?) {
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
    }

    private final class HighlightView: NSView {
        var area: CGRect = .zero
        var coversWholeScreen = false

        override func draw(_ dirtyRect: NSRect) {
            if coversWholeScreen {
                // Whole display: a thin inner frame is enough.
                NSColor.systemPurple.withAlphaComponent(0.9).setStroke()
                let path = NSBezierPath(rect: bounds.insetBy(dx: 2, dy: 2))
                path.lineWidth = 4
                path.stroke()
                return
            }
            NSColor.black.withAlphaComponent(0.28).setFill()
            let dim = NSBezierPath(rect: bounds)
            dim.append(NSBezierPath(rect: area).reversed)
            dim.fill()
            NSColor.white.withAlphaComponent(0.95).setStroke()
            let outline = NSBezierPath(rect: area.insetBy(dx: -1.5, dy: -1.5))
            outline.lineWidth = 3
            outline.stroke()
        }
    }
}

// MARK: - Countdown

@MainActor
final class CountdownWindow {
    private var window: OverlayWindow?
    private var monitor: Any?
    private var onCancel: (() -> Void)?

    func show(number: Int, over area: CGRect, onCancel: @escaping () -> Void) {
        self.onCancel = onCancel
        let size = CGSize(width: 220, height: 260)
        let frame = CGRect(
            x: area.midX - size.width / 2,
            y: area.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
        let window = self.window ?? OverlayWindow(frame: frame, level: .screenSaver)
        window.setFrame(frame, display: false)
        let view = CountdownView(frame: CGRect(origin: .zero, size: size))
        view.number = number
        window.contentView = view
        window.orderFrontRegardless()
        self.window = window

        if monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                if event.keyCode == 53 {
                    self?.onCancel?()
                    return nil
                }
                return event
            }
        }
    }

    func orderOut(_ sender: Any?) {
        window?.orderOut(nil)
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        onCancel = nil
    }

    private final class CountdownView: NSView {
        var number = 3

        override func draw(_ dirtyRect: NSRect) {
            let circle = CGRect(x: 10, y: 50, width: 200, height: 200)
            NSColor.black.withAlphaComponent(0.62).setFill()
            NSBezierPath(ovalIn: circle).fill()

            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            let numberText = NSAttributedString(string: "\(number)", attributes: [
                .font: NSFont.systemFont(ofSize: 110, weight: .semibold),
                .foregroundColor: NSColor.white,
                .paragraphStyle: paragraph
            ])
            numberText.draw(in: CGRect(x: 10, y: 72, width: 200, height: 140))

            let hint = NSAttributedString(string: "按 Esc 取消", attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .medium),
                .foregroundColor: NSColor.white,
                .paragraphStyle: paragraph
            ])
            let pill = CGRect(x: 55, y: 6, width: 110, height: 28)
            NSColor.black.withAlphaComponent(0.62).setFill()
            NSBezierPath(roundedRect: pill, xRadius: 14, yRadius: 14).fill()
            hint.draw(in: pill.offsetBy(dx: 0, dy: -6))
        }
    }
}

// MARK: - Window picker

/// Lets the user point at a window: everything dims, the window under the pointer lights up with
/// its app name, a click picks it and Escape backs out.
@MainActor
final class WindowPickerController {
    private var overlays: [PickerWindow] = []
    private var continuation: CheckedContinuation<CaptureWindow?, Never>?
    private var windows: [CaptureWindow] = []

    func pick(from windows: [CaptureWindow]) async -> CaptureWindow? {
        finish(with: nil)
        self.windows = windows
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            NSApp.activate(ignoringOtherApps: true)
            for screen in NSScreen.screens {
                let window = PickerWindow(screen: screen)
                window.pickerView.onMove = { [weak self] point in self?.update(at: point) }
                window.pickerView.onClick = { [weak self] point in
                    guard let self else { return }
                    self.finish(with: self.window(at: point))
                }
                window.pickerView.onCancel = { [weak self] in self?.finish(with: nil) }
                window.makeKeyAndOrderFront(nil)
                overlays.append(window)
            }
            update(at: NSEvent.mouseLocation)
        }
    }

    private func window(at point: CGPoint) -> CaptureWindow? {
        windows.first { $0.frame.contains(point) }
    }

    private func update(at point: CGPoint) {
        let hovered = window(at: point)
        for overlay in overlays {
            overlay.pickerView.highlight = hovered.map {
                ($0.frame.offsetBy(dx: -overlay.frame.minX, dy: -overlay.frame.minY), $0.applicationName)
            }
            overlay.pickerView.needsDisplay = true
        }
    }

    private func finish(with window: CaptureWindow?) {
        overlays.forEach { $0.orderOut(nil) }
        overlays.removeAll()
        continuation?.resume(returning: window)
        continuation = nil
    }

    private final class PickerWindow: NSWindow {
        let pickerView: PickerView

        init(screen: NSScreen) {
            pickerView = PickerView(frame: CGRect(origin: .zero, size: screen.frame.size))
            super.init(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            isOpaque = false
            backgroundColor = .clear
            hasShadow = false
            level = .screenSaver
            acceptsMouseMovedEvents = true
            collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
            contentView = pickerView
        }

        override var canBecomeKey: Bool { true }
    }

    private final class PickerView: NSView {
        var highlight: (CGRect, String)?
        var onMove: ((CGPoint) -> Void)?
        var onClick: ((CGPoint) -> Void)?
        var onCancel: (() -> Void)?

        override var acceptsFirstResponder: Bool { true }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(
                rect: bounds,
                options: [.mouseMoved, .activeAlways, .inVisibleRect],
                owner: self
            ))
        }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .pointingHand)
        }

        override func mouseMoved(with event: NSEvent) {
            onMove?(NSEvent.mouseLocation)
        }

        override func mouseDown(with event: NSEvent) {
            onClick?(NSEvent.mouseLocation)
        }

        override func keyDown(with event: NSEvent) {
            if event.keyCode == 53 { onCancel?() }
        }

        override func draw(_ dirtyRect: NSRect) {
            NSColor.black.withAlphaComponent(0.35).setFill()
            let dim = NSBezierPath(rect: bounds)
            if let (rect, _) = highlight {
                dim.append(NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10).reversed)
            }
            dim.fill()

            if let (rect, name) = highlight {
                NSColor.controlAccentColor.withAlphaComponent(0.18).setFill()
                NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10).fill()
                NSColor.controlAccentColor.setStroke()
                let outline = NSBezierPath(roundedRect: rect.insetBy(dx: -2, dy: -2), xRadius: 11, yRadius: 11)
                outline.lineWidth = 4
                outline.stroke()
                drawLabel("录制「\(name)」", centeredIn: rect)
            } else {
                drawLabel("将鼠标移到要录制的窗口上，点击选择 · Esc 取消", centeredIn: bounds)
            }
        }

        private func drawLabel(_ text: String, centeredIn rect: CGRect) {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 15, weight: .semibold),
                .foregroundColor: NSColor.white
            ]
            let string = NSAttributedString(string: text, attributes: attributes)
            let size = string.size()
            let pill = CGRect(
                x: rect.midX - size.width / 2 - 16,
                y: rect.midY - size.height / 2 - 9,
                width: size.width + 32,
                height: size.height + 18
            )
            NSColor.black.withAlphaComponent(0.72).setFill()
            NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
            string.draw(at: CGPoint(x: pill.minX + 16, y: pill.minY + 9))
        }
    }
}
