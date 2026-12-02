import AppKit
import Foundation

/// Reports mouse presses and drags, in AppKit screen coordinates.
///
/// It polls the button state rather than installing an `NSEvent` global monitor, because global
/// monitors are gated on the Accessibility privilege, which the App Sandbox denies. Button state
/// and cursor position are plain device state and need no TCC grant at all, so the zoom works on
/// a sandboxed, App Store build without asking the user for anything.
///
/// A press and a drag have to be told apart because a press toggles the zoom: reporting every
/// poll as a press would flip it a dozen times per click.
@MainActor
final class ClickMonitor {
    /// Polling faster than the shortest realistic click, and well under one frame at 60 fps, so
    /// no click is missed. The handler is trivial, so the cost of the extra ticks is noise.
    private static let interval: TimeInterval = 1.0 / 120

    private var timer: Timer?
    private var onPress: ((CGPoint) -> Void)?
    private var onDrag: ((CGPoint) -> Void)?
    private var isPressed = false
    private var previousPressTime: TimeInterval?

    /// - Parameters:
    ///   - onPress: a button went down.
    ///   - onDrag: a button is still down, at this position.
    func start(
        onPress: @escaping (CGPoint) -> Void,
        onDrag: @escaping (CGPoint) -> Void
    ) {
        stop()
        self.onPress = onPress
        self.onDrag = onDrag

        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] tick in
            // The run loop owns the timer, so a monitor that goes away without being stopped
            // would otherwise leave it ticking forever.
            guard let self else {
                tick.invalidate()
                return
            }
            // The main run loop fires this, so main-actor isolation already holds.
            MainActor.assumeIsolated { self.poll() }
        }
        // Common modes keep the polling alive during menu tracking and window drags, which is
        // exactly when a presenter is clicking around.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        onPress = nil
        onDrag = nil
        isPressed = false
        previousPressTime = nil
    }

    private func poll() {
        let isDown = NSEvent.pressedMouseButtons != 0
        let wasDown = isPressed
        isPressed = isDown

        guard isDown else { return }

        let location = NSEvent.mouseLocation
        guard !isOwnWindow(at: location) else { return }

        guard !wasDown, !isDoubleClick() else {
            onDrag?(location)
            return
        }
        onPress?(location)
    }

    /// Opening a file or selecting a word is one intent, not two, so the tail of a multi-click is
    /// reported as a drag: it still carries the camera along, but it does not toggle the zoom
    /// straight back off again.
    private func isDoubleClick() -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        defer { previousPressTime = now }
        guard let previousPressTime else { return false }
        return now - previousPressTime < NSEvent.doubleClickInterval
    }

    /// Reaching for Demo Studio's own window — the stop button, most obviously — should not drag
    /// the camera over there at the very end of a take. The floating camera bubble is
    /// click-through while recording, so clicks over it belong to whatever is underneath and do
    /// count.
    private func isOwnWindow(at point: CGPoint) -> Bool {
        NSApp.windows.contains { window in
            window.isVisible && !window.ignoresMouseEvents && window.frame.contains(point)
        }
    }
}
