import AppKit
import Combine
import SwiftUI

struct RecorderView: View {
    @ObservedObject var viewModel: RecorderViewModel

    var body: some View {
        VStack(spacing: 20) {
            header

            if !viewModel.isPermissionGranted {
                permissionCard
            }

            switch viewModel.screen {
            case .setup(let step):
                stepIndicator(current: step)
                stepCard(step)
                navigation(for: step)
            case .ready:
                readyPanel
            }

            footer
        }
        .padding(24)
        .frame(width: 480)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { viewModel.refreshPermission() }
        .onReceive(NotificationCenter.default.publisher(
            for: NSApplication.didBecomeActiveNotification
        )) { _ in
            viewModel.refreshPermission()
        }
        .alert("录制出错", isPresented: isShowingError) {
            Button("好") { viewModel.errorMessage = nil }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
        .sheet(isPresented: $viewModel.isWindowPickerPresented) {
            windowPicker
        }
        .sheet(isPresented: $viewModel.isEditorPresented) {
            if let recordingURL = viewModel.lastRecordingURL {
                VideoEditorView(
                    recordingURL: recordingURL,
                    autoTranscribe: viewModel.autoGenerateSubtitles
                        && (viewModel.audio.captureMicrophone || viewModel.audio.captureSystemAudio)
                )
            }
        }
    }

    // MARK: - Chrome

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "record.circle")
                .font(.system(size: 25, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 46, height: 46)
                .background(Color.indigo.gradient, in: RoundedRectangle(cornerRadius: 14))
            VStack(alignment: .leading, spacing: 5) {
                Text(viewModel.phase == .recording ? "录制进行中" : "准备好，开始创作")
                    .font(.system(size: 20, weight: .semibold))
                Text("选择画面，带上你的声音。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private var permissionCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("需要屏幕录制权限", systemImage: "lock.shield")
                .font(.headline)

            Text("授权后需要重新启动 Demo Studio 才会生效，这是 macOS 的限制。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Button("请求授权") { viewModel.requestPermission() }
                    .buttonStyle(.borderedProminent)
                Button("打开系统设置") { viewModel.openSystemSettings() }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }

    /// Named tabs keep configuration discoverable without a numbered wizard.
    private func stepIndicator(current: SetupStep) -> some View {
        HStack(spacing: 4) {
            ForEach(SetupStep.allCases) { step in
                Button { viewModel.jump(to: step) } label: {
                    VStack(spacing: 6) {
                        Image(systemName: stepIcon(step))
                            .font(.system(size: 15, weight: .medium))
                        Text(stepLabel(step)).font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(step == current ? Color.indigo : Color.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(step == current ? Color.indigo.opacity(0.10) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 10))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!viewModel.canJump(to: step))
                .accessibilityLabel(step.title)
            }
        }
        .padding(4)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 14))
    }

    private func stepIcon(_ step: SetupStep) -> String {
        switch step {
        case .scope: return "rectangle.dashed"
        case .background: return "photo"
        case .camera: return "video"
        case .zoom: return "plus.magnifyingglass"
        case .audio: return "waveform"
        case .subtitles: return "captions.bubble"
        }
    }

    private func stepLabel(_ step: SetupStep) -> String {
        switch step {
        case .scope: return "画面"
        case .background: return "背景"
        case .camera: return "摄像头"
        case .zoom: return "缩放"
        case .audio: return "声音"
        case .subtitles: return "字幕"
        }
    }

    private func navigation(for step: SetupStep) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                if !step.isFirst {
                    Button {
                        viewModel.goToPreviousStep()
                    } label: {
                        Text("上一步")
                            .padding(.vertical, 6)
                            .padding(.horizontal, 4)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }

                Button {
                    viewModel.goToNextStep()
                } label: {
                    Text(step.isLast ? "完成设置" : "继续设置")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(.indigo)
                .controlSize(.large)
                .disabled(!viewModel.canLeaveCurrentStep)
            }

            if !step.isLast, viewModel.canLeaveCurrentStep {
                Button("使用当前设置，前往录制") { viewModel.finishSetup() }
                    .buttonStyle(.link)
                    .font(.caption)
            }
        }
    }

    private var footer: some View {
        Group {
            if let url = viewModel.lastRecordingURL {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(url.lastPathComponent)
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button("在 Finder 中显示") { viewModel.revealLastRecording() }
                        .buttonStyle(.link)
                        .font(.caption)
                }
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "folder")
                    Text("保存至 DemoStudio")
                    Spacer()
                    Text("MP4 · 本地保存")
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .help(viewModel.recordingsDirectory.path)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Steps

    @ViewBuilder
    private func stepCard(_ step: SetupStep) -> some View {
        card {
            HStack(alignment: .firstTextBaseline) {
                Text(step.title)
                    .font(.headline)
                Spacer()
                Text("录制设置")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
            }

            switch step {
            case .scope: scopeStep
            case .background: backgroundStep
            case .camera: cameraStep
            case .zoom: zoomStep
            case .audio: audioStep
            case .subtitles: subtitleStep
            }
        }
        .disabled(viewModel.phase != .idle)
    }

    /// The camera bubble is positioned inside the recorded area, so this is the one step that has
    /// to be answered before the others make sense.
    @ViewBuilder
    private var scopeStep: some View {
        if viewModel.hasChosenScope {
            Picker("分辨率", selection: $viewModel.settings.resolution) {
                ForEach(ResolutionPreset.allCases) { preset in
                    Text(preset.displayName).tag(preset)
                }
            }

            Picker("帧率", selection: $viewModel.settings.frameRate) {
                ForEach(FrameRatePreset.allCases) { preset in
                    Text(preset.displayName).tag(preset)
                }
            }

            Picker("范围", selection: scopeBinding) {
                Text("全屏").tag(RecordingScope.fullScreen)
                Text("自定义区域").tag(RecordingScope.region)
                Text("应用窗口").tag(RecordingScope.window)
            }

            if let regionName = viewModel.regionDisplayName {
                HStack(spacing: 8) {
                    Image(systemName: viewModel.settings.window == nil ? "crop" : "macwindow")
                        .foregroundStyle(.secondary)
                    Text(regionName)
                        .font(.caption)
                        .monospacedDigit()
                    Spacer()
                    Button("重新选择") {
                        if viewModel.settings.window == nil {
                            viewModel.selectRegion()
                        } else {
                            viewModel.selectWindow()
                        }
                    }
                        .buttonStyle(.link)
                        .font(.caption)
                }
            }
        } else {
            Text("你想录下哪一部分？")
                .font(.callout)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                scopeOption(title: "整个屏幕", detail: "完整展示操作过程", icon: "display") {
                    viewModel.useFullScreen()
                }
                scopeOption(title: "应用窗口", detail: "只录指定页面", icon: "macwindow") {
                    viewModel.selectWindow()
                }
                scopeOption(title: "自定义区域", detail: "只聚焦需要的内容", icon: "viewfinder") {
                    viewModel.selectRegion()
                }
            }
            Text("选择后可调整清晰度、帧率和其他录制选项。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var windowPicker: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("选择要录制的窗口")
                .font(.headline)
            List(viewModel.availableWindows) { window in
                Button {
                    viewModel.useWindow(window)
                    viewModel.isWindowPickerPresented = false
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(window.title).lineLimit(1)
                        Text(window.applicationName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 3)
                }
                .buttonStyle(.plain)
            }
            HStack {
                Spacer()
                Button("取消") { viewModel.isWindowPickerPresented = false }
            }
        }
        .padding(18)
        .frame(width: 430, height: 380)
    }

    private func scopeOption(title: String, detail: String, icon: String,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 27, weight: .light))
                    .foregroundStyle(Color.indigo)
                    .frame(height: 38)
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Color.indigo.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.indigo.opacity(0.16)))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }

    private var backgroundStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("美化录制背景", isOn: $viewModel.background.isEnabled)
                .toggleStyle(.switch)

            if viewModel.background.isEnabled {
                Picker("默认背景", selection: $viewModel.background.preset) {
                    ForEach(BackgroundPreset.allCases) { preset in
                        Text(preset.displayName).tag(preset)
                    }
                }

                if viewModel.background.preset == .custom {
                    HStack(spacing: 8) {
                        Text(viewModel.background.customImagePath.map(URL.init(fileURLWithPath:).lastPathComponent)
                             ?? "尚未选择图片")
                            .font(.caption)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button("选择图片…") { viewModel.chooseCustomBackground() }
                            .buttonStyle(.link)
                    }
                } else {
                    Text("背景会默认套用在录制画布上；选择窗口或区域可减少杂乱桌面入镜。")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("关闭后，录制内容会直接放在深色横屏画布上。")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var cameraStep: some View {
        Toggle(isOn: $viewModel.overlay.isEnabled) {
            Label("启用画中画", systemImage: "person.crop.circle")
        }
        .toggleStyle(.switch)
        .disabled(!viewModel.canConfigureCamera)

        if viewModel.cameraPermission == .denied {
            HStack(spacing: 8) {
                Text("摄像头权限被拒绝")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("打开系统设置") { viewModel.openCameraSystemSettings() }
                    .buttonStyle(.link)
                    .font(.caption)
            }
        }

        if viewModel.overlay.isEnabled {
            Divider()
            cameraControls
        } else {
            Text("开启后可拖动预览定位；停止录制后会自动关闭")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }

    private var cameraControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("大小")
                    .font(.callout)
                Slider(
                    value: $viewModel.overlay.size,
                    in: CameraOverlaySettings.minimumSize...CameraOverlaySettings.maximumSize
                )
                Text("\(Int(viewModel.overlay.size))")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 30, alignment: .trailing)
            }

            VStack(alignment: .leading, spacing: 4) {
                Picker("位置", selection: positionBinding) {
                    ForEach(OverlayPositionPreset.allCases) { preset in
                        Text(preset.displayName).tag(preset)
                    }
                }
                .pickerStyle(.segmented)

                Text("也可以直接拖动屏幕上的画中画，靠近边缘会自动对齐")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            Picker("形状", selection: $viewModel.overlay.shape) {
                ForEach(OverlayShape.allCases) { shape in
                    Text(shape.displayName).tag(shape)
                }
            }
            .pickerStyle(.segmented)

            HStack(spacing: 16) {
                Toggle("白边", isOn: $viewModel.overlay.hasBorder)
                Toggle("阴影", isOn: $viewModel.overlay.hasShadow)
                Toggle("镜像", isOn: $viewModel.overlay.isMirrored)
            }
            .toggleStyle(.checkbox)
            .font(.callout)

            lookSlider(title: "美颜", value: $viewModel.overlay.beautyAmount)
            lookSlider(title: "打光", value: $viewModel.overlay.lightingAmount)
        }
        .disabled(!viewModel.canEditOverlayStyle)
    }

    private func lookSlider(title: String, value: Binding<Double>) -> some View {
        HStack {
            Text(title)
                .font(.callout)
                .frame(width: 36, alignment: .leading)
            Slider(value: value, in: CameraOverlaySettings.lookAmountRange)
            Text("\(Int(value.wrappedValue * 100))%")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 36, alignment: .trailing)
        }
    }

    @ViewBuilder
    private var zoomStep: some View {
        Toggle(isOn: $viewModel.zoom.isEnabled) {
            Label("跟随鼠标点击推近镜头", systemImage: "plus.magnifyingglass")
        }
        .toggleStyle(.switch)

        if viewModel.zoom.isEnabled {
            Divider()
            zoomControls
        } else {
            Text("大多数点击都会自动聚焦，实时预览会显示缩放后的画面")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }

    private var zoomControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            zoomSlider(
                title: "倍数",
                value: $viewModel.zoom.magnification,
                range: ZoomFollowSettings.magnificationRange,
                text: viewModel.zoom.magnificationText
            )
            zoomSlider(
                title: "速度",
                value: $viewModel.zoom.travelDuration,
                range: ZoomFollowSettings.travelRange,
                text: viewModel.zoom.travelDurationText
            )

            Toggle(isOn: $viewModel.zoom.returnsAutomatically) {
                Text("超时也自动回到全屏")
                    .font(.callout)
            }
            .toggleStyle(.checkbox)

            if viewModel.zoom.returnsAutomatically {
                zoomSlider(
                    title: "超时",
                    value: $viewModel.zoom.holdDuration,
                    range: ZoomFollowSettings.holdRange,
                    text: viewModel.zoom.holdDurationText
                )
            }

            Text("每次点击都会更新焦点；一段时间没有新点击时，镜头会平滑回到全屏。录制画面预览会同步显示效果。")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func zoomSlider(
        title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        text: String
    ) -> some View {
        HStack {
            Text(title)
                .font(.callout)
                .frame(width: 36, alignment: .leading)
            Slider(value: value, in: range)
            Text(text)
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 46, alignment: .trailing)
        }
    }

    @ViewBuilder
    private var audioStep: some View {
        Toggle(isOn: $viewModel.audio.captureMicrophone) {
            Label("麦克风", systemImage: "mic.fill")
        }
        .toggleStyle(.switch)

        Toggle(isOn: $viewModel.audio.captureSystemAudio) {
            Label("系统音频", systemImage: "speaker.wave.2.fill")
        }
        .toggleStyle(.switch)

        if viewModel.microphonePermission == .denied, viewModel.audio.captureMicrophone {
            HStack(spacing: 8) {
                Text("麦克风权限被拒绝")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("打开系统设置") { viewModel.openMicrophoneSystemSettings() }
                    .buttonStyle(.link)
                    .font(.caption)
            }
        }

        Text("请确认麦克风已打开；麦克风音量会略高于系统音")
            .font(.caption2)
            .foregroundStyle(.tertiary)
    }

    @ViewBuilder
    private var subtitleStep: some View {
        Toggle(isOn: $viewModel.autoGenerateSubtitles) {
            Label("录完后自动生成", systemImage: "captions.bubble")
        }
        .toggleStyle(.switch)

        Text("停止录制后进入剪辑页，自动识别讲解并生成可修改的时间轴字幕。你可以调整字幕、裁剪片段、补录摄像头讲解，再导出 MP4。")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

        if viewModel.speechPermission == .denied {
            HStack(spacing: 8) {
                Text("语音识别权限被拒绝")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("打开系统设置") { viewModel.openSpeechSystemSettings() }
                    .buttonStyle(.link)
                    .font(.caption)
            }
        }
    }

    // MARK: - Ready to record

    private var readyPanel: some View {
        VStack(spacing: 16) {
            card {
                HStack {
                    Text("当前设置")
                        .font(.headline)
                    Spacer()
                    Button("调整") { viewModel.editSettings() }
                        .buttonStyle(.link)
                        .font(.caption)
                        .disabled(viewModel.phase != .idle)
                }

                summaryRow("范围", viewModel.scopeSummary)
                summaryRow("背景", viewModel.backgroundSummary)
                summaryRow("画中画", viewModel.cameraSummary)
                summaryRow("放大", viewModel.zoomSummary)
                summaryRow("音频", viewModel.audioSummary)
                summaryRow("字幕", viewModel.subtitleSummary)
            }

            recordControl

            if viewModel.lastRecordingURL != nil {
                card { subtitleResults }
            }
        }
    }

    private func summaryRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .leading)
            Text(value)
                .font(.caption)
                .monospacedDigit()
            Spacer(minLength: 0)
        }
    }

    private var recordControl: some View {
        VStack(spacing: 10) {
            Text(viewModel.elapsedText)
                .font(.system(size: 34, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(viewModel.phase == .recording ? .primary : .tertiary)

            Button(action: viewModel.toggleRecording) {
                HStack(spacing: 8) {
                    Image(systemName: buttonIcon)
                    Text(buttonTitle)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .tint(viewModel.phase == .recording ? .red : .accentColor)
            .controlSize(.large)
            .disabled(viewModel.phase.isBusy || !viewModel.isPermissionGranted)
        }
    }

    @ViewBuilder
    private var subtitleResults: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("录制已保存").font(.headline)
                Text(viewModel.lastRecordingURL?.lastPathComponent ?? "MP4")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button {
                viewModel.openEditor()
            } label: {
                Label("打开剪辑与字幕", systemImage: "slider.horizontal.3")
            }
            .buttonStyle(.borderedProminent)
            .disabled(viewModel.phase != .idle)
        }
    }

    // MARK: - Building blocks

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            content()
        }
        .pickerStyle(.segmented)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.primary.opacity(0.06)))
        .shadow(color: .black.opacity(0.035), radius: 10, y: 4)
    }

    // MARK: - Derived state

    private var buttonTitle: String {
        switch viewModel.phase {
        case .idle: return "开始录制"
        case .starting: return "正在启动…"
        case .recording: return "停止录制"
        case .stopping: return "正在保存…"
        }
    }

    private var buttonIcon: String {
        viewModel.phase == .recording ? "stop.fill" : "record.circle"
    }

    private var isShowingError: Binding<Bool> {
        Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.errorMessage = nil } }
        )
    }

    private enum RecordingScope: Hashable {
        case fullScreen
        case window
        case region
    }

    private var scopeBinding: Binding<RecordingScope> {
        Binding(
            get: {
                if viewModel.settings.window != nil { return .window }
                return viewModel.regionDisplayName == nil ? .fullScreen : .region
            },
            set: { scope in
                switch scope {
                case .fullScreen: viewModel.useFullScreen()
                case .window: viewModel.selectWindow()
                case .region: viewModel.selectRegion()
                }
            }
        )
    }

    /// `custom` reports where the bubble is rather than offering a destination, so selecting it
    /// deliberately does nothing.
    private var positionBinding: Binding<OverlayPositionPreset> {
        Binding(
            get: { viewModel.overlayPositionPreset },
            set: { preset in
                if case .corner(let corner) = preset {
                    viewModel.moveOverlay(to: corner)
                }
            }
        )
    }
}
