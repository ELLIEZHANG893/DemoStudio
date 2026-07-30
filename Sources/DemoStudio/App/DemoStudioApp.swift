import AppKit
import SwiftUI

/// Guarantees the app comes to the front with a regular activation policy when launched
/// from Finder or from the command line.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct DemoStudioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var viewModel = RecorderViewModel()

    var body: some Scene {
        // The window has to follow its content, because the camera section and the permission
        // card both appear and disappear. Content sizing only works while the layout has an
        // unambiguous ideal height, so `RecorderView` must not contain a flexible spacer.
        Window("Demo Studio", id: "recorder") {
            RecorderView(viewModel: viewModel)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)
    }
}
