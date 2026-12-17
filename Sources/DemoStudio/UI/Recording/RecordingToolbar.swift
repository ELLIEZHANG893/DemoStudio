import AppKit
import SwiftUI

/// The floating control bar: pick what to record, the camera and the audio, then hit record.
/// While recording it shrinks to a timer pill. It never appears in the recording itself.
final class RecordingToolbarPanel: NSPanel {
    private let hosting: NSHostingView<AnyView>

    @MainActor
    init(model: RecorderModel) {
        hosting = NSHostingView(rootView: AnyView(RecordingToolbarView(model: model)))
        super.init(
            contentRect: CGRect(x: 0, y: 0, width: 640, height: 80),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        appearance = NSAppearance(named: .darkAqua)
        hasShadow = true
        level = .statusBar
        sharingType = .none
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hosting.sizingOptions = [.intrinsicContentSize]
        contentView = hosting
    }

    override var canBecomeKey: Bool { true }

    /// Bottom-centre of `screen`, like a dock for recording.
    @MainActor
    func present(on screen: NSScreen?) {
        guard let screen = screen ?? NSScreen.main else { return }
        let size = hosting.fittingSize
        let visible = screen.visibleFrame
        let origin = CGPoint(x: (visible.midX - size.width / 2).rounded(), y: visible.minY + 28)
        setFrame(CGRect(origin: origin, size: size), display: true)
        orderFrontRegardless()
        // Recompute once SwiftUI has settled on its size for the new content.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let settled = self.hosting.fittingSize
            if settled != self.frame.size {
                let x = (visible.midX - settled.width / 2).rounded()
                self.setFrame(CGRect(x: x, y: visible.minY + 28, width: settled.width, height: settled.height), display: true)
            }
        }
    }
}

struct RecordingToolbarView: View {
    @ObservedObject var model: RecorderModel
    @State private var showsSettings = false

    var body: some View {
        Group {
            switch model.phase {
            case .recording, .stopping:
                recordingPill
            default:
                setupBar
            }
        }
        .environment(\.colorScheme, .dark)
    }

    // MARK: - Setup

    private var setupBar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                ToolbarIconButton(icon: "xmark", help: "关闭 (Esc)") { model.hideToolbar() }
                    .keyboardShortcut(.cancelAction)

                divider

                displayButton
                modeButton(.window) { model.pickWindow() }
                modeButton(.region) { model.pickRegion() }

                divider

                cameraMenu
                microphoneMenu
                ToolbarToggle(
                    isOn: model.capturesSystemAudio,
                    onIcon: "speaker.wave.2.fill",
                    offIcon: "speaker.slash.fill",
                    title: "系统声音"
                ) { model.capturesSystemAudio.toggle() }

                divider

                ToolbarIconButton(icon: "gearshape", help: "录制设置") { showsSettings.toggle() }
                    .popover(isPresented: $showsSettings, arrowEdge: .top) {
                        RecordingSettingsPopover(model: model)
                    }

