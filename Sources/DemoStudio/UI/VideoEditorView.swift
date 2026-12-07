import AVFoundation
import AVKit
import SwiftUI

struct VideoEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var viewModel: VideoEditorViewModel

    init(recordingURL: URL, autoTranscribe: Bool) {
        _viewModel = StateObject(wrappedValue: VideoEditorViewModel(
            sourceURL: recordingURL,
            autoTranscribe: autoTranscribe
        ))
    }

    var body: some View {
        VStack(spacing: 14) {
            header
            HStack(alignment: .top, spacing: 16) {
                VStack(spacing: 12) {
                    ZStack(alignment: .bottom) {
                        VideoPlayer(player: viewModel.player)
                            .background(.black)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                        if let subtitle = viewModel.previewSubtitle {
                            Text(subtitle.text)
                                .font(.system(size: 19, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 8))
                                .padding(.bottom, 48)
                                .allowsHitTesting(false)
                        }
                        if viewModel.isRecordingNarration,
                           let recorder = viewModel.activeNarrationRecorder {
                            CameraPreviewView(session: recorder.session)
                                .frame(width: 190, height: 118)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                                .overlay(RoundedRectangle(cornerRadius: 10).stroke(.white, lineWidth: 2))
                                .padding(14)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        }
                    }
                    .frame(height: 430)
                    trimControls
                    narrationControls
                }
                .frame(maxWidth: .infinity)

                subtitlePanel
                    .frame(width: 375)
            }
            footer
        }
        .padding(20)
        .frame(width: 1180, height: 760)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { viewModel.prepare() }
        .onDisappear { viewModel.stopObservingPlayback() }
        .alert("操作失败", isPresented: errorPresented) {
            Button("好") { viewModel.errorMessage = nil }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text("编辑录屏").font(.title2.weight(.semibold))
                Text(viewModel.sourceURL.lastPathComponent)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button("完成") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
    }

    private var trimControls: some View {
        VStack(spacing: 6) {
            HStack {
                Label("裁剪片段", systemImage: "scissors")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Text("\(time(viewModel.trimStart)) — \(time(viewModel.trimEnd)) / \(time(viewModel.duration))")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Text("起点").font(.caption).foregroundStyle(.secondary)
                Slider(value: startBinding, in: 0...max(viewModel.duration, 0.1))
                Text("终点").font(.caption).foregroundStyle(.secondary)
                Slider(value: endBinding, in: 0...max(viewModel.duration, 0.1))
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
    }

    private var narrationControls: some View {
        HStack(spacing: 10) {
            if viewModel.isRecordingNarration {
                Button(role: .destructive) { viewModel.stopNarration() } label: {
                    Label(viewModel.isSavingNarration ? "正在保存…" : "停止画中画讲解", systemImage: "stop.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(viewModel.isSavingNarration)
            } else {
                Button { viewModel.startNarration() } label: {
                    Label("录制画中画讲解", systemImage: "person.crop.rectangle")
                }
                .buttonStyle(.borderedProminent)
            }
            Text("从头播放录屏并讲解；结束后会把摄像头和声音叠加到成片。")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var subtitlePanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("字幕", systemImage: "captions.bubble")
                    .font(.headline)
                Spacer()
                Picker("语言", selection: $viewModel.subtitleLanguage) {
                    ForEach(SubtitleLanguage.allCases) { language in
                        Text(language.title).tag(language)
                    }
                }
                .labelsHidden()
                .frame(width: 100)
            }
            HStack {
                Button {
                    viewModel.transcribe()
                } label: {
                    if viewModel.isTranscribing {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("重新识别", systemImage: "waveform")
                    }
                }
                .disabled(viewModel.isTranscribing)
                Spacer()
                Toggle("导出时烧录", isOn: $viewModel.burnsSubtitles)
                    .toggleStyle(.checkbox)
                    .font(.caption)
            }
            Text("点字幕旁的定位按钮可跳到对应时间，直接修改文字与起止时间。")
                .font(.caption2).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if viewModel.segments.isEmpty {
                ContentUnavailableView(
                    viewModel.isTranscribing ? "正在生成字幕" : "还没有字幕",
                    systemImage: "text.bubble",
                    description: Text("支持中文与英文识别。识别完成后可逐条编辑。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(viewModel.segments.indices, id: \.self) { index in
                            subtitleRow(at: index)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .padding(14)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 12))
    }

    private func subtitleRow(at index: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("字幕 \(index + 1)")
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                Spacer()
                Button("定位") { viewModel.seek(to: viewModel.segments[index].start) }
                    .buttonStyle(.link).font(.caption)
            }
            TextField("字幕文字", text: segmentBinding(index, \.text), axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...3)
            HStack(spacing: 8) {
                timeField("开始", binding: segmentBinding(index, \.start))
                timeField("结束", binding: segmentBinding(index, \.end))
            }
        }
        .padding(9)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
    }

    private func timeField(_ title: String, binding: Binding<Double>) -> some View {
        HStack(spacing: 4) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            TextField("0.0", value: binding, format: .number.precision(.fractionLength(1)))
                .textFieldStyle(.roundedBorder)
                .frame(width: 66)
        }
    }

    private var footer: some View {
        HStack {
            if let status = viewModel.status {
                Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button("导出 SRT") { viewModel.exportSRT() }
                .disabled(viewModel.segments.isEmpty || viewModel.isExporting)
            Button {
                viewModel.export()
            } label: {
                if viewModel.isExporting {
                    ProgressView().controlSize(.small).padding(.horizontal, 10)
                } else {
                    Label("导出 MP4", systemImage: "square.and.arrow.down")
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(viewModel.isExporting || viewModel.isRecordingNarration || viewModel.isSavingNarration)
        }
        .frame(height: 30)
    }

    private var startBinding: Binding<Double> {
        Binding(
            get: { viewModel.trimStart },
            set: { viewModel.trimStart = min($0, max(0, viewModel.trimEnd - 0.1)) }
        )
    }

    private var endBinding: Binding<Double> {
        Binding(
            get: { viewModel.trimEnd },
            set: { viewModel.trimEnd = max($0, min(viewModel.duration, viewModel.trimStart + 0.1)) }
        )
    }

    private func segmentBinding<Value>(_ index: Int, _ keyPath: WritableKeyPath<SubtitleSegment, Value>) -> Binding<Value> {
        Binding(
            get: { viewModel.segments[index][keyPath: keyPath] },
            set: { viewModel.segments[index][keyPath: keyPath] = $0 }
        )
    }

    private var errorPresented: Binding<Bool> {
        Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.errorMessage = nil } }
        )
    }

    private func time(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

private struct CameraPreviewView: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> CameraPreviewHost {
        CameraPreviewHost(session: session)
    }

    func updateNSView(_ nsView: CameraPreviewHost, context: Context) {}
}

private final class CameraPreviewHost: NSView {
    private let previewLayer: AVCaptureVideoPreviewLayer

    init(session: AVCaptureSession) {
        previewLayer = AVCaptureVideoPreviewLayer(session: session)
        super.init(frame: .zero)
        wantsLayer = true
        previewLayer.videoGravity = .resizeAspectFill
        layer?.addSublayer(previewLayer)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        previewLayer.frame = bounds
    }
}
