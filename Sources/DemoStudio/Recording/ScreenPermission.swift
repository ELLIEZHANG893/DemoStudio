import AppKit
import CoreGraphics

/// Screen Recording is a TCC-gated capability: it has no Info.plist usage-description key,
/// and a newly granted permission only takes effect after the app restarts.
enum ScreenPermission {
    private static let settingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
    )

    /// Checks the current state without ever showing a system prompt.
    static var isGranted: Bool {
        CGPreflightScreenCaptureAccess()
    }

    /// Shows the system prompt on first call. Later calls return the cached decision,
    /// which is why the UI also needs to offer a way into System Settings.
    @discardableResult
    static func request() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    static func openSystemSettings() {
        guard let settingsURL else { return }
        NSWorkspace.shared.open(settingsURL)
    }
}
