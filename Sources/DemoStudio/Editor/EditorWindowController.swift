import AppKit
import SwiftUI

/// One editor window per project. Dark like a video tool, with the title bar folded into the
/// content and keyboard shortcuts handled at the window so they work wherever focus is —
/// except while typing into a text field.
@MainActor
final class EditorWindowController: NSWindowController, NSWindowDelegate {
    let model: EditorModel
    var onClose: (() -> Void)?
    private var keyMonitor: Any?

    init(package: URL, autoTranscribe: Bool) throws {
        model = try EditorModel(package: package)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 1360, height: 860),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.title = model.projectName
        window.appearance = NSAppearance(named: .darkAqua)
        window.minSize = CGSize(width: 1040, height: 680)
        window.backgroundColor = NSColor(red: 0.075, green: 0.078, blue: 0.09, alpha: 1)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.contentView = NSHostingView(rootView: EditorView(model: model))
        window.center()
        window.setFrameAutosaveName("DemoStudioEditor")
        super.init(window: window)
        window.delegate = self
        installKeyMonitor()
        if autoTranscribe {
            Task { @MainActor [model] in
                try? await Task.sleep(for: .milliseconds(600))
                model.transcribe()
            }
        }
    }

    required init?(coder: NSCoder) { nil }

    func flushSave() { model.flushSave() }

    func windowWillClose(_ notification: Notification) {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        model.tearDown()
        onClose?()
    }

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window = self.window, event.window === window else { return event }
            return self.handle(event, in: window) ? nil : event
        }
    }

    private func handle(_ event: NSEvent, in window: NSWindow) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let isTyping = window.firstResponder is NSTextView
        if window.attachedSheet != nil { return false }

        if flags == .command, event.charactersIgnoringModifiers == "z" {
            if isTyping { return false }
            model.undo()
            return true
        }
        if flags == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "z" {
            if isTyping { return false }
            model.redo()
            return true
        }
        if flags == .command, event.charactersIgnoringModifiers == "e" {
            model.isExportSheetPresented = true
            return true
        }
        if flags == .command, event.charactersIgnoringModifiers == "s" {
            model.flushSave()
            model.showToast("已保存")
            return true
        }
        guard !isTyping, flags.subtracting([.shift, .function, .numericPad]).isEmpty else { return false }

        switch event.keyCode {
        case 49: // space
            model.togglePlay()
        case 123: // left
            model.step(frames: flags.contains(.shift) ? -model.manifest.screen.frameRate : -1)
        case 124: // right
            model.step(frames: flags.contains(.shift) ? model.manifest.screen.frameRate : 1)
        case 51, 117: // delete, forward delete
            model.deleteSelection()
        case 53: // escape
            model.isPickingFocus = false
            model.selectedZoomID = nil
            model.selectedCaptionID = nil
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "z": model.addZoom()
            case "c": model.addCaption()
            case "i": model.setTrim(start: model.currentTime)
            case "o": model.setTrim(end: model.currentTime)
            default: return false
            }
        }
        return true
    }
}
