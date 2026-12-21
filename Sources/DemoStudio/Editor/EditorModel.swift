@preconcurrency import AVFoundation
import AppKit
import Combine
import Foundation

enum InspectorTab: String, CaseIterable, Identifiable {
    case background
    case cursor
    case zoom
    case camera
    case captions

    var id: String { rawValue }

    var title: String {
        switch self {
        case .background: return "外观"
        case .cursor: return "光标"
        case .zoom: return "缩放"
        case .camera: return "摄像头"
        case .captions: return "字幕"
        }
    }

    var icon: String {
        switch self {
        case .background: return "photo.on.rectangle.angled"
        case .cursor: return "cursorarrow.rays"
        case .zoom: return "plus.magnifyingglass"
        case .camera: return "person.crop.square"
        case .captions: return "captions.bubble"
        }
    }
}

enum ExportState: Equatable {
    case idle
    case running(Double)
    case finished(URL)
    case failed(String)
}

enum NarrationState: Equatable {
    case idle
    case recording
    case saving
}

/// Everything one open project needs: the edits, the player, undo, autosave, export and
/// the post-recording narration.
@MainActor
final class EditorModel: ObservableObject {
    static let previewSize = CGSize(width: 1600, height: 900)

    let package: URL
    let player = AVPlayer()

    @Published private(set) var manifest: ProjectManifest
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var isPlaying = false
    @Published var selectedZoomID: UUID? {
        didSet { if selectedZoomID != nil { selectedCaptionID = nil } }
    }
    @Published var selectedCaptionID: Int? {
        didSet { if selectedCaptionID != nil { selectedZoomID = nil } }
    }
    @Published var inspectorTab: InspectorTab = .background
    @Published var isPickingFocus = false
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    @Published private(set) var isTranscribing = false
    /// Names and terms the recognizer should expect, shared by every project.
    @Published var captionVocabulary: String = UserDefaults.standard.string(forKey: "captions.vocabulary") ?? "" {
        didSet { UserDefaults.standard.set(captionVocabulary, forKey: "captions.vocabulary") }
    }
    /// Whisper when its model is downloaded (falls back to Apple Speech otherwise).
    @Published var captionEngine: CaptionEngine = CaptionEngine(
        rawValue: UserDefaults.standard.string(forKey: "captions.engine") ?? ""
    ) ?? .whisper {
        didSet { UserDefaults.standard.set(captionEngine.rawValue, forKey: "captions.engine") }
    }
    @Published private(set) var transcriptionProgress: Double = 0
    @Published var exportState: ExportState = .idle
    @Published var isExportSheetPresented = false
    @Published var exportOptions = ExportOptions()
    @Published private(set) var narrationState: NarrationState = .idle
    @Published var toast: String?
    @Published var errorMessage: String?

    private(set) var renderer: SceneRenderer
    private(set) var cursorTrack: CursorTrack?
    private var composition: ProjectComposition?
    private var timeObserver: Any?
    private var statusObserver: AnyCancellable?
    private var saveTask: Task<Void, Never>?
    private var undoStack: [EditState] = []
    private var redoStack: [EditState] = []
    private var pendingUndoBase: EditState?
    private var undoCommitTask: Task<Void, Never>?
    private var isSeeking = false
    private var pendingSeek: Double?
    private var exporter: ProjectExporter?
    private var narrationRecorder: CameraNarrationRecorder?
    private var narrationStart: Double = 0
    private var toastTask: Task<Void, Never>?

    var edit: EditState { manifest.edit }
    var duration: Double { manifest.duration }
    var trimStart: Double { edit.trimStart }
    var trimEnd: Double { manifest.effectiveTrimEnd }
    var hasCursorTrack: Bool { cursorTrack != nil && !manifest.screen.cursorIsBakedIn }
    var hasCamera: Bool { manifest.camera != nil }
    var activeNarrationRecorder: CameraNarrationRecorder? { narrationRecorder }
    var projectName: String { ProjectStore.displayName(of: package) }

