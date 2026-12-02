import CoreGraphics
import Foundation

/// Turns mouse presses into a moving crop rectangle: a click pushes the camera in on it, and the
/// next click sends it back out to the full frame. Dragging carries the camera along.
///
/// Input arrives on the main thread while frames are composited on the capture queue, so the
/// pending input is the only shared state and it is all the lock protects. Everything else is
/// only ever touched while composing a frame. The motion is integrated from each frame's own
/// presentation time rather than from a wall clock, which keeps it smooth at any frame rate and
/// correct when frames are dropped.
final class ZoomFollower: @unchecked Sendable {
    private let videoSize: CGSize
    /// The recorded area in AppKit screen points, which is the space input arrives in.
    private let areaRect: CGRect
    private let settings: ZoomFollowSettings

    private let lock = NSLock()
    /// Kept apart from `pendingDrag` because a press that lands in the same gap between frames
    /// as a drag must not be swallowed by it: the press is what toggles the zoom.
    private var pendingPress: CGPoint?
    private var pendingDrag: CGPoint?

    /// Where the camera is looking, as a fraction of the recorded area with the origin at the
    /// bottom-left — the same convention as Core Image and as the camera bubble.
    private var focus = CGPoint(x: 0.5, y: 0.5)
    private var targetFocus = CGPoint(x: 0.5, y: 0.5)
    /// Whether the camera is meant to be in, as opposed to where it currently is. Clicks flip it
    /// and the magnification eases after it.
    private var isPushedIn = false
    private var magnification: CGFloat = 1
    private var previousFrameSeconds: TimeInterval?
    /// Frame time the camera gives up and pulls out by itself, when that is switched on.
    private var holdUntil: TimeInterval?

    /// A frame gap this long means the capture stalled rather than time passing smoothly, and
    /// integrating across it would teleport the camera.
    private static let maximumFrameGap: TimeInterval = 0.25
    /// Pulling out eases towards 1 without ever quite arriving, so the camera is called rested
    /// once the crop is within this many pixels of the whole frame. Resampling by that little
    /// only softens the image, and cutting straight to 1:1 from that distance cannot be seen.
    private static let restingSlackInPixels: CGFloat = 2

    /// The magnification at which the crop stops being worth applying, derived from the frame so
    /// the invisible-cut guarantee holds at any output size.
    private let restingMagnification: CGFloat

    init(videoSize: CGSize, areaRect: CGRect, settings: ZoomFollowSettings) {
        self.videoSize = videoSize
        self.areaRect = areaRect
        self.settings = settings
        restingMagnification = videoSize.width
            / max(videoSize.width - Self.restingSlackInPixels, 1)
    }

    /// Toggles the camera in or out. Safe to call from any thread; the press is picked up by the
    /// next composited frame.
    func registerPress(atScreenPoint point: CGPoint) {
        guard let normalized = normalize(point) else { return }
        lock.lock()
        pendingPress = normalized
        lock.unlock()
    }

    /// Carries a pushed-in camera along with a held button. Safe to call from any thread; only
    /// the most recent position between two frames matters.
    func registerDrag(toScreenPoint point: CGPoint) {
        guard let normalized = normalize(point) else { return }
        lock.lock()
        pendingDrag = normalized
        lock.unlock()
    }

    /// Fraction of the recorded area, or nil for a point outside it: that content is not in the
    /// file, so following it would only drag the camera to the nearest edge for no reason.
    private func normalize(_ point: CGPoint) -> CGPoint? {
        guard areaRect.width > 0, areaRect.height > 0, areaRect.contains(point) else { return nil }
        return CGPoint(
            x: (point.x - areaRect.minX) / areaRect.width,
            y: (point.y - areaRect.minY) / areaRect.height
        )
    }

    /// Where to crop the frame presented at `seconds`, in video pixels with the origin at the
    /// bottom-left. Nil once the camera has settled all the way back out, which lets the
    /// compositor skip the transform entirely.
    func cropRect(atFrameSeconds seconds: TimeInterval) -> CGRect? {
        let elapsed = previousFrameSeconds
            .map { min(max(seconds - $0, 0), Self.maximumFrameGap) } ?? 0
        previousFrameSeconds = seconds

        let input = takePendingInput()

        if let press = input.press {
            if isPushedIn {
                // Clicking again is the way back out to the full frame.
                isPushedIn = false
            } else {
                isPushedIn = true
                targetFocus = press
                // From a resting camera the focus is invisible, so moving it there outright buys
                // a straight push-in instead of a diagonal drift towards the click.
                if magnification < restingMagnification {
                    focus = press
                }
                holdUntil = seconds + settings.holdDuration
            }
        }

        // A drag only carries the camera when it is already in. The drag that follows the click
        // which sent it back out must not pull it in again.
        if let drag = input.drag, isPushedIn {
            targetFocus = drag
            holdUntil = seconds + settings.holdDuration
        }

        if settings.returnsAutomatically, seconds >= (holdUntil ?? .infinity) {
            isPushedIn = false
        }

        let target: CGFloat = isPushedIn ? CGFloat(settings.magnification) : 1
        let travel = settings.travelDuration / 3
        magnification = Self.ease(
            magnification,
            towards: target,
            elapsed: elapsed,
            // Pulling back out is a release rather than a move, and reads better slower.
            timeConstant: isPushedIn ? travel : travel * 1.8
        )
        focus = CGPoint(
            x: Self.ease(focus.x, towards: targetFocus.x, elapsed: elapsed, timeConstant: travel),
            y: Self.ease(focus.y, towards: targetFocus.y, elapsed: elapsed, timeConstant: travel)
        )

        guard magnification >= restingMagnification else {
            magnification = 1
            return nil
        }
        return cropRect()
    }

    // MARK: - Geometry

    /// Clamped to the frame so the crop never runs off the edge, which is what stops the camera
    /// short when a click lands in a corner.
    private func cropRect() -> CGRect {
        let size = CGSize(
            width: videoSize.width / magnification,
            height: videoSize.height / magnification
        )
        let center = CGPoint(x: focus.x * videoSize.width, y: focus.y * videoSize.height)
        return CGRect(
            x: min(max(center.x - size.width / 2, 0), videoSize.width - size.width),
            y: min(max(center.y - size.height / 2, 0), videoSize.height - size.height),
            width: size.width,
            height: size.height
        )
    }

    // MARK: - Motion

    /// Exponential approach: quick off the mark, easing into the target, and frame-rate
    /// independent. Retargeting mid-move needs no extra bookkeeping, which is the whole reason
    /// the camera can chase a second click before it has arrived at the first.
    private static func ease(
        _ current: CGFloat,
        towards target: CGFloat,
        elapsed: TimeInterval,
        timeConstant: TimeInterval
    ) -> CGFloat {
        guard elapsed > 0 else { return current }
        guard timeConstant > 0 else { return target }
        let progress = 1 - exp(-elapsed / timeConstant)
        return current + (target - current) * CGFloat(progress)
    }

    private func takePendingInput() -> (press: CGPoint?, drag: CGPoint?) {
        lock.lock()
        defer {
            pendingPress = nil
            pendingDrag = nil
            lock.unlock()
        }
        return (pendingPress, pendingDrag)
    }
}
