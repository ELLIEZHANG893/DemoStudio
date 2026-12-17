@preconcurrency import AVFoundation
import AppKit
import Combine
import Foundation
import OSLog

private let recLog = Logger(subsystem: "com.demostudio.recorder", category: "RecorderModel")

enum CaptureMode: String, CaseIterable, Identifiable {
    case display
    case window
    case region

    var id: String { rawValue }

    var title: String {
        switch self {
        case .display: return "屏幕"
        case .window: return "窗口"
        case .region: return "区域"
        }
    }

    var icon: String {
        switch self {
        case .display: return "display"
        case .window: return "macwindow"
        case .region: return "rectangle.dashed"
        }
    }
}

enum CursorCaptureMode: String, CaseIterable, Identifiable {
    /// The system pointer is hidden and redrawn by the editor (resizable, smoothed).
    case enhanced
    /// The system pointer is recorded into the pixels as-is.
    case system

    var id: String { rawValue }

    var title: String {
        switch self {
        case .enhanced: return "高清光标（录后可调）"
        case .system: return "系统原始光标"
        }
    }
}

struct DeviceOption: Identifiable, Equatable {
    var id: String
    var name: String
}

/// Drives a take from picking what to record to handing the finished project to the editor.
@MainActor
final class RecorderModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case countdown(Int)
        case recording
        case stopping

        var isActive: Bool { self != .idle }
    }

    // MARK: Published state

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var target: CaptureTarget
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var isToolbarVisible = false
    @Published private(set) var cameras: [DeviceOption] = []
    @Published private(set) var microphones: [DeviceOption] = []
    @Published var errorMessage: String?

    @Published var cameraID: String? {
        didSet {
            guard cameraID != oldValue else { return }
            defaults.set(cameraID, forKey: Keys.camera)
            updateCameraPreview()
        }
    }
    @Published var microphoneID: String? {
        didSet {
            guard microphoneID != oldValue else { return }
            defaults.set(microphoneID, forKey: Keys.microphone)
            if microphoneID != nil { Task { await ensureMicrophonePermission() } }
        }
    }
    @Published var capturesSystemAudio: Bool {
        didSet { defaults.set(capturesSystemAudio, forKey: Keys.systemAudio) }
    }
    @Published var resolution: ResolutionPreset {
        didSet { defaults.set(resolution.rawValue, forKey: Keys.resolution) }
    }
    @Published var frameRate: FrameRatePreset {
        didSet { defaults.set(frameRate.rawValue, forKey: Keys.frameRate) }
    }
    @Published var countdownSeconds: Int {
        didSet { defaults.set(countdownSeconds, forKey: Keys.countdown) }
    }
    @Published var cursorMode: CursorCaptureMode {
        didSet { defaults.set(cursorMode.rawValue, forKey: Keys.cursorMode) }
    }
    @Published var autoCaptions: Bool {
        didSet { defaults.set(autoCaptions, forKey: Keys.autoCaptions) }
    }
    @Published var autoZoom: Bool {
        didSet { defaults.set(autoZoom, forKey: Keys.autoZoom) }
    }
    /// Edge length of the camera bubble in points; nil means "fit the recorded area".
    @Published private(set) var cameraPreviewSize: Double? {
        didSet { defaults.set(cameraPreviewSize, forKey: Keys.cameraSize) }
    }

    /// Shape of the camera bubble while recording; also the starting shape in the editor.
    @Published private(set) var cameraShape: OverlayShape {
        didSet { defaults.set(cameraShape.rawValue, forKey: Keys.cameraShape) }
    }

    var mode: CaptureMode {
        switch target {
        case .display: return .display
        case .window: return .window
        case .region: return .region
        }
    }

    /// Called with a finished project package.
    var onProjectReady: ((URL, _ transcribe: Bool) -> Void)?

    // MARK: Collaborators

    private let defaults = UserDefaults.standard
    private let recorder = ScreenRecorder()
    private let cursorRecorder = CursorRecorder()
    private let camera = CameraCapture()
    private let regionSelection = RegionSelectionController()
    private let windowPicker = WindowPickerController()
    private lazy var toolbar = RecordingToolbarPanel(model: self)
    private let highlight = TargetHighlightWindow()
    private let countdownWindow = CountdownWindow()
    private var bubble: CameraBubbleWindow?
    private var bubbleSettings = CameraOverlaySettings.default
    private var package: URL?
    private var started: ScreenRecorder.Started?
    private var tickTask: Task<Void, Never>?
    private var countdownTask: Task<Void, Never>?
    private var recordingStart: Date?
    private var cameraFileURL: URL?
    /// Identifies the stop in progress, so its watchdog and its save don't both clean up.
    private var stopAttempt: UUID?

    private enum Keys {
        static let camera = "recorder.camera"
        static let microphone = "recorder.microphone"
        static let systemAudio = "recorder.systemAudio"
        static let resolution = "recorder.resolution"
        static let frameRate = "recorder.frameRate"
        static let countdown = "recorder.countdown"
        static let cursorMode = "recorder.cursorMode"
        static let autoCaptions = "recorder.autoCaptions"
        static let autoZoom = "recorder.autoZoom"
        static let hasLaunched = "recorder.hasLaunched"
        static let cameraSize = "recorder.cameraSize"
        static let cameraShape = "recorder.cameraShape"
    }

    init() {
        let defaults = UserDefaults.standard
        target = .display(NSScreen.underMouse?.displayID ?? CGMainDisplayID())
        cameraID = defaults.string(forKey: Keys.camera)
        let firstLaunch = !defaults.bool(forKey: Keys.hasLaunched)
        microphoneID = firstLaunch
            ? AVCaptureDevice.default(for: .audio)?.uniqueID
            : defaults.string(forKey: Keys.microphone)
        defaults.set(true, forKey: Keys.hasLaunched)
        capturesSystemAudio = defaults.object(forKey: Keys.systemAudio) as? Bool ?? true
        resolution = ResolutionPreset(rawValue: defaults.string(forKey: Keys.resolution) ?? "") ?? .native
        frameRate = FrameRatePreset(rawValue: defaults.integer(forKey: Keys.frameRate)) ?? .fps60
        countdownSeconds = defaults.object(forKey: Keys.countdown) as? Int ?? 3
        cursorMode = CursorCaptureMode(rawValue: defaults.string(forKey: Keys.cursorMode) ?? "") ?? .enhanced
        autoCaptions = defaults.object(forKey: Keys.autoCaptions) as? Bool ?? true
        autoZoom = defaults.object(forKey: Keys.autoZoom) as? Bool ?? true
        cameraPreviewSize = defaults.object(forKey: Keys.cameraSize) as? Double
        cameraShape = OverlayShape(rawValue: defaults.string(forKey: Keys.cameraShape) ?? "") ?? .circle

        recorder.onStreamFailure = { [weak self] error in
            Task { @MainActor in self?.handleStreamFailure(error) }
        }
        refreshDevices()
    }

    // MARK: - Toolbar

    func showToolbar() {
        guard !phase.isActive else { return }
        if !ScreenPermission.isGranted {
            presentPermissionAlert()
            return
        }
        refreshDevices()
        if case .display(let id) = target, NSScreen.screen(for: id) == nil {
            target = .display(NSScreen.underMouse?.displayID ?? CGMainDisplayID())
        }
        isToolbarVisible = true
        toolbar.present(on: toolbarScreen)
        updateHighlight()
        updateCameraPreview()
    }

    func hideToolbar() {
        guard !phase.isActive else { return }
        isToolbarVisible = false
        toolbar.orderOut(nil)
        highlight.orderOut(nil)
        hideCameraPreview()
    }

    func toggleToolbar() {
        if phase == .recording {
            stopRecording()
        } else if isToolbarVisible {
            hideToolbar()
        } else {
            showToolbar()
        }
    }

    private var toolbarScreen: NSScreen? {
        if let id = target.displayID, let screen = NSScreen.screen(for: id) { return screen }
        let area = target.areaRect
        return NSScreen.screens.first { $0.frame.intersects(area) } ?? NSScreen.underMouse
    }

    func refreshDevices() {
        cameras = CameraCapture.availableDevices.map { DeviceOption(id: $0.uniqueID, name: $0.localizedName) }
        microphones = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external],
            mediaType: .audio,
            position: .unspecified
        ).devices.map { DeviceOption(id: $0.uniqueID, name: $0.localizedName) }
        if let cameraID, !cameras.contains(where: { $0.id == cameraID }) { self.cameraID = nil }
        if let microphoneID, !microphones.contains(where: { $0.id == microphoneID }) {
            self.microphoneID = microphones.first?.id
        }
    }

    // MARK: - Target

    var displays: [DeviceOption] {
        NSScreen.screens.map { DeviceOption(id: String($0.displayID), name: $0.localizedName) }
    }

    func chooseDisplay(_ displayID: CGDirectDisplayID? = nil) {
        let id = displayID ?? NSScreen.underMouse?.displayID ?? CGMainDisplayID()
        target = .display(id)
        toolbar.present(on: toolbarScreen)
        updateHighlight()
        updateCameraPreview()
    }

    func pickWindow() {
        guard !phase.isActive else { return }
        toolbar.orderOut(nil)
        highlight.orderOut(nil)
        bubble?.orderOut(nil)
        Task {
            do {
                let windows = try await ScreenRecorder.availableWindows()
                if let picked = await windowPicker.pick(from: windows) {
                    target = .window(picked)
                }
            } catch {
                present(error)
            }
            restoreToolbar()
        }
    }

    func pickRegion() {
        guard !phase.isActive, !regionSelection.isSelecting else { return }
        let screen = toolbarScreen ?? NSScreen.underMouse ?? NSScreen.main
        guard let screen else { return }
        toolbar.orderOut(nil)
        highlight.orderOut(nil)
        bubble?.orderOut(nil)
        Task {
            let initial: CGRect? = {
                if case .region(_, let rect) = target { return rect }
                return nil
            }()
            if let rect = await regionSelection.selectRegion(on: screen, initial: initial) {
                let clipped = rect.intersection(screen.frame).integral
                if clipped.width >= 64, clipped.height >= 64 {
                    target = .region(display: screen.displayID, rect: clipped)
                } else {
                    present(RecordingError.regionTooSmall)
                }
            }
            restoreToolbar()
        }
    }

    private func restoreToolbar() {
        guard isToolbarVisible else { return }
        toolbar.present(on: toolbarScreen)
        updateHighlight()
        updateCameraPreview()
    }

    private func updateHighlight() {
        guard isToolbarVisible, phase == .idle else {
            highlight.orderOut(nil)
            return
        }
        highlight.show(around: target.areaRect, label: target.title)
    }

    var targetSummary: String {
        "\(target.title) · \(resolution.displayName) · \(frameRate.displayName)"
    }

    // MARK: - Camera preview bubble

    private func updateCameraPreview() {
        guard isToolbarVisible || phase.isActive, cameraID != nil else {
            hideCameraPreview()
            return
        }
        Task {
            guard await ensureCameraPermission() else {
                cameraID = nil
                return
            }
            do {
                try await camera.start(deviceID: cameraID)
            } catch {
                cameraID = nil
                present(error)
                return
            }
            showBubble()
        }
    }

    private func showBubble() {
        let window = bubble ?? {
            let window = CameraBubbleWindow()
            window.setFrameProvider { [camera] in camera.newestPixelBuffer }
            window.onDragFinished = { [weak self] rect in
                guard let self else { return }
                self.bubbleSettings.setCenter(fromRect: rect, inAreaSize: self.target.areaRect.size)
            }
            window.onResized = { [weak self] size in
                guard let self else { return }
                self.bubbleSettings.size = size
                self.cameraPreviewSize = size
            }
            bubble = window
            return window
        }()
        let area = target.areaRect
        bubbleSettings.isEnabled = true
        bubbleSettings.shape = cameraShape
        bubbleSettings.size = cameraPreviewSize ?? min(220, max(120, area.height * 0.2))
        if bubbleSettings.matchingCorner(inAreaSize: area.size) == nil,
           !CGRect(x: 0, y: 0, width: 1, height: 1).contains(bubbleSettings.normalizedCenter) {
            bubbleSettings.move(to: .bottomRight, inAreaSize: area.size)
        }
        window.isDraggable = phase == .idle
        window.apply(settings: bubbleSettings, area: area)
        window.orderFrontRegardless()
    }

    /// Preset sizes offered in the toolbar's camera menu.
    static let cameraSizePresets: [(name: String, size: Double)] = [("小", 140), ("中", 200), ("大", 280)]

    func setCameraPreviewSize(_ size: Double) {
        cameraPreviewSize = size
        bubbleSettings.size = size
        if let bubble, bubble.isVisible {
            bubble.apply(settings: bubbleSettings, area: target.areaRect)
        }
    }

    func setCameraShape(_ shape: OverlayShape) {
        cameraShape = shape
        bubbleSettings.shape = shape
        if let bubble, bubble.isVisible {
            bubble.apply(settings: bubbleSettings, area: target.areaRect)
        }
    }

    /// The size the bubble shows at right now, for the settings slider.
    var effectiveCameraSize: Double {
        cameraPreviewSize ?? min(220, max(120, Double(target.areaRect.height) * 0.2))
    }

    private func hideCameraPreview() {
        bubble?.orderOut(nil)
        if !phase.isActive { camera.stop() }
    }

    /// The corner nearest to where the presenter left the bubble.
    private var bubbleCorner: OverlayCorner {
        let center = bubbleSettings.normalizedCenter
        switch (center.x < 0.5, center.y < 0.5) {
        case (true, true): return .bottomLeft
        case (true, false): return .topLeft
        case (false, true): return .bottomRight
        case (false, false): return .topRight
        }
    }

    // MARK: - Recording

    func toggleRecording() {
        switch phase {
        case .idle: beginCountdown()
        case .countdown: cancelCountdown()
        case .recording: stopRecording()
        case .stopping: break
        }
    }

    private func beginCountdown() {
        guard ScreenPermission.isGranted else {
            presentPermissionAlert()
            return
        }
        if !isToolbarVisible { showToolbar() }
        toolbar.orderOut(nil)
        highlight.orderOut(nil)
        bubble?.isDraggable = false

        countdownTask = Task {
            if microphoneID != nil, !(await ensureMicrophonePermission()) {
                microphoneID = nil
            }
            var remaining = countdownSeconds
            while remaining > 0 {
                phase = .countdown(remaining)
                countdownWindow.show(number: remaining, over: target.areaRect) { [weak self] in
                    self?.cancelCountdown()
                }
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
                remaining -= 1
            }
            countdownWindow.orderOut(nil)
            await startRecording()
        }
    }

    private func cancelCountdown() {
        countdownTask?.cancel()
        countdownTask = nil
        countdownWindow.orderOut(nil)
        phase = .idle
        restoreToolbar()
    }

    private func startRecording() async {
        do {
            let package = try ProjectStore.makePackage()
            self.package = package
            let screenURL = package.appendingPathComponent("screen.mp4")

            var excluded = Set(NSApp.windows.compactMap { window -> CGWindowID? in
                window.windowNumber > 0 ? CGWindowID(window.windowNumber) : nil
            })
            if let bubble { excluded.insert(bubble.captureWindowID) }

            let audio = AudioCaptureSettings(
                captureMicrophone: microphoneID != nil,
                captureSystemAudio: capturesSystemAudio
            )
            phase = .recording
            toolbar.present(on: toolbarScreen)

            let request = ScreenRecorder.Request(
                target: target,
                settings: RecordingSettings(resolution: resolution, frameRate: frameRate),
                audio: audio,
                microphoneID: microphoneID,
                showsSystemCursor: cursorMode == .system,
                excludedWindowIDs: excluded,
                outputURL: screenURL
            )
            let started = try await recorder.start(request)
            recLog.notice("startRecording: capture running")
            self.started = started
            cursorRecorder.start(area: started.areaRect, package: package)
            if cameraID != nil, camera.isRunning {
                let url = package.appendingPathComponent("camera.mov")
                do {
                    try camera.beginWriting(to: url)
                    cameraFileURL = url
                } catch {
                    cameraFileURL = nil
                }
            }
            recLog.notice("startRecording: camera writer \(self.cameraFileURL != nil)")
            recordingStart = Date()
            elapsed = 0
            tickTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard let self, let start = self.recordingStart else { return }
                    self.elapsed = Date().timeIntervalSince(start)
                }
            }
        } catch {
            phase = .idle
            cleanUpFailedTake()
            restoreToolbar()
            present(error)
        }
    }

    func stopRecording() {
        recLog.notice("stopRecording requested in phase \(String(describing: self.phase), privacy: .public), started \(self.started != nil), package \(self.package != nil)")
        guard phase == .recording, let package, let started else { return }
        phase = .stopping
        tickTask?.cancel()
        tickTask = nil

        // Saving normally takes well under a second. If something in the system frameworks
        // never answers, give the screen back instead of leaving the pill and bubble up.
        let attempt = UUID()
        stopAttempt = attempt
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard let self, self.stopAttempt == attempt, self.phase == .stopping else { return }
            self.stopAttempt = nil
            self.cameraFileURL = nil
            self.camera.cancelWriting()
            self.cursorRecorder.stop()
            self.finishTake()
            self.present(RecordingError.saveTimedOut)
        }

        Task {
            defer { if stopAttempt == attempt { stopAttempt = nil } }
            do {
                recLog.notice("stop: stopping screen recorder")
                let finished = try await recorder.stop()
                recLog.notice("stop: screen file done, \(finished.duration)s")
                let track = cursorRecorder.finish(startHostTime: finished.startHostTime, duration: finished.duration)
                recLog.notice("stop: cursor track done, \(track.clicks.count) clicks")
                var cameraAsset: CameraAsset?
                if cameraFileURL != nil, let first = await camera.finishWriting() {
                    cameraAsset = CameraAsset(
                        file: "camera.mov",
                        offset: max(0, first - finished.startHostTime),
                        hasAudio: false
                    )
                }
                cameraFileURL = nil
                recLog.notice("stop: camera done, has camera \(cameraAsset != nil)")

                let cursorBaked = cursorMode == .system
                if !cursorBaked { try? track.write(to: package.appendingPathComponent("cursor.json")) }

                var edit = EditState()
                edit.trimEnd = nil
                edit.camera.corner = bubbleCorner
                edit.camera.shape = cameraShape
                // Keep the bubble roughly as big, relative to the screen, as it was while recording.
                let areaHeight = max(1, Double(started.areaRect.height))
                let edge = Double(bubbleSettings.edge(inAreaSize: started.areaRect.size))
                edit.camera.size = min(
                    max(edge / areaHeight * 0.85, CameraLayout.sizeRange.lowerBound),
                    CameraLayout.sizeRange.upperBound
                )
                if autoZoom {
                    edit.zoomSegments = ZoomSuggester.suggest(from: track, duration: finished.duration, style: edit.zoom)
                }
                let manifest = ProjectManifest(
                    name: ProjectStore.displayName(of: package),
                    createdAt: Date(),
                    duration: finished.duration,
                    screen: ScreenAsset(
                        file: "screen.mp4",
                        pixelWidth: Int(started.pixelSize.width),
                        pixelHeight: Int(started.pixelSize.height),
                        pointWidth: started.areaRect.width,
                        pointHeight: started.areaRect.height,
                        frameRate: frameRate.rawValue,
                        hasAudio: microphoneID != nil || capturesSystemAudio,
                        cursorIsBakedIn: cursorBaked
                    ),
                    camera: cameraAsset,
                    cursorFile: cursorBaked ? nil : "cursor.json",
                    edit: edit
                )
                try ProjectStore.save(manifest, to: package)
                recLog.notice("stop: manifest saved")
                await ProjectStore.writeThumbnail(for: package, screenFile: "screen.mp4")
                recLog.notice("stop: thumbnail written, opening editor")

                // Late but saved: the watchdog already cleaned up, so only open the project.
                if stopAttempt == attempt { finishTake() }
                onProjectReady?(package, autoCaptions && microphoneID != nil)
            } catch {
                recLog.error("stop failed: \(error.localizedDescription)")
                guard stopAttempt == attempt else { return }
                cameraFileURL = nil
                camera.cancelWriting()
                cursorRecorder.stop()
                finishTake()
                cleanUpFailedTake()
                present(error)
            }
        }
    }

    /// Throws the take away and counts down again.
    func restartRecording() {
        guard phase == .recording else { return }
        Task {
            await discardCurrentTake()
            phase = .idle
            beginCountdown()
        }
    }

    /// Throws the take away and returns to the toolbar.
    func cancelRecording() {
        guard phase == .recording else { return }
        Task {
            await discardCurrentTake()
            phase = .idle
            restoreToolbar()
        }
    }

    private func discardCurrentTake() async {
        tickTask?.cancel()
        tickTask = nil
        await recorder.cancel()
        cursorRecorder.stop()
        camera.cancelWriting()
        cameraFileURL = nil
        cleanUpFailedTake()
        elapsed = 0
    }

    private func finishTake() {
        phase = .idle
        elapsed = 0
        recordingStart = nil
        package = nil
        started = nil
        isToolbarVisible = false
        toolbar.orderOut(nil)
        highlight.orderOut(nil)
        bubble?.orderOut(nil)
        camera.stop()
    }

    private func cleanUpFailedTake() {
        if let package { try? FileManager.default.removeItem(at: package) }
        package = nil
        started = nil
    }

    private func handleStreamFailure(_ error: Error) {
        guard phase == .recording else { return }
        Task {
            await discardCurrentTake()
            phase = .idle
            restoreToolbar()
            present(error)
        }
    }

    var elapsedText: String {
        let total = Int(elapsed)
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    // MARK: - Permissions

    private func ensureMicrophonePermission() async -> Bool {
        switch MicrophonePermission.status {
        case .granted: return true
        case .undetermined: return await MicrophonePermission.request()
        case .denied:
            present(RecordingError.microphonePermissionDenied)
            return false
        }
    }

    private func ensureCameraPermission() async -> Bool {
        switch CameraPermission.status {
        case .granted: return true
        case .undetermined: return await CameraPermission.request()
        case .denied:
            present(RecordingError.cameraPermissionDenied)
            return false
        }
    }

    func presentPermissionAlert() {
        let alert = NSAlert()
        alert.messageText = "需要「屏幕与系统录音」权限"
        alert.informativeText = "请在「系统设置 → 隐私与安全性 → 屏幕与系统录音」中勾选 Demo Studio，然后重新打开应用。这是 macOS 的要求，授权一次即可。"
        alert.addButton(withTitle: "打开系统设置")
        alert.addButton(withTitle: "稍后")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            _ = ScreenPermission.request()
            ScreenPermission.openSystemSettings()
        }
    }

    private func present(_ error: Error) {
        let alert = NSAlert()
        if let recordingError = error as? RecordingError {
            alert.messageText = recordingError.errorDescription ?? "录制出错"
            alert.informativeText = [recordingError.failureReason, recordingError.recoverySuggestion]
                .compactMap { $0 }
                .joined(separator: "\n\n")
        } else {
            alert.messageText = "录制出错"
            alert.informativeText = error.localizedDescription
        }
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
