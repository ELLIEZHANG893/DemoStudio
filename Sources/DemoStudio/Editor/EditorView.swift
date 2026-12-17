@preconcurrency import AVFoundation
import AppKit
import SwiftUI

enum Theme {
    static let window = Color(red: 0.075, green: 0.078, blue: 0.09)
    static let panel = Color(red: 0.105, green: 0.11, blue: 0.125)
    static let raised = Color(red: 0.15, green: 0.155, blue: 0.175)
    static let hairline = Color.white.opacity(0.08)
    static let accent = Color(red: 0.49, green: 0.42, blue: 0.97)
    static let zoom = Color(red: 0.49, green: 0.42, blue: 0.97)
    static let trim = Color(red: 0.98, green: 0.78, blue: 0.32)
    static let caption = Color(red: 0.27, green: 0.72, blue: 0.66)
    static let secondaryText = Color.white.opacity(0.55)
}

struct EditorView: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        VStack(spacing: 0) {
            header
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    PreviewArea(model: model)
                    TransportBar(model: model)
                }
                Rectangle().fill(Theme.hairline).frame(width: 1)
                InspectorView(model: model)
                    .frame(width: 320)
                    .background(Theme.panel)
            }
            Rectangle().fill(Theme.hairline).frame(height: 1)
            TimelineView(model: model)
                .frame(height: 196)
                .background(Theme.panel)
        }
        .background(Theme.window)
        .foregroundStyle(.white)
        .ignoresSafeArea()
        .sheet(isPresented: $model.isExportSheetPresented) {
            ExportSheet(model: model)
        }
        .alert("出错了", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("好") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .overlay(alignment: .top) {
            if let toast = model.toast {
                Text(toast)
                    .font(.system(size: 12.5, weight: .medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.8), in: Capsule())
                    .overlay(Capsule().strokeBorder(.white.opacity(0.1)))
                    .padding(.top, 62)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: model.toast)
    }

    private var header: some View {
        HStack(spacing: 10) {
            // Room for the traffic lights.
            Spacer().frame(width: 70)
            VStack(alignment: .leading, spacing: 1) {
                Text(model.projectName)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text("\(formatTime(model.trimEnd - model.trimStart)) · 16:9 · 自动保存")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondaryText)
            }
            Spacer()
            HeaderIconButton(icon: "arrow.uturn.backward", help: "撤销 ⌘Z", isEnabled: model.canUndo) { model.undo() }
            HeaderIconButton(icon: "arrow.uturn.forward", help: "重做 ⇧⌘Z", isEnabled: model.canRedo) { model.redo() }
            HeaderIconButton(icon: "folder", help: "在 Finder 中显示工程", isEnabled: true) {
                NSWorkspace.shared.activateFileViewerSelecting([model.package])
            }
            Button {
                model.isExportSheetPresented = true
            } label: {
                Label("导出", systemImage: "square.and.arrow.up")
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 14)
                    .frame(height: 30)
                    .background(Theme.accent, in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .help("导出 MP4 (⌘E)")
        }
        .padding(.horizontal, 14)
        .frame(height: 52)
        .background(Theme.panel)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairline).frame(height: 1) }
    }
}

struct HeaderIconButton: View {
    let icon: String
    let help: String
    let isEnabled: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 30, height: 30)
                .background(hovering && isEnabled ? Theme.raised : .clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(isEnabled ? .white.opacity(0.85) : .white.opacity(0.25))
        .disabled(!isEnabled)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help.split(separator: " ").first.map(String.init) ?? help)
    }
}

// MARK: - Preview