                Button(action: model.toggleRecording) {
                    HStack(spacing: 7) {
                        Circle().fill(.red).frame(width: 11, height: 11)
                        Text("开始录制").font(.system(size: 13, weight: .semibold))
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 38)
                    .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
                    .contentShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.defaultAction)
                .help("开始录制 (⌘⇧2)")
            }
            Text(model.targetSummary)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.55))
                .lineLimit(1)
                .frame(maxWidth: 520)
        }
        .padding(.horizontal, 10)
        .padding(.top, 9)
        .padding(.bottom, 7)
        .background(barBackground)
        .fixedSize()
    }

    @ViewBuilder
    private var displayButton: some View {
        if model.displays.count > 1 {
            Menu {
                ForEach(model.displays) { display in
                    Button(display.name) { model.chooseDisplay(CGDirectDisplayID(display.id)) }
                }
            } label: {
                ModeLabel(mode: .display, isSelected: model.mode == .display)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        } else {
            modeButton(.display) { model.chooseDisplay() }
        }
    }

    private func modeButton(_ mode: CaptureMode, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ModeLabel(mode: mode, isSelected: model.mode == mode)
        }
        .buttonStyle(.plain)
        .help(mode == .display ? "录制整个屏幕" : mode == .window ? "选择一个窗口" : "框选一块区域")
    }

    private var cameraMenu: some View {
        Menu {
            Button {
                model.cameraID = nil
            } label: {
                if model.cameraID == nil { Label("不使用摄像头", systemImage: "checkmark") } else { Text("不使用摄像头") }
            }
            if !model.cameras.isEmpty { Divider() }
            ForEach(model.cameras) { camera in
                Button {
                    model.cameraID = camera.id
                } label: {
                    if model.cameraID == camera.id { Label(camera.name, systemImage: "checkmark") } else { Text(camera.name) }
                }
            }
            if model.cameraID != nil {
                Divider()
                Section("形状") {
                    ForEach(OverlayShape.allCases) { shape in
                        Button {
                            model.setCameraShape(shape)
                        } label: {
                            if model.cameraShape == shape {
                                Label(shape.displayName, systemImage: "checkmark")
                            } else {
                                Text(shape.displayName)
                            }
                        }
                    }
                }
                Section("画面大小（也可在画面上滚动或双指缩放）") {
                    ForEach(RecorderModel.cameraSizePresets, id: \.size) { preset in
                        Button {
                            model.setCameraPreviewSize(preset.size)
                        } label: {
                            if let current = model.cameraPreviewSize, abs(current - preset.size) < 1 {
                                Label(preset.name, systemImage: "checkmark")
                            } else {
                                Text(preset.name)
                            }
                        }
                    }
                }
            }
        } label: {
            DeviceLabel(
                icon: model.cameraID == nil ? "video.slash.fill" : "video.fill",
                title: model.cameras.first { $0.id == model.cameraID }?.name ?? "无摄像头",
                isOn: model.cameraID != nil
            )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("摄像头")
    }

    private var microphoneMenu: some View {
        Menu {
            Button {
                model.microphoneID = nil
            } label: {
                if model.microphoneID == nil { Label("不使用麦克风", systemImage: "checkmark") } else { Text("不使用麦克风") }
            }
            if !model.microphones.isEmpty { Divider() }
            ForEach(model.microphones) { mic in
                Button {
                    model.microphoneID = mic.id
                } label: {
                    if model.microphoneID == mic.id { Label(mic.name, systemImage: "checkmark") } else { Text(mic.name) }
                }
            }
        } label: {
            DeviceLabel(
                icon: model.microphoneID == nil ? "mic.slash.fill" : "mic.fill",
                title: model.microphones.first { $0.id == model.microphoneID }?.name ?? "无麦克风",
                isOn: model.microphoneID != nil
            )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("麦克风")
    }

    // MARK: - Recording

    private var recordingPill: some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                RecordingDot()
                Text(model.phase == .stopping ? "正在保存…" : model.elapsedText)
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .frame(minWidth: 52, alignment: .leading)
            }
            .padding(.leading, 6)

            Button(action: model.stopRecording) {
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2.5).fill(.white).frame(width: 10, height: 10)
                    Text("完成").font(.system(size: 13, weight: .semibold))
                }
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(Color.red.opacity(0.9), in: RoundedRectangle(cornerRadius: 9))
                .contentShape(RoundedRectangle(cornerRadius: 9))
            }
            .buttonStyle(.plain)
            .help("停止并进入编辑 (⌘⇧2)")
            .disabled(model.phase == .stopping)

            ToolbarIconButton(icon: "arrow.counterclockwise", help: "放弃并重新录制") {
                model.restartRecording()
            }
            .disabled(model.phase == .stopping)
            ToolbarIconButton(icon: "trash", help: "放弃这次录制") {
                model.cancelRecording()
            }
            .disabled(model.phase == .stopping)
        }
        .padding(7)
        .background(barBackground)
        .fixedSize()
    }

    // MARK: - Pieces

    private var divider: some View {
        Rectangle().fill(.white.opacity(0.14)).frame(width: 1, height: 30).padding(.horizontal, 3)
    }

    private var barBackground: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(.ultraThickMaterial)
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.black.opacity(0.35))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(.white.opacity(0.12))
            )
    }
}

