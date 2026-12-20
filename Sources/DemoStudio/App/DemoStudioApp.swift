import AppKit
import Carbon.HIToolbox
import Combine
import SwiftUI

@main
struct DemoStudioApp: App {
    @NSApplicationDelegateAdaptor(AppController.self) private var controller

    var body: some Scene {
        Settings {
            RecordingSettingsPopover(model: controller.recorder)
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("新录制") { controller.recorder.toggleToolbar() }
                    .keyboardShortcut("2", modifiers: [.command, .shift])
                Button("打开工程…") { controller.openProjectPanel() }
                    .keyboardShortcut("o")
                Button("工程库") { controller.showHome() }
                    .keyboardShortcut("l", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .help) {
                Button("Demo Studio 使用说明") { controller.openHelp() }
            }
        }
    }
}

/// Owns the long-lived pieces: the recorder, the menu bar item, the library window and every
/// open editor.
@MainActor
final class AppController: NSObject, NSApplicationDelegate {
    let recorder = RecorderModel()
    private var statusItem: NSStatusItem?
    private var hotKey: GlobalHotKey?
    private var home: HomeWindowController?
    private var editors: [URL: EditorWindowController] = [:]
    private var cancellables: Set<AnyCancellable> = []
    private var pendingOpenURLs: [URL] = []
    private var didFinishLaunching = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        // Every surface is designed dark; popovers, menus and alerts must match or their
        // light chrome makes the dark-styled content unreadable.
        NSApp.appearance = NSAppearance(named: .darkAqua)
        didFinishLaunching = true

        recorder.onProjectReady = { [weak self] url, transcribe in
            self?.openEditor(url, transcribe: transcribe)
            self?.home?.reload()
        }
        installStatusItem()
        hotKey = GlobalHotKey(keyCode: kVK_ANSI_2, modifiers: cmdKey | shiftKey) { [weak self] in
            self?.recorder.toggleToolbar()
        }

        if pendingOpenURLs.isEmpty {
            showHome()
        } else {
            pendingOpenURLs.forEach { openEditor($0, transcribe: false) }
            pendingOpenURLs.removeAll()
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showHome() }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let projects = urls.filter { $0.pathExtension == ProjectStore.fileExtension }
        guard didFinishLaunching else {
            pendingOpenURLs.append(contentsOf: projects)
            return
        }
        projects.forEach { openEditor($0, transcribe: false) }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if recorder.phase == .recording {
            let alert = NSAlert()
            alert.messageText = "正在录制"
            alert.informativeText = "退出会丢失当前录制。要先停止并保存吗？"
            alert.addButton(withTitle: "停止并保存")
            alert.addButton(withTitle: "继续录制")
            if alert.runModal() == .alertFirstButtonReturn {
                recorder.stopRecording()
            }
            return .terminateCancel
        }
        editors.values.forEach { $0.flushSave() }
        return .terminateNow
    }

    // MARK: - Windows

    func showHome() {
        if home == nil {
            home = HomeWindowController(
                recorder: recorder,
                onOpen: { [weak self] url in self?.openEditor(url, transcribe: false) },
                onOpenPanel: { [weak self] in self?.openProjectPanel() }
            )
        }
        home?.reload()
        home?.showWindow(nil)
        home?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func openEditor(_ url: URL, transcribe: Bool) {
        let key = url.standardizedFileURL
        if let existing = editors[key] {
            existing.showWindow(nil)
            existing.window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        do {
            let controller = try EditorWindowController(package: key, autoTranscribe: transcribe)
            controller.onClose = { [weak self] in
                self?.editors[key] = nil
                self?.home?.reload()
            }
            editors[key] = controller
            controller.showWindow(nil)
            controller.window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            home?.window?.orderOut(nil)
        } catch {
            let alert = NSAlert()
            alert.messageText = "无法打开工程"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    func openProjectPanel() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.treatsFilePackagesAsDirectories = false
        panel.allowedContentTypes = [.demoStudioProject]
        panel.directoryURL = ProjectStore.libraryURL
        panel.message = "选择一个 Demo Studio 工程"
        if panel.runModal() == .OK, let url = panel.url {
            openEditor(url, transcribe: false)
        }
    }

    func openHelp() {
        if let url = URL(string: "https://github.com/ELLIEZHANG893/DemoStudio#readme") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Menu bar

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "record.circle", accessibilityDescription: "Demo Studio")
        item.button?.imagePosition = .imageLeading
        item.button?.target = self
        item.button?.action = #selector(statusItemClicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        statusItem = item

        recorder.$phase
            .combineLatest(recorder.$elapsed)
            .receive(on: RunLoop.main)
            .sink { [weak self] phase, _ in self?.updateStatusItem(phase: phase) }
            .store(in: &cancellables)
        // Get the library out of the way while choosing what to record, like a camera app
        // clearing the viewfinder; bring it back if the toolbar is closed without a take.
        recorder.$isToolbarVisible
            .removeDuplicates()
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] visible in self?.toolbarVisibilityChanged(visible) }
            .store(in: &cancellables)
    }

    private var homeHiddenForRecording = false

    private func toolbarVisibilityChanged(_ visible: Bool) {
        if visible {
            guard let window = home?.window, window.isVisible else { return }
            homeHiddenForRecording = true
            window.orderOut(nil)
        } else if homeHiddenForRecording {
            homeHiddenForRecording = false
            // A finished take opens its editor right after the toolbar goes away.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                guard let self, self.editors.isEmpty, self.recorder.phase == .idle,
                      !self.recorder.isToolbarVisible else { return }
                self.showHome()
            }
        }
    }

    private func updateStatusItem(phase: RecorderModel.Phase) {
        guard let button = statusItem?.button else { return }
        switch phase {
        case .recording:
            button.image = NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: "停止录制")
            button.contentTintColor = .systemRed
            button.title = " " + recorder.elapsedText
        case .countdown(let value):
            button.image = NSImage(systemSymbolName: "timer", accessibilityDescription: nil)
            button.contentTintColor = nil
            button.title = " \(value)"
        default:
            button.image = NSImage(systemSymbolName: "record.circle", accessibilityDescription: "Demo Studio")
            button.contentTintColor = nil
            button.title = ""
        }
    }

    @objc private func statusItemClicked() {
        if recorder.phase == .recording {
            recorder.stopRecording()
            return
        }
        let menu = NSMenu()
        menu.addItem(withTitle: "新录制", action: #selector(menuNewRecording), keyEquivalent: "2")
            .keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(withTitle: "工程库…", action: #selector(menuShowHome), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出 Demo Studio", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.items.forEach { if $0.action != #selector(NSApplication.terminate(_:)) { $0.target = self } }
        statusItem?.menu = menu
        statusItem?.button?.performClick(nil)
        statusItem?.menu = nil
    }

    @objc private func menuNewRecording() { recorder.showToolbar() }
    @objc private func menuShowHome() { showHome() }
}
