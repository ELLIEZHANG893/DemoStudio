import CoreGraphics
import Foundation

/// How the recording pushes in on whatever the presenter clicks.
///
/// The move is baked into the file while recording: each frame is cropped around the click and
/// scaled back up to the full output size, so nothing outside the crop survives into the MP4.
struct ZoomFollowSettings: Equatable {
    /// 1 would be no zoom at all, and past 4 a demo becomes hard to follow.
    static let magnificationRange: ClosedRange<Double> = 1.2...4
    static let holdRange: ClosedRange<Double> = 1...15
    static let travelRange: ClosedRange<Double> = 0.15...1.5

    var isEnabled: Bool
    /// How much closer the camera gets. 2 crops to half the frame's width and height.
    var magnification: Double
    /// Whether the camera also pulls back out on its own. Clicking again always does it; this is
    /// the safety net for forgetting to.
    var returnsAutomatically: Bool
    /// How long the camera waits for another click before pulling out by itself. Only used when
    /// `returnsAutomatically` is on.
    var holdDuration: TimeInterval
    /// Roughly how long a push-in or a pan takes. The motion eases exponentially into its
    /// target, so this is the time to cover most of the distance rather than a hard cut-off.
    var travelDuration: TimeInterval

    /// Off by default: it rewrites what the recording looks like, which should be a decision
    /// rather than a surprise. The camera also stays where it was put until it is clicked out
    /// again, because a timer firing mid-sentence is worse than one extra click.
    static let `default` = ZoomFollowSettings(
        isEnabled: false,
        magnification: 2,
        returnsAutomatically: false,
        holdDuration: 6,
        travelDuration: 0.55
    )

    var magnificationText: String {
        String(format: "%.1f×", magnification)
    }

    var holdDurationText: String {
        String(format: "%.0f s", holdDuration)
    }

    var travelDurationText: String {
        String(format: "%.2f s", travelDuration)
    }
}
