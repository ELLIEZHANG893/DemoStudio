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
    /// Whether the camera pulls back out after a period without another click.
    var returnsAutomatically: Bool
    /// How long the camera waits for another click before pulling out by itself. Only used when
    /// `returnsAutomatically` is on.
    var holdDuration: TimeInterval
    /// Roughly how long a push-in or a pan takes. The motion eases exponentially into its
    /// target, so this is the time to cover most of the distance rather than a hard cut-off.
    var travelDuration: TimeInterval

    /// Automatic zoom is on by default. Each click moves the focus to that point and refreshes the
    /// hold timer; the presenter can still turn it off for a particular recording.
    static let `default` = ZoomFollowSettings(
        isEnabled: true,
        magnification: 1.6,
        returnsAutomatically: true,
        holdDuration: 1.8,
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
