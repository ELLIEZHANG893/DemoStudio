import AppKit
import Combine
import SwiftUI

struct RecorderView: View {
    @ObservedObject var viewModel: RecorderViewModel

    var body: some View {
        VStack(spacing: 18) {
            header

            if !viewModel.isPermissionGranted {
                permissionCard
            }

            if !viewModel.hasChosenScope {
                scopeChooserCard
            } else {
                scopeCard
                cameraCard
                audioCard
                recordControl
            }

            if viewModel.lastRecordingURL != nil {
                subtitleCard
            }

            footer
        }
        .padding(24)
        .frame(width: 400)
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

    // MARK: - Sections

    private var header: some View {
        VStack(spacing: 4) {
            Text("Demo Studio")
                .font(.system(size: 22, weight: .semibold))
            Text(
                viewModel.hasChosenScope
                    ? "全屏或区域录制，含麦克风与系统音频，导出 MP4"
                    : "先选择录制范围，再配置画中画与音频"
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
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

    /// Step 1 only: the camera bubble is positioned inside this area, so nothing else unlocks
    /// until the user picks full screen or finishes a region drag.
    private var scopeChooserCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            stepLabel(1, title: "选择录制范围")

            Text("画中画会放在这个范围里，所以需要先定下来。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                viewModel.useFullScreen()
            } label: {
                Label("全屏", systemImage: "rectangle.dashed")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)

            Button {
                viewModel.selectRegion()
            } label: {
                Label("自定义区域…", systemImage: "crop")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }

    private var scopeCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            stepLabel(1, title: "录制范围")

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
        }
        .pickerStyle(.segmented)
        .disabled(viewModel.phase != .idle)
        .padding(14)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }

    private var cameraCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            stepLabel(2, title: "摄像头画中画")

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
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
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

            lookSlider(
                title: "美颜",
                value: $viewModel.overlay.beautyAmount
            )
            lookSlider(
                title: "打光",
                value: $viewModel.overlay.lightingAmount
            )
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

    private var audioCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            stepLabel(3, title: "音频")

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
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        .disabled(viewModel.phase != .idle)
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

    private var subtitleCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("AI 字幕", systemImage: "captions.bubble")
                .font(.headline)

            Text("根据录像里的人声自动生成字幕，导出 SRT，并烧录到新的视频文件。")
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

            if viewModel.isGeneratingSubtitles {
                ProgressView(value: viewModel.subtitleProgress)
                Text(viewModel.subtitleStatusText ?? "处理中…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Button {
                    viewModel.generateSubtitlesForLastRecording()
                } label: {
                    Label("生成字幕", systemImage: "sparkles")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(viewModel.phase != .idle)

                if let status = viewModel.subtitleStatusText {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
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
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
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
                Text("保存到 \(viewModel.recordingsDirectory.path)")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func stepLabel(_ number: Int, title: String) -> some View {
        HStack(spacing: 8) {
            Text("\(number)")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(Color.accentColor, in: Circle())
            Text(title)
                .font(.headline)
        }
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