private struct PreviewArea: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        GeometryReader { proxy in
            let available = CGSize(width: proxy.size.width - 48, height: proxy.size.height - 40)
            let scale = min(available.width / 16, available.height / 9)
            let size = CGSize(width: max(16, 16 * scale), height: max(9, 9 * scale))
            ZStack {
                PlayerLayerView(player: model.player)
                    .frame(width: size.width, height: size.height)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .shadow(color: .black.opacity(0.4), radius: 18, y: 8)
                    .overlay {
                        if model.isPickingFocus {
                            FocusPickerOverlay(size: size) { point in
                                let canvas = CGPoint(
                                    x: point.x / size.width * EditorModel.previewSize.width,
                                    y: (1 - point.y / size.height) * EditorModel.previewSize.height
                                )
                                model.setFocus(fromCanvasPoint: canvas)
                            }
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if model.narrationState != .idle, let recorder = model.activeNarrationRecorder {
                            CameraSessionPreview(session: recorder.session)
                                .frame(width: 200, height: 125)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.red, lineWidth: 2))
                                .padding(14)
                        }
                    }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .background(Theme.window)
    }
}

private struct FocusPickerOverlay: View {
    let size: CGSize
    let onPick: (CGPoint) -> Void
    @State private var hover: CGPoint?

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.opacity(0.25)
            if let hover {
                Circle()
                    .strokeBorder(Theme.accent, lineWidth: 2)
                    .background(Circle().fill(Theme.accent.opacity(0.2)))
                    .frame(width: 34, height: 34)
                    .position(hover)
            }
            Text("点击画面，设置这段缩放的焦点 · Esc 取消")
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.black.opacity(0.7), in: Capsule())
                .frame(maxWidth: .infinity)
                .padding(.top, 12)
        }
        .frame(width: size.width, height: size.height)
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            if case .active(let point) = phase { hover = point } else { hover = nil }
        }
        .onTapGesture(coordinateSpace: .local) { point in onPick(point) }
    }
}

struct PlayerLayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> PlayerHostView {
        let view = PlayerHostView()
        view.playerLayer.player = player
        return view
    }

    func updateNSView(_ nsView: PlayerHostView, context: Context) {
        if nsView.playerLayer.player !== player { nsView.playerLayer.player = player }
    }

    final class PlayerHostView: NSView {
        let playerLayer = AVPlayerLayer()

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer?.backgroundColor = NSColor.black.cgColor
            playerLayer.videoGravity = .resizeAspect
            layer?.addSublayer(playerLayer)
        }

        required init?(coder: NSCoder) { nil }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            playerLayer.frame = bounds
            CATransaction.commit()
        }
    }
}

struct CameraSessionPreview: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        view.layer?.addSublayer(layer)
        layer.frame = view.bounds
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        nsView.layer?.sublayers?.first?.frame = nsView.bounds
    }
}

// MARK: - Transport

private struct TransportBar: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        HStack(spacing: 14) {
            Text(formatTime(model.currentTime, precise: true))
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.85))
                .frame(width: 84, alignment: .leading)

            Spacer()

            HeaderIconButton(icon: "backward.end.fill", help: "跳到开头", isEnabled: true) {
                model.pause()
                model.seek(to: model.trimStart)
            }
            Button(action: model.togglePlay) {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 40, height: 40)
                    .background(Color.white.opacity(0.1), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("播放 / 暂停（空格）")
            HeaderIconButton(icon: "forward.end.fill", help: "跳到结尾", isEnabled: true) {
                model.pause()
                model.seek(to: model.trimEnd)
            }

            Spacer()

            Text(formatTime(model.trimEnd - model.trimStart, precise: true))
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(Theme.secondaryText)
                .frame(width: 84, alignment: .trailing)
        }
        .padding(.horizontal, 18)
        .frame(height: 54)
    }
}

func formatTime(_ seconds: Double, precise: Bool = false) -> String {
    let value = max(0, seconds.isFinite ? seconds : 0)
    let minutes = Int(value) / 60
    let secs = Int(value) % 60
    if precise {
        let tenths = Int((value - floor(value)) * 10)
        return String(format: "%02d:%02d.%d", minutes, secs, tenths)
    }
    return String(format: "%d:%02d", minutes, secs)
}