private struct ModeLabel: View {
    let mode: CaptureMode
    let isSelected: Bool

    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: mode.icon).font(.system(size: 15, weight: .medium))
            Text(mode.title).font(.system(size: 10.5, weight: .medium))
        }
        .foregroundStyle(isSelected ? Color.white : Color.white.opacity(0.62))
        .frame(width: 52, height: 44)
        .background(isSelected ? Color.white.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
        .contentShape(RoundedRectangle(cornerRadius: 10))
    }
}

private struct DeviceLabel: View {
    let icon: String
    let title: String
    let isOn: Bool

    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: icon).font(.system(size: 14, weight: .medium))
            Text(title)
                .font(.system(size: 10.5, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 76)
        }
        .foregroundStyle(isOn ? Color.white : Color.white.opacity(0.45))
        .frame(minWidth: 56)
        .frame(height: 44)
        .padding(.horizontal, 4)
        .contentShape(Rectangle())
    }
}

private struct ToolbarToggle: View {
    let isOn: Bool
    let onIcon: String
    let offIcon: String
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            DeviceLabel(icon: isOn ? onIcon : offIcon, title: title, isOn: isOn)
        }
        .buttonStyle(.plain)
        .help(isOn ? "录制系统声音：开" : "录制系统声音：关")
    }
}

struct ToolbarIconButton: View {
    let icon: String
    let help: String
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .frame(width: 32, height: 32)
                .background(isHovering ? Color.white.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

private struct RecordingDot: View {
    @State private var isDim = false

    var body: some View {
        Circle()
            .fill(Color.red)
            .frame(width: 10, height: 10)
            .opacity(isDim ? 0.35 : 1)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.8).repeatForever()) { isDim = true }
            }
    }
}

struct RecordingSettingsPopover: View {
    @ObservedObject var model: RecorderModel

    var body: some View {
        Form {
            Picker("分辨率", selection: $model.resolution) {
                ForEach(ResolutionPreset.allCases) { Text($0.displayName).tag($0) }
            }
            Picker("帧率", selection: $model.frameRate) {
                ForEach(FrameRatePreset.allCases) { Text($0.displayName).tag($0) }
            }
            Picker("倒计时", selection: $model.countdownSeconds) {
                Text("关闭").tag(0)
                Text("3 秒").tag(3)
                Text("5 秒").tag(5)
            }
            Picker("光标", selection: $model.cursorMode) {
                ForEach(CursorCaptureMode.allCases) { Text($0.title).tag($0) }
            }
            Section {
                Picker("形状", selection: Binding(
                    get: { model.cameraShape },
                    set: { model.setCameraShape($0) }
                )) {
                    ForEach(OverlayShape.allCases) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.segmented)
                LabeledContent("大小") {
                    HStack(spacing: 8) {
                        Slider(
                            value: Binding(
                                get: { model.effectiveCameraSize },
                                set: { model.setCameraPreviewSize($0.rounded()) }
                            ),
                            in: CameraOverlaySettings.minimumSize...CameraOverlaySettings.maximumSize
                        )
                        Text("\(Int(model.effectiveCameraSize)) pt")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 48, alignment: .trailing)
                    }
                }
            } header: {
                Text("摄像头")
            } footer: {
                if model.cameraID == nil {
                    Text("开启摄像头后生效").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            Toggle("根据点击自动添加缩放", isOn: $model.autoZoom)
            Toggle("录完自动识别字幕", isOn: $model.autoCaptions)
            LabeledContent("快捷键") {
                Text("⌘⇧2 开始 / 停止").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 330)
        .environment(\.colorScheme, .dark)
    }
}
