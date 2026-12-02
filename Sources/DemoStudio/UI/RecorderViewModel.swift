import AppKit
import AVFoundation
import Foundation

@MainActor
final class RecorderViewModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case starting
        case recording
        case stopping

        var isBusy: Bool { self == .starting || self == .stopping }
    }

    enum Screen: Equatable {
        case setup(SetupStep)
        /// Configured: the timer, the record button, and whatever the last take produced.
        case ready
    }

    /// Changing the region changes the recorded area, which the bubble is positioned against.
    @Published var settings = RecordingSettings.default {
        didSet { if settings.region != oldValue.region { updateBubble() } }
    }
    /// Everything the bubble does differently while recording follows from the phase, so it is
    /// derived here instead of being poked at each transition site.
    @Published private(set) var phase: Phase = .idle {
        didSet { if phase != oldValue { updateBubble() } }
    }
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var lastRecordingURL: URL?
    @Published private(set) var lastSubtitleURL: URL?
    @Published private(set) var lastCaptionedVideoURL: URL?
    @Published private(set) var isPermissionGranted = ScreenPermission.isGranted
    @Published private(set) var cameraPermission = CameraPermission.status
    @Published private(set) var microphonePermission = MicrophonePermission.status
    @Published private(set) var speechPermission = SpeechPermission.status
    @Published private(set) var isGeneratingSubtitles = false
    @Published private(set) var subtitleProgress: Double = 0
    @Published private(set) var subtitleStatusText: String?
    /// When on, a finished recording with microphone audio kicks off subtitle generation
    /// without an extra click.
    @Published var autoGenerateSubtitles = true
    @Published var errorMessage: String?

    /// One `didSet` handles everything the overlay can change: turning the camera on and off,
    /// and restyling or repositioning the on-screen bubble.
    @Published var overlay = CameraOverlaySettings.default {
        didSet { overlayDidChange(from: oldValue) }
    }

    /// Microphone and system audio both default on; the mixer keeps the mic a little louder.
    @Published var audio = AudioCaptureSettings.default {
        didSet { audioDidChange(from: oldValue) }
    }

    /// Read once when recording starts, because the move is composited into the file rather than
    /// applied afterwards.
    @Published var zoom = ZoomFollowSettings.default

    /// The camera bubble is positioned inside the recorded area, so the area has to be chosen
    /// before the overlay can be configured. Starts undecided so the UI forces that order.
    @Published private(set) var hasChosenScope = false

    @Published private(set) var screen: Screen = .setup(.scope)

    private let recorder = ScreenRecorder()
    private let camera = CameraCapture()
    private let regionSelection = RegionSelectionController()
    private var bubbleWindow: CameraBubbleWindow?
    private var startDate: Date?
    private var tickTask: Task<Void, Never>?
    private var activationObservers: [any NSObjectProtocol] = []

    init() {
        recorder.onStreamFailure = { [weak self] error in
            Task { @MainActor in self?.handleStreamFailure(error) }
        }
        observeActivation()
    }

    deinit {
        for observer in activationObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// While idle the bubble follows Demo Studio's own focus, so it has to be told when that
    /// focus changes.
    private func observeActivation() {
        let names = [
            NSApplication.didBecomeActiveNotification,
            NSApplication.willResignActiveNotification
        ]
        activationObservers = names.map { name in
            NotificationCenter.default.addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.updateBubbleVisibility() }
            }
        }
    }

    var elapsedText: String {
        let total = Int(elapsed)
        return String(format: "%02d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }

    var recordingsDirectory: URL { OutputLocation.directory }

    // MARK: - Setup flow

    /// Only the recording area is a prerequisite — everything after it has a usable default, so
    /// the rest of the walkthrough can be skipped.
    var canLeaveCurrentStep: Bool { hasChosenScope }

    func canJump(to step: SetupStep) -> Bool {
        hasChosenScope || step == .scope
    }

    func goToNextStep() {
        guard case .setup(let step) = screen, canLeaveCurrentStep else { return }
        screen = step.next.map(Screen.setup) ?? .ready
    }

    func goToPreviousStep() {
        guard case .setup(let step) = screen, let previous = step.previous else { return }
        screen = .setup(previous)
    }

    func jump(to step: SetupStep) {
        guard canJump(to: step) else { return }
        screen = .setup(step)
    }

    func finishSetup() {
        guard canLeaveCurrentStep else { return }
        screen = .ready
    }

    /// Settings are baked into the frames as they are written, so they can only be revisited
    /// between takes.
    func editSettings() {
        guard phase == .idle else { return }
        screen = .setup(.scope)
    }

    // MARK: - Setup summary

    var scopeSummary: String {
        [
            settings.region?.displayName ?? "全屏",
            settings.resolution.displayName,
            settings.frameRate.displayName
        ]
        .joined(separator: " · ")
    }

    var cameraSummary: String {
        guard overlay.isEnabled else { return "关闭" }
        return "\(Int(overlay.size)) pt · \(overlay.shape.displayName)"
    }

    var zoomSummary: String {
        guard zoom.isEnabled else { return "关闭" }
        return "\(zoom.magnificationText) · 点击切换"
    }

    var audioSummary: String {
        switch (audio.captureMicrophone, audio.captureSystemAudio) {
        case (true, true): return "麦克风 + 系统音频"
        case (true, false): return "仅麦克风"
        case (false, true): return "仅系统音频"
        case (false, false): return "静音"
        }
    }

    var subtitleSummary: String {
        guard autoGenerateSubtitles else { return "手动生成" }
        return audio.captureMicrophone ? "录完自动生成" : "需要先打开麦克风"
    }

    // MARK: - Permission

    func refreshPermission() {
        isPermissionGranted = ScreenPermission.isGranted
        cameraPermission = CameraPermission.status
        microphonePermission = MicrophonePermission.status
        speechPermission = SpeechPermission.status
    }

    /// The system prompt only appears once per app identity; afterwards the user has to go
    /// through System Settings, so offer both paths.
    func requestPermission() {
        if ScreenPermission.request() {
            isPermissionGranted = true
        } else {
            ScreenPermission.openSystemSettings()
        }
    }

    func openSystemSettings() {
        ScreenPermission.openSystemSettings()
    }

    func openCameraSystemSettings() {
        CameraPermission.openSystemSettings()
    }

    func openMicrophoneSystemSettings() {
        MicrophonePermission.openSystemSettings()
    }

    func openSpeechSystemSettings() {
        SpeechPermission.openSystemSettings()
    }

    // MARK: - Audio

    private func audioDidChange(from old: AudioCaptureSettings) {
        guard old != audio else { return }
        guard audio.captureMicrophone, !old.captureMicrophone else { return }

        Task {
            guard await ensureMicrophonePermission() else {
                audio.captureMicrophone = false
                return
            }
        }
    }

    private func ensureMicrophonePermission() async -> Bool {
        switch MicrophonePermission.status {
        case .granted:
            return true
        case .undetermined:
            let granted = await MicrophonePermission.request()
            microphonePermission = MicrophonePermission.status
            return granted
        case .denied:
            microphonePermission = .denied
            present(RecordingError.microphonePermissionDenied)
            return false
        }
    }

    // MARK: - Camera overlay

    /// The overlay is only configurable after a recording area exists, and only while idle —
    /// position and style are baked in when recording starts.
    var canConfigureCamera: Bool {
        hasChosenScope && phase == .idle && !regionSelection.isSelecting
    }

    var canEditOverlayStyle: Bool { canConfigureCamera }

    private func overlayDidChange(from old: CameraOverlaySettings) {
        guard old != overlay else { return }

        if old.isEnabled != overlay.isEnabled {
            if overlay.isEnabled {
                guard canConfigureCamera else {
                    overlay.isEnabled = false
                    return
                }
                startCamera()
            } else {
                stopCamera()
            }
            return
        }

        updateBubble()
    }

    /// Turns the overlay off and hides the bubble. Used when a recording ends so the PiP does
    /// not keep floating over the desktop afterwards.
    private func dismissCameraOverlay() {
        if overlay.isEnabled {
            overlay.isEnabled = false
        } else {
            stopCamera()
        }
    }

    private func startCamera() {
        Task {
            guard hasChosenScope else {
                overlay.isEnabled = false
                return
            }

            guard await ensureCameraPermission() else {
                // Bounces the switch back, which re-enters this handler and takes the
                // disable path.
                overlay.isEnabled = false
                return
            }

            do {
                try await camera.start()
                showBubble()
            } catch {
                overlay.isEnabled = false
                present(error)
            }
        }
    }

    private func stopCamera() {
        camera.stop()
        bubbleWindow?.orderOut(nil)
    }

    private func ensureCameraPermission() async -> Bool {
        switch CameraPermission.status {
        case .granted:
            return true
        case .undetermined:
            let granted = await CameraPermission.request()
            cameraPermission = CameraPermission.status
            return granted
        case .denied:
            cameraPermission = .denied
            present(RecordingError.cameraPermissionDenied)
            return false
        }
    }

    /// Which preset the bubble currently sits on, or `.custom` after it has been dragged.
    var overlayPositionPreset: OverlayPositionPreset {
        overlay.matchingCorner(inAreaSize: recordingArea.size).map(
            OverlayPositionPreset.corner
        ) ?? .custom
    }

    func moveOverlay(to corner: OverlayCorner) {
        overlay.move(to: corner, inAreaSize: recordingArea.size)
    }

    private func showBubble() {
        let window: CameraBubbleWindow
        if let existing = bubbleWindow {
            window = existing
        } else {
            window = CameraBubbleWindow()
            window.setFrameProvider { [camera] in camera.newestPixelBuffer }
            window.onDragFinished = { [weak self] bubble in
                self?.handleBubbleDragged(to: bubble)
            }
            bubbleWindow = window
        }

        updateBubble()
    }

    private func updateBubble() {
        guard overlay.isEnabled, let bubbleWindow else { return }
        // While recording the bubble must let clicks through to whatever is being demonstrated
        // underneath it.
        bubbleWindow.isDraggable = phase == .idle
        bubbleWindow.apply(settings: overlay, area: recordingArea)
        updateBubbleVisibility()
    }

    /// The bubble floats above every other application while recording, which is required so
    /// the presenter can still see themselves. While idle it only stays up for positioning,
    /// and only while Demo Studio is the active app — otherwise it would cover other windows.
    private func updateBubbleVisibility() {
        guard overlay.isEnabled, let bubbleWindow else { return }

        if regionSelection.isSelecting {
            bubbleWindow.orderOut(nil)
            return
        }

        if phase == .idle, !NSApp.isActive {
            bubbleWindow.orderOut(nil)
        } else {
            bubbleWindow.orderFrontRegardless()
        }
    }

    /// The window already applied the snapping, so this only records where it ended up.
    private func handleBubbleDragged(to bubble: CGRect) {
        overlay.setCenter(fromRect: bubble, inAreaSize: recordingArea.size)
    }

    // MARK: - Recording area

    /// The area being recorded, in AppKit screen coordinates: the chosen region, or the whole
    /// display when recording full screen.
    private var recordingArea: CGRect {
        if let region = settings.region { return region.rect }
        return recordingScreen?.frame ?? .zero
    }

    /// `NSScreen.main` follows keyboard focus, but the recorder always captures the display
    /// that `CGMainDisplayID` points at, so the bubble has to track the same one.
    private var recordingScreen: NSScreen? {
        let mainDisplayID = CGMainDisplayID()
        let match = NSScreen.screens.first { screen in
            let number = screen.deviceDescription[
                NSDeviceDescriptionKey("NSScreenNumber")
            ] as? NSNumber
            return number?.uint32Value == mainDisplayID
        }
        return match ?? NSScreen.main
    }

    var regionDisplayName: String? { settings.region?.displayName }

    func useFullScreen() {
        settings.region = nil
        lockScope()
    }

    /// Puts the selection overlay up. Leaves the region untouched when the user cancels, so a
    /// mis-click does not lose an existing selection. The camera bubble is hidden for the
    /// duration so it cannot sit on top of the dimming mask.
    func selectRegion() {
        guard let screen = recordingScreen, !regionSelection.isSelecting else { return }

        // Hide the bubble before the dimming mask appears; isSelecting flips only after the
        // window is created inside selectRegion(on:initial:).
        bubbleWindow?.orderOut(nil)

        Task {
            let picked = await regionSelection.selectRegion(
                on: screen,
                initial: settings.region?.rect
            )

            defer { updateBubbleVisibility() }

            guard let picked else { return }

            guard let region = CaptureRegion(rect: picked).clamped(to: screen.frame) else {
                present(RecordingError.regionTooSmall)
                return
            }
            settings.region = region
            lockScope()
            // Re-anchor inside the new area when the overlay is already on.
            if overlay.isEnabled {
                overlay.move(to: .bottomRight, inAreaSize: recordingArea.size)
            }
        }
    }

    private func lockScope() {
        let wasReady = hasChosenScope
        hasChosenScope = true
        if !wasReady {
            overlay.move(to: .bottomRight, inAreaSize: recordingArea.size)
        }
    }

    // MARK: - Recording

    func toggleRecording() {
        switch phase {
        case .idle: startRecording()
        case .recording: stopRecording()
        case .starting, .stopping: break
        }
    }

    private func startRecording() {
        phase = .starting
        errorMessage = nil

        // The bubble is on screen for the user's benefit; the copy that ends up in the file
        // comes from compositing, so the window itself has to stay out of the capture.
        var excludedWindowIDs: Set<CGWindowID> = []
        if overlay.isEnabled, let bubbleWindow {
            excludedWindowIDs.insert(bubbleWindow.captureWindowID)
        }

        Task {
            if audio.captureMicrophone {
                guard await ensureMicrophonePermission() else {
                    phase = .idle
                    return
                }
            }

            do {
                _ = try await recorder.startRecording(
                    settings: settings,
                    overlay: overlay,
                    zoom: zoom,
                    cameraFrame: overlay.isEnabled ? { [camera] in camera.newestPixelBuffer } : nil,
                    excludedWindowIDs: excludedWindowIDs,
                    audio: audio
                )
                phase = .recording
                beginTicking()
            } catch {
                phase = .idle
                present(error)
            }
        }
    }

    private func stopRecording() {
        phase = .stopping
        stopTicking()
        let shouldAutoSubtitle = autoGenerateSubtitles && audio.captureMicrophone

        Task {
            do {
                lastRecordingURL = try await recorder.stopRecording()
                lastSubtitleURL = nil
                lastCaptionedVideoURL = nil
                subtitleStatusText = nil
            } catch {
                present(error)
            }
            phase = .idle
            elapsed = 0
            // The PiP is a recording aid, not a permanent desktop widget.
            dismissCameraOverlay()

            if shouldAutoSubtitle, lastRecordingURL != nil {
                generateSubtitlesForLastRecording()
            }
        }
    }

    func revealLastRecording() {
        let url = lastCaptionedVideoURL ?? lastRecordingURL
        guard let url else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func revealLastSubtitles() {
        guard let lastSubtitleURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([lastSubtitleURL])
    }

    /// Transcribes the latest recording, writes an SRT, and burns captions into a sibling MP4.
    func generateSubtitlesForLastRecording() {
        guard let recordingURL = lastRecordingURL, !isGeneratingSubtitles else { return }
        guard phase == .idle else { return }

        isGeneratingSubtitles = true
        subtitleProgress = 0
        subtitleStatusText = "正在准备…"
        errorMessage = nil

        Task {
            guard await ensureSpeechPermission() else {
                isGeneratingSubtitles = false
                subtitleStatusText = "需要语音识别权限才能生成字幕"
                return
            }

            do {
                // Very short clips almost never contain usable speech.
                let asset = AVURLAsset(url: recordingURL)
                let seconds = CMTimeGetSeconds(try await asset.load(.duration))
                if seconds < 1.5 {
                    throw RecordingError.subtitleEmpty
                }

                subtitleStatusText = "正在识别语音…"
                let result = try await SubtitleGenerator.generate(for: recordingURL) { [weak self] value in
                    Task { @MainActor in
                        self?.subtitleProgress = value
                        if value < 0.7 {
                            self?.subtitleStatusText = "正在识别语音…"
                        } else if value < 1 {
                            self?.subtitleStatusText = "正在烧录字幕…"
                        }
                    }
                }
                lastSubtitleURL = result.srtURL
                lastCaptionedVideoURL = result.captionedVideoURL
                if let captioned = result.captionedVideoURL {
                    subtitleStatusText =
                        "已生成 \(result.segmentCount) 条字幕 → \(captioned.lastPathComponent)（请打开带「-字幕」的文件）"
                } else if let burnError = result.burnErrorDescription {
                    subtitleStatusText = "已生成 \(result.segmentCount) 条字幕（SRT）。烧录失败：\(burnError)"
                } else {
                    subtitleStatusText = "已生成 \(result.segmentCount) 条字幕（SRT）"
                }
                subtitleProgress = 1
                let reveal = result.captionedVideoURL ?? result.srtURL
                NSWorkspace.shared.activateFileViewerSelecting([reveal])
            } catch {
                subtitleStatusText = nil
                present(error)
            }

            isGeneratingSubtitles = false
        }
    }

    private func ensureSpeechPermission() async -> Bool {
        switch SpeechPermission.status {
        case .granted:
            speechPermission = .granted
            return true
        case .undetermined:
            let granted = await SpeechPermission.request()
            speechPermission = SpeechPermission.status
            if !granted {
                present(RecordingError.speechPermissionDenied)
            }
            return granted
        case .denied:
            speechPermission = .denied
            present(RecordingError.speechPermissionDenied)
            return false
        }
    }

    // MARK: - Elapsed time

    private func beginTicking() {
        startDate = Date()
        elapsed = 0
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard let self, let startDate = self.startDate else { return }
                self.elapsed = Date().timeIntervalSince(startDate)
            }
        }
    }

    private func stopTicking() {
        tickTask?.cancel()
        tickTask = nil
        startDate = nil
    }

    // MARK: - Errors

    private func handleStreamFailure(_ error: Error) {
        guard phase == .recording || phase == .starting else { return }
        stopTicking()
        phase = .idle
        elapsed = 0
        dismissCameraOverlay()
        present(error)
    }

    private func present(_ error: Error) {
        if let recordingError = error as? RecordingError {
            errorMessage = [
                recordingError.errorDescription,
                recordingError.failureReason,
                recordingError.recoverySuggestion
            ]
            .compactMap { $0 }
            .joined(separator: "\n\n")

            switch recordingError {
            case .permissionDenied:
                isPermissionGranted = false
            case .cameraPermissionDenied:
                cameraPermission = .denied
            case .microphonePermissionDenied:
                microphonePermission = .denied
            case .speechPermissionDenied:
                speechPermission = .denied
            default:
                break
            }
        } else {
            errorMessage = error.localizedDescription
        }
    }
}
