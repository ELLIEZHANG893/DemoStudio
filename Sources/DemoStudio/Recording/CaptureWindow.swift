import CoreGraphics
import Foundation

struct CaptureWindow: Equatable, Identifiable {
    var windowID: CGWindowID
    var applicationName: String
    var title: String
    /// AppKit screen coordinates, origin at the bottom-left.
    var frame: CGRect

    var id: Int { Int(windowID) }
    var displayName: String { "\(applicationName) · \(title)" }
}
