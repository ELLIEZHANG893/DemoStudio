import CoreGraphics
import Foundation

/// A hand-picked part of the display to record.
///
/// Stored in AppKit screen coordinates — origin at the bottom-left of the main display, y
/// growing upwards — because the selection overlay and the camera bubble window both live in
/// that space. ScreenCaptureKit wants the opposite convention, which `sourceRect` converts to.
struct CaptureRegion: Equatable {
    /// Points, AppKit screen coordinates.
    var rect: CGRect

    /// Rounds to whole points so the recorded area matches what was drawn on screen.
    init(rect: CGRect) {
        self.rect = rect.integral
    }

    /// The rectangle `SCStreamConfiguration.sourceRect` expects: display-local points with the
    /// origin at the TOP-left and y growing downwards.
    ///
    /// The convention is not documented as such, so it was verified by capturing a band at
    /// `y = 0`, which returns the menu bar rather than the Dock.
    func sourceRect(inDisplayFrame displayFrame: CGRect) -> CGRect {
        CGRect(
            x: rect.minX - displayFrame.minX,
            y: displayFrame.maxY - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }

    /// Keeps the region inside the display, and refuses degenerate selections.
    func clamped(to displayFrame: CGRect) -> CaptureRegion? {
        let intersection = rect.intersection(displayFrame)
        guard intersection.width >= 16, intersection.height >= 16 else { return nil }
        return CaptureRegion(rect: intersection)
    }

    var displayName: String {
        "\(Int(rect.width)) × \(Int(rect.height)) pt"
    }
}