    init(package: URL) throws {
        self.package = package
        let manifest = try ProjectStore.load(package)
        self.manifest = manifest
        cursorTrack = manifest.cursorFile.flatMap { CursorTrack.load(from: package.appendingPathComponent($0)) }
        renderer = SceneRenderer(package: package, manifest: manifest, cursorTrack: cursorTrack)
        player.actionAtItemEnd = .pause
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 30),
            queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, self.isPlaying, !self.isSeeking else { return }
                self.currentTime = time.seconds
                if time.seconds >= self.trimEnd - 0.01 { self.pause() }
            }
        }
        statusObserver = player.publisher(for: \.timeControlStatus)
            .receive(on: RunLoop.main)
            .sink { [weak self] status in
                guard let self else { return }
                if status == .paused, self.isPlaying, self.narrationState == .idle {
                    self.isPlaying = false
                }
            }
        Task { await loadComposition(seekTo: manifest.edit.trimStart) }
    }

    func tearDown() {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        exporter?.cancel()
        flushSave()
    }

    // MARK: - Player

    private func loadComposition(seekTo time: Double) async {
        do {
            let composition = try await ProjectComposition.make(package: package, manifest: manifest)
            self.composition = composition
            let item = AVPlayerItem(asset: composition.asset)
            item.videoComposition = composition.videoComposition(
                renderer: renderer,
                renderSize: Self.previewSize,
                frameRate: manifest.screen.frameRate
            )
            item.audioMix = composition.audioMix
            item.forwardPlaybackEndTime = CMTime(seconds: trimEnd, preferredTimescale: 600)
            player.replaceCurrentItem(with: item)
            seek(to: time)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Edits only change what the compositor draws, so a new video composition is enough; the
    /// paused frame is re-rendered by seeking to where it already is.
    private func refreshPreview() {
        guard let item = player.currentItem, let composition else { return }
        item.videoComposition = composition.videoComposition(
            renderer: renderer,
            renderSize: Self.previewSize,
            frameRate: manifest.screen.frameRate
        )
        item.forwardPlaybackEndTime = CMTime(seconds: trimEnd, preferredTimescale: 600)
        if !isPlaying { seek(to: currentTime) }
    }

    func togglePlay() {
        isPlaying ? pause() : play()
    }

    func play() {
        guard narrationState == .idle else { return }
        if currentTime >= trimEnd - 0.05 || currentTime < trimStart {
            seek(to: trimStart)
        }
        isPlaying = true
        player.play()
    }

    func pause() {
        player.pause()
        isPlaying = false
        currentTime = player.currentTime().seconds.isFinite ? player.currentTime().seconds : currentTime
    }

    /// Seeks precisely, dropping intermediate targets while a seek is in flight so scrubbing
    /// stays responsive.
    func seek(to time: Double) {
        let clamped = min(max(time, 0), duration)
        currentTime = clamped
        if isSeeking {
            pendingSeek = clamped
            return
        }
        isSeeking = true
        player.seek(
            to: CMTime(seconds: clamped, preferredTimescale: 6000),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.isSeeking = false
                if let next = self.pendingSeek {
                    self.pendingSeek = nil
                    self.seek(to: next)
                }
            }
        }
    }

    func step(frames: Int) {
        pause()
        seek(to: currentTime + Double(frames) / Double(max(manifest.screen.frameRate, 1)))
    }

    // MARK: - Editing

    /// The one entry point for changing the project. Coalesces rapid changes (a slider drag)
    /// into one undo step and schedules an autosave.
    func update(_ change: (inout EditState) -> Void) {
        var next = manifest.edit
        change(&next)
        apply(next, registerUndo: true)
    }

    private func apply(_ next: EditState, registerUndo: Bool) {
        let previous = manifest.edit
        guard next != previous else { return }
        if registerUndo {
            if pendingUndoBase == nil { pendingUndoBase = previous }
            undoCommitTask?.cancel()
            undoCommitTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(600))
                guard !Task.isCancelled else { return }
                self?.commitUndoStep()
            }
            redoStack.removeAll()
        }
        manifest.edit = next
        renderer.update(edit: next)
        refreshPreview()
        updateUndoFlags()
        scheduleSave()
    }

    private func commitUndoStep() {
        guard let base = pendingUndoBase else { return }
        pendingUndoBase = nil
        undoStack.append(base)
        if undoStack.count > 200 { undoStack.removeFirst() }
        updateUndoFlags()
    }

    func undo() {
        undoCommitTask?.cancel()
        commitUndoStep()
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(manifest.edit)
        apply(previous, registerUndo: false)
        validateSelection()
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(manifest.edit)
        apply(next, registerUndo: false)
        validateSelection()
    }

    private func updateUndoFlags() {
        canUndo = !undoStack.isEmpty || pendingUndoBase != nil
        canRedo = !redoStack.isEmpty
    }

    private func validateSelection() {
        if let id = selectedZoomID, !edit.zoomSegments.contains(where: { $0.id == id }) {
            selectedZoomID = nil
        }
        if let index = selectedCaptionID, !edit.captions.indices.contains(index) {
            selectedCaptionID = nil
        }
    }

    // MARK: - Saving

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    func flushSave() {
        saveTask?.cancel()
        saveTask = nil
        saveNow()
    }

    private func saveNow() {
        do {
            try ProjectStore.save(manifest, to: package)
        } catch {
            errorMessage = "保存失败：\(error.localizedDescription)"
        }
    }

    func showToast(_ text: String) {
        toast = text
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    // MARK: - Trim

    func setTrim(start: Double? = nil, end: Double? = nil) {
        update { edit in
            if let start {
                edit.trimStart = min(max(0, start), (edit.trimEnd ?? duration) - 0.5)
            }
            if let end {
                let clamped = max(min(duration, end), edit.trimStart + 0.5)
                edit.trimEnd = clamped >= duration - 0.001 ? nil : clamped
            }
        }
    }

    // MARK: - Zoom

    var selectedZoom: ZoomSegment? {
        guard let id = selectedZoomID else { return nil }
        return edit.zoomSegments.first { $0.id == id }
    }

    func updateSelectedZoom(_ change: (inout ZoomSegment) -> Void) {
        guard let id = selectedZoomID else { return }
        update { edit in
            guard let index = edit.zoomSegments.firstIndex(where: { $0.id == id }) else { return }
            change(&edit.zoomSegments[index])
            edit.zoomSegments[index].isAutomatic = false
        }
    }

    /// Adds a zoom at `time`, squeezed into the free space around it.
    func addZoom(at time: Double? = nil) {
        let at = time ?? currentTime
        let sorted = edit.zoomSegments.sorted { $0.start < $1.start }
        if sorted.contains(where: { at >= $0.start && at < $0.end }) {
            showToast("这里已经有一段缩放")
            return
        }
        let previousEnd = sorted.last { $0.end <= at }?.end ?? 0
        let nextStart = sorted.first { $0.start > at }?.start ?? duration
        let start = max(previousEnd, at)
        let end = min(nextStart, start + 3)
        guard end - start >= ZoomSegment.minimumDuration else {
            showToast("空间不够，先缩短相邻的缩放")
            return
        }
        var segment = ZoomSegment(start: start, end: end, scale: edit.zoom.defaultScale)
        if let cursor = renderer.cursorPath, hasCursorTrack {
            segment.manualFocus = cursor.position(at: start + 0.5)
        } else {
            segment.focusMode = .manual
        }
        update { $0.zoomSegments.append(segment) }
        selectedZoomID = segment.id
        inspectorTab = .zoom
    }

    func deleteSelection() {
        if let id = selectedZoomID {
            update { $0.zoomSegments.removeAll { $0.id == id } }
            selectedZoomID = nil
        } else if let index = selectedCaptionID, edit.captions.indices.contains(index) {
            update { $0.captions.remove(at: index) }
            selectedCaptionID = nil
        }
    }

    func regenerateZooms() {
        guard let cursorTrack else {
            showToast("这段录制没有点击数据")
            return
        }
        let suggested = ZoomSuggester.suggest(from: cursorTrack, duration: duration, style: edit.zoom)
        update { edit in
            let manual = edit.zoomSegments.filter { !$0.isAutomatic }
            let free = suggested.filter { auto in
                !manual.contains { $0.start < auto.end && auto.start < $0.end }
            }
            edit.zoomSegments = (manual + free).sorted { $0.start < $1.start }
        }
        selectedZoomID = nil
        showToast(suggested.isEmpty ? "没有找到点击" : "已根据 \(cursorTrack.clicks.count) 次点击生成缩放")
    }

    func removeAllZooms() {
        update { $0.zoomSegments.removeAll() }
        selectedZoomID = nil
    }

    /// Converts a click on the preview (in canvas pixels, origin bottom-left) into a focus
    /// point and assigns it to the selected zoom.
    func setFocus(fromCanvasPoint point: CGPoint) {
        let frame = renderer.screenFrame(outputSize: Self.previewSize)
        let viewport = renderer.cameraState(at: currentTime).viewport
        let normalized = NormalizedPoint(
            x: min(max(viewport.minX + (point.x - frame.minX) / frame.width * viewport.width, 0), 1),
            y: min(max(viewport.minY + (point.y - frame.minY) / frame.height * viewport.height, 0), 1)
        )
        updateSelectedZoom {
            $0.focusMode = .manual
            $0.manualFocus = normalized
        }
        isPickingFocus = false
    }

    // MARK: - Captions

    func transcribe() {
        guard !isTranscribing else { return }
        let source: URL
        if let camera = manifest.camera, camera.hasAudio {
            source = package.appendingPathComponent(camera.file)
        } else if manifest.screen.hasAudio {
            source = package.appendingPathComponent(manifest.screen.file)
        } else {
            showToast("这段录制没有声音，可以先补录讲解")
            return
        }
        let offset = manifest.camera.flatMap { $0.hasAudio ? $0.offset : nil } ?? 0
        let language = edit.captionStyle.language
        let vocabulary = captionVocabulary
            .components(separatedBy: CharacterSet(charactersIn: ",，、;；\n"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        isTranscribing = true
        transcriptionProgress = 0
        inspectorTab = .captions
        let wantsWhisper = captionEngine == .whisper
        let whisperReady = WhisperModelStore.isInstalled
        Task {
            defer { isTranscribing = false }
            let reportProgress: @Sendable (Double) -> Void = { [weak self] value in
                Task { @MainActor in self?.transcriptionProgress = value }
            }
            do {
                var result: [SubtitleSegment]?
                if wantsWhisper && whisperReady {
                    do {
                        result = try await SubtitleGenerator.transcribe(
                            for: source, engine: .whisper, language: language, vocabulary: vocabulary, progress: reportProgress
                        )
                    } catch RecordingError.subtitleEmpty {
                        throw RecordingError.subtitleEmpty
                    } catch is CancellationError {
                        return
                    } catch {
                        showToast("Whisper 识别失败，改用系统识别")
                        transcriptionProgress = 0
                    }
                } else if wantsWhisper {
                    showToast("Whisper 模型还没下载，本次先用系统识别")
                }
                if result == nil {
                    guard await Self.ensureSpeechPermission() else {
                        errorMessage = "需要在「系统设置 → 隐私与安全性 → 语音识别」中允许 Demo Studio。"
                        return
                    }
                    result = try await SubtitleGenerator.transcribe(
                        for: source, engine: .apple, language: language, vocabulary: vocabulary, progress: reportProgress
                    )
                }
                let cues = result ?? []
                update { edit in
                    edit.captions = cues.map {
                        SubtitleSegment(start: $0.start + offset, end: $0.end + offset, text: $0.text)
                    }
                }
                showToast(cues.isEmpty ? "没有识别到语音" : "已生成 \(cues.count) 条字幕")
            } catch RecordingError.subtitleEmpty {
                showToast("没有识别到语音，可以在时间线上手动添加字幕")
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    private static func ensureSpeechPermission() async -> Bool {
        switch SpeechPermission.status {
        case .granted: return true
        case .undetermined: return await SpeechPermission.request()
        case .denied: return false
        }
    }

    func updateCaption(_ index: Int, _ change: (inout SubtitleSegment) -> Void) {
        update { edit in
            guard edit.captions.indices.contains(index) else { return }
            change(&edit.captions[index])
        }
    }

    /// Replaces `find` in every caption (letters matched without case) and returns how many
    /// captions changed, as one undoable edit.
    @discardableResult
    func replaceInCaptions(_ find: String, with replacement: String) -> Int {
        guard !find.isEmpty else { return 0 }
        let changed = edit.captions.filter { $0.text.range(of: find, options: .caseInsensitive) != nil }.count
        guard changed > 0 else {
            showToast("字幕里没有「\(find)」")
            return 0
        }
        update { edit in
            for index in edit.captions.indices {
                edit.captions[index].text = edit.captions[index].text
                    .replacingOccurrences(of: find, with: replacement, options: .caseInsensitive)
            }
        }
        showToast("已替换 \(changed) 条字幕")
        return changed
    }

    func addCaption() {
        let start = currentTime
        let end = min(duration, start + 2.5)
        update { edit in
            edit.captions.append(SubtitleSegment(start: start, end: end, text: "新字幕"))
            edit.captions.sort { $0.start < $1.start }
        }
        selectedCaptionID = edit.captions.firstIndex { $0.start == start }
        inspectorTab = .captions
    }

    // MARK: - Background image

    func chooseBackgroundImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic, .tiff]
        panel.allowsMultipleSelection = false
        panel.message = "选择背景图片"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let relative = try ProjectStore.importAsset(url, into: package)
            update { edit in
                edit.background.kind = .image
                edit.background.imageFile = relative
            }
        } catch {
            errorMessage = "无法导入图片：\(error.localizedDescription)"
        }
    }

    // MARK: - Narration

    func startNarration() {
        guard narrationState == .idle else { return }
        Task {
            guard await Self.ensure(camera: true), await Self.ensure(camera: false) else {
                errorMessage = "补录讲解需要摄像头和麦克风权限。"
                return
            }
            pause()
            let recorder = CameraNarrationRecorder()
            do {
                try await recorder.start()
            } catch {
                errorMessage = error.localizedDescription
                return
            }
            narrationRecorder = recorder
            narrationStart = currentTime < trimEnd - 0.5 ? currentTime : trimStart
            narrationState = .recording
            seek(to: narrationStart)
            player.isMuted = true
            isPlaying = true
            player.play()
        }
    }

    func stopNarration() {
        guard narrationState == .recording, let recorder = narrationRecorder else { return }
        narrationState = .saving
        player.pause()
        player.isMuted = false
        isPlaying = false
        Task {
            defer {
                recorder.stopSession()
                narrationRecorder = nil
                narrationState = .idle
            }
            do {
                let url = try await recorder.stop()
                let name = "narration-\(UUID().uuidString.prefix(6)).mov"
                let destination = package.appendingPathComponent(name)
                try FileManager.default.moveItem(at: url, to: destination)
                if let old = manifest.camera {
                    try? FileManager.default.removeItem(at: package.appendingPathComponent(old.file))
                }
                manifest.camera = CameraAsset(file: name, offset: narrationStart, hasAudio: true)
                update { $0.camera.isVisible = true }
                flushSave()
                await loadComposition(seekTo: narrationStart)
                showToast("讲解已加入成片")
                if edit.captions.isEmpty { transcribe() }
            } catch {
                errorMessage = "保存讲解失败：\(error.localizedDescription)"
            }
        }
    }

    func removeCamera() {
        guard let camera = manifest.camera else { return }
        try? FileManager.default.removeItem(at: package.appendingPathComponent(camera.file))
        manifest.camera = nil
        flushSave()
        Task { await loadComposition(seekTo: currentTime) }
    }

    private static func ensure(camera: Bool) async -> Bool {
        if camera {
            switch CameraPermission.status {
            case .granted: return true
            case .undetermined: return await CameraPermission.request()
            case .denied: return false
            }
        }
        switch MicrophonePermission.status {
        case .granted: return true
        case .undetermined: return await MicrophonePermission.request()
        case .denied: return false
        }
    }

    // MARK: - Export

    var defaultExportURL: URL {
        ProjectStore.exportsURL.appendingPathComponent(projectName).appendingPathExtension("mp4")
    }

    func export(to url: URL) {
        guard exporter == nil else { return }
        flushSave()
        pause()
        let exporter = ProjectExporter()
        self.exporter = exporter
        exportState = .running(0)
        let manifest = self.manifest
        let track = cursorTrack
        let options = exportOptions
        let package = self.package
        Task {
            do {
                try await exporter.export(
                    package: package,
                    manifest: manifest,
                    cursorTrack: track,
                    options: options,
                    to: url
                ) { [weak self] progress in
                    guard let self, case .running = self.exportState else { return }
                    self.exportState = .running(progress)
                }
                exportState = .finished(url)
            } catch ExportError.cancelled {
                exportState = .idle
            } catch {
                exportState = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
            self.exporter = nil
        }
    }

    func cancelExport() {
        exporter?.cancel()
    }
}
