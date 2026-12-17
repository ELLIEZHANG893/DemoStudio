import CoreGraphics
import Foundation

struct CaptureWindow: Equatable, Identifiable {
    var windowID: CGWindowID
    var applicationName: String
    var title: String
    /// AppKit screen coordinates, origin at the bottom-left of the primary display.
    var frame: CGRect
    var bundleIdentifier: String?

    var id: Int { Int(windowID) }
    var displayName: String {
        title == applicationName ? applicationName : "\(applicationName) · \(title)"
    }
}
