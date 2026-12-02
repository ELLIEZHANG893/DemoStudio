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
        case .camera: return "video"
        case .zoom: return "plus.magnifyingglass"
        case .audio: return "waveform"
        case .subtitles: return "captions.bubble"
        }
    }

    private func stepLabel(_ step: SetupStep) -> String {
        switch step {
        case .scope: return "画面"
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
            if let url = viewModel.lastCaptionedVideoURL ?? viewModel.lastRecordingURL {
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
            }

            if let regionName = viewModel.regionDisplayName {
                HStack(spacing: 8) {
                    Image(systemName: "crop")
                        .foregroundStyle(.secondary)
                    Text(regionName)
                        .font(.caption)
                        .monospacedDigit()
                    Spacer()
                    Button("重新选择") { viewModel.selectRegion() }
                        .buttonStyle(.link)
                        .font(.caption)
                }
            }
        } else {
            Text("你想录下哪一部分？")
                .font(.callout)
                .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                scopeOption(title: "整个屏幕", detail: "完整展示操作过程", icon: "display") {
                    viewModel.useFullScreen()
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
            Text("点一下推近到那里，再点一下回到全屏；不需要额外授权")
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

            Text("放大期间按住拖动，镜头会跟着走。双击算一次操作，不会一推一退。放大效果直接写进视频，录完不能再关掉。")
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
        .disabled(viewModel.isGeneratingSubtitles)

        Text("根据解说人声识别字幕，导出 SRT，并烧录成带字幕视频。请打开麦克风、吐字清楚。请播放带「-字幕」后缀的文件（有字幕且保留原声音）。")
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
                summaryRow("画中画", viewModel.cameraSummary)
                summaryRow("放大", viewModel.zoomSummary)
                summaryRow("音频", viewModel.audioSummary)
                summaryRow("字幕", viewModel.subtitleSummary)
            }

            recordControl

            if viewModel.isGeneratingSubtitles || viewModel.lastRecordingURL != nil {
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
        Text("AI 字幕")
            .font(.headline)

        if viewModel.isGeneratingSubtitles {
            ProgressView(value: viewModel.subtitleProgress)
            Text(viewModel.subtitleStatusText ?? "处理中…")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Button {
                viewModel.generateSubtitlesForLastRecording()
            } label: {
                Label("生成字幕", systemImage: "sparkles")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(viewModel.phase != .idle)

            if let status = viewModel.subtitleStatusText {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if viewModel.lastSubtitleURL != nil {
                HStack(spacing: 12) {
                    Button("显示 SRT") { viewModel.revealLastSubtitles() }
                        .buttonStyle(.link)
                        .font(.caption)
                    if viewModel.lastCaptionedVideoURL != nil {
                        Button("显示带字幕视频") { viewModel.revealLastRecording() }
                            .buttonStyle(.link)
                            .font(.caption)
                    }
                }
            }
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
        case region
    }

    private var scopeBinding: Binding<RecordingScope> {
        Binding(
            get: { viewModel.regionDisplayName == nil ? .fullScreen : .region },
            set: { scope in
                switch scope {
                case .fullScreen: viewModel.useFullScreen()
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
