import AppKit
import SwiftUI

struct InspectorView: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        VStack(spacing: 0) {
            tabBar
            Rectangle().fill(Theme.hairline).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch model.inspectorTab {
                    case .background: BackgroundPanel(model: model)
                    case .cursor: CursorPanel(model: model)
                    case .zoom: ZoomPanel(model: model)
                    case .camera: CameraPanel(model: model)
                    case .captions: CaptionsPanel(model: model)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var tabBar: some View {
        HStack(spacing: 2) {
            ForEach(InspectorTab.allCases) { tab in
                Button {
                    model.inspectorTab = tab
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: tab.icon).font(.system(size: 14, weight: .medium))
                        Text(tab.title).font(.system(size: 10.5, weight: .medium))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .foregroundStyle(model.inspectorTab == tab ? Color.white : Color.white.opacity(0.45))
                    .background(model.inspectorTab == tab ? Theme.raised : .clear, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(6)
    }
}

// MARK: - Shared controls

struct SectionTitle: View {
    let text: String
    var trailing: AnyView?

    init(_ text: String, trailing: AnyView? = nil) {
        self.text = text
        self.trailing = trailing
    }

    var body: some View {
        HStack {
            Text(text)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.5))
                .textCase(.uppercase)
            Spacer()
            trailing
        }
    }
}

struct SliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let format: (Double) -> String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title).font(.system(size: 12))
                Spacer()
                Text(format(value))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Theme.secondaryText)
            }
            Slider(value: $value, in: range)
                .controlSize(.small)
                .tint(Theme.accent)
        }
    }
}

struct ToggleRow: View {
    let title: String
    var subtitle: String?
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12))
                if let subtitle {
                    Text(subtitle).font(.system(size: 10.5)).foregroundStyle(Theme.secondaryText)
                }
            }
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .tint(Theme.accent)
    }
}

struct PillPicker<Value: Hashable>: View {
    let options: [(Value, String)]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { option in
                Button {
                    selection = option.0
                } label: {
                    Text(option.1)
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .frame(height: 26)
                        .background(selection == option.0 ? Theme.accent : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(selection == option.0 ? .white : .white.opacity(0.65))
            }
        }
        .padding(2)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 8))
    }
}

/// Binds a slider straight into the edit state through the model, so every change is undoable.
@MainActor
private func editBinding<Value>(_ model: EditorModel, _ keyPath: WritableKeyPath<EditState, Value>) -> Binding<Value> {
    Binding(
        get: { model.edit[keyPath: keyPath] },
        set: { value in model.update { $0[keyPath: keyPath] = value } }
    )
}

// MARK: - Background

private struct BackgroundPanel: View {
    @ObservedObject var model: EditorModel

    private var style: BackgroundStyle { model.edit.background }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle("背景")
                PillPicker(
                    options: [(BackgroundKind.wallpaper, "壁纸"), (.solid, "纯色"), (.image, "图片"), (.none, "无")],
                    selection: Binding(
                        get: { style.kind },
                        set: { kind in
                            if kind == .image, style.imageFile == nil {
                                model.chooseBackgroundImage()
                            } else {
                                model.update { $0.background.kind = kind }
                            }
                        }
                    )
                )
                switch style.kind {
                case .wallpaper: wallpapers
                case .solid: solids
                case .image: imagePicker
                case .none:
                    Text("关闭背景后，录屏铺满 16:9 画布，空余部分为黑色。")
                        .font(.system(size: 11)).foregroundStyle(Theme.secondaryText)
                }
            }

            if style.kind != .none {
                VStack(alignment: .leading, spacing: 14) {
                    SectionTitle("窗口")
                    SliderRow(title: "留白", value: editBinding(model, \.background.padding),
                              range: BackgroundStyle.paddingRange) { "\(Int($0))" }
                    SliderRow(title: "圆角", value: editBinding(model, \.background.cornerRadius),
                              range: BackgroundStyle.cornerRange) { "\(Int($0))" }
                    SliderRow(title: "阴影", value: editBinding(model, \.background.shadow),
                              range: 0...1) { "\(Int($0 * 100))%" }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                SectionTitle("快速风格")
                HStack(spacing: 8) {
                    presetButton("极简", padding: 48, corner: 10, shadow: 0.35)
                    presetButton("悬浮", padding: 84, corner: 18, shadow: 0.7)
                    presetButton("舞台", padding: 140, corner: 26, shadow: 0.95)
                }
            }
        }
    }

    private var wallpapers: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
            ForEach(WallpaperPreset.all) { preset in
                Button {
                    model.update {
                        $0.background.kind = .wallpaper
                        $0.background.wallpaperID = preset.id
                    }
                } label: {
                    WallpaperSwatch(preset: preset)
                        .frame(height: 44)
                        .clipShape(RoundedRectangle(cornerRadius: 7))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7).strokeBorder(
                                style.wallpaperID == preset.id ? Color.white : Color.white.opacity(0.08),
                                lineWidth: style.wallpaperID == preset.id ? 2 : 1
                            )
                        )
                }
                .buttonStyle(.plain)
                .help(preset.name)
                .accessibilityLabel("壁纸：\(preset.name)")
            }
        }
    }

    private var solids: some View {
        HStack(spacing: 8) {
            ForEach(SolidSwatch.all, id: \.self) { color in
                Button {
                    model.update { $0.background.solidColor = color }
                } label: {
                    Circle()
                        .fill(Color(cgColor: color.cgColor))
                        .frame(width: 26, height: 26)
                        .overlay(Circle().strokeBorder(style.solidColor == color ? Color.white : Color.white.opacity(0.15), lineWidth: style.solidColor == color ? 2 : 1))
                }
                .buttonStyle(.plain)
            }
            ColorPicker("", selection: Binding(
                get: { Color(cgColor: style.solidColor.cgColor) },
                set: { color in
                    guard let c = NSColor(color).usingColorSpace(.sRGB) else { return }
                    model.update {
                        $0.background.solidColor = RGBAColor(red: c.redComponent, green: c.greenComponent, blue: c.blueComponent)
                    }
                }
            ), supportsOpacity: false)
            .labelsHidden()
        }
    }

    private var imagePicker: some View {
        HStack {
            Image(systemName: "photo")
            Text(style.imageFile.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "未选择")
                .font(.system(size: 11.5))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Button("更换…") { model.chooseBackgroundImage() }
                .controlSize(.small)
        }
        .padding(10)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 8))
    }

    private func presetButton(_ title: String, padding: Double, corner: Double, shadow: Double) -> some View {
        Button {
            model.update {
                if $0.background.kind == .none { $0.background.kind = .wallpaper }
                $0.background.padding = padding
                $0.background.cornerRadius = corner
                $0.background.shadow = shadow
            }
        } label: {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .frame(maxWidth: .infinity)
                .frame(height: 30)
                .background(Theme.raised, in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
    }
}

struct WallpaperSwatch: View {
    let preset: WallpaperPreset

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(cgColor: preset.base.cgColor)))
            for blob in preset.blobs {
                // SwiftUI's y axis points down; presets are bottom-left based.
                let center = CGPoint(x: blob.center.x * size.width, y: (1 - blob.center.y) * size.height)
                let radius = blob.radius * size.width
                var clear = blob.color
                clear.alpha = 0
                context.fill(
                    Path(CGRect(origin: .zero, size: size)),
                    with: .radialGradient(
                        Gradient(colors: [Color(cgColor: blob.color.cgColor), Color(cgColor: clear.cgColor)]),
                        center: center,
                        startRadius: 0,
                        endRadius: radius
                    )
                )
            }
        }
    }
}

// MARK: - Cursor

private struct CursorPanel: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        if !model.hasCursorTrack {
            VStack(alignment: .leading, spacing: 8) {
                SectionTitle("光标")
                Text(model.manifest.screen.cursorIsBakedIn
                     ? "这段录制使用了「系统原始光标」，光标已录进画面，无法再调整。下次可在录制设置里选「高清光标」。"
                     : "这段录制没有光标数据。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            VStack(alignment: .leading, spacing: 16) {
                SectionTitle("光标")
                ToggleRow(title: "显示光标", isOn: editBinding(model, \.cursor.isVisible))
                if model.edit.cursor.isVisible {
                    SliderRow(title: "大小", value: editBinding(model, \.cursor.size),
                              range: CursorStyle.sizeRange) { String(format: "%.1f×", $0) }
                    SliderRow(title: "平滑移动", value: editBinding(model, \.cursor.smoothing),
                              range: 0...1) { $0 < 0.05 ? "关" : "\(Int($0 * 100))%" }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("样式").font(.system(size: 12))
                        PillPicker(
                            options: CursorAppearance.allCases.map { ($0, $0.title) },
                            selection: editBinding(model, \.cursor.appearance)
                        )
                    }
                    ToggleRow(title: "静止时自动隐藏", subtitle: "光标停住一会儿后淡出，移动时恢复",
                              isOn: editBinding(model, \.cursor.hidesWhenIdle))
                    if model.edit.cursor.hidesWhenIdle {
                        SliderRow(title: "隐藏延迟", value: editBinding(model, \.cursor.idleDelay),
                                  range: 1...8) { String(format: "%.1f 秒", $0) }
                    }
                }

                SectionTitle("点击效果")
                PillPicker(
                    options: ClickEffect.allCases.map { ($0, $0.title) },
                    selection: editBinding(model, \.cursor.clickEffect)
                )
                if model.edit.cursor.clickEffect != .none {
                    HStack(spacing: 8) {
                        Text("颜色").font(.system(size: 12))
                        Spacer()
                        ForEach([RGBAColor(hex: 0x6C5CE7), RGBAColor(hex: 0xFFFFFF), RGBAColor(hex: 0xFDCB6E), RGBAColor(hex: 0x00B894)], id: \.self) { color in
                            Button {
                                model.update { $0.cursor.clickColor = color }
                            } label: {
                                Circle()
                                    .fill(Color(cgColor: color.cgColor))
                                    .frame(width: 20, height: 20)
                                    .overlay(Circle().strokeBorder(model.edit.cursor.clickColor == color ? .white : .white.opacity(0.15), lineWidth: model.edit.cursor.clickColor == color ? 2 : 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Text("点击位置和时刻保持不变，平滑只作用于移动路径。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.35))
            }
        }
    }
}

// MARK: - Zoom

private struct ZoomPanel: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let segment = model.selectedZoom {
                selectedSegment(segment)
                Rectangle().fill(Theme.hairline).frame(height: 1)
            }

            VStack(alignment: .leading, spacing: 14) {
                SectionTitle("全部缩放")
                HStack(spacing: 8) {
                    Button {
                        model.regenerateZooms()
                    } label: {
                        Label("按点击自动生成", systemImage: "wand.and.stars")
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(!model.hasCursorTrack)
                    Button(role: .destructive) {
                        model.removeAllZooms()
                    } label: {
                        Text("全部清除")
                    }
                    .disabled(model.edit.zoomSegments.isEmpty)
                }
                .controlSize(.regular)

                SliderRow(title: "新缩放的默认倍数", value: editBinding(model, \.zoom.defaultScale),
                          range: ZoomSegment.scaleRange) { String(format: "%.1f×", $0) }
                VStack(alignment: .leading, spacing: 6) {
                    Text("镜头速度").font(.system(size: 12))
                    PillPicker(
                        options: ZoomSpeed.allCases.map { ($0, $0.title) },
                        selection: editBinding(model, \.zoom.speed)
                    )
                }
                Text("\(model.edit.zoomSegments.count) 段缩放。时间轴上双击添加，拖动色块调整时长，选中后按 ⌫ 删除。相邻缩放会平滑地直接平移过去，不会反复拉远拉近。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.4))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func selectedSegment(_ segment: ZoomSegment) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionTitle("所选缩放", trailing: AnyView(
                Button {
                    model.deleteSelection()
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white.opacity(0.6))
                .help("删除这段缩放")
            ))
            Text("\(formatTime(segment.start, precise: true)) – \(formatTime(segment.end, precise: true))")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Theme.secondaryText)
            SliderRow(
                title: "倍数",
                value: Binding(
                    get: { segment.scale },
                    set: { value in model.updateSelectedZoom { $0.scale = value } }
                ),
                range: ZoomSegment.scaleRange
            ) { String(format: "%.1f×", $0) }
            VStack(alignment: .leading, spacing: 6) {
                Text("焦点").font(.system(size: 12))
                PillPicker(
                    options: ZoomFocusMode.allCases.map { ($0, $0.title) },
                    selection: Binding(
                        get: { segment.focusMode },
                        set: { mode in
                            if mode == .followCursor, !model.hasCursorTrack {
                                model.showToast("这段录制没有光标数据，只能固定位置")
                                return
                            }
                            model.updateSelectedZoom { $0.focusMode = mode }
                            if mode == .manual { model.isPickingFocus = true }
                        }
                    )
                )
                if segment.focusMode == .manual {
                    Button {
                        model.pause()
                        model.seek(to: (segment.start + segment.end) / 2)
                        model.isPickingFocus = true
                    } label: {
                        Label(model.isPickingFocus ? "在预览中点击…" : "在画面上选择焦点", systemImage: "scope")
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            Button {
                model.pause()
                model.seek(to: max(model.trimStart, segment.start - 0.3))
                model.play()
            } label: {
                Label("预览这段", systemImage: "play.circle")
                    .frame(maxWidth: .infinity)
            }
        }
    }
}

// MARK: - Camera

private struct CameraPanel: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SectionTitle("摄像头")
            if model.hasCamera {
                ToggleRow(title: "显示摄像头画面", isOn: editBinding(model, \.camera.isVisible))
                if model.edit.camera.isVisible {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("位置").font(.system(size: 12))
                        cornerGrid
                    }
                    SliderRow(title: "大小", value: editBinding(model, \.camera.size),
                              range: CameraLayout.sizeRange) { "\(Int($0 * 100))%" }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("形状").font(.system(size: 12))
                        PillPicker(
                            options: [(OverlayShape.circle, "圆形"), (.roundedRectangle, "方形")],
                            selection: editBinding(model, \.camera.shape)
                        )
                    }
                    HStack(spacing: 16) {
                        Toggle("镜像", isOn: editBinding(model, \.camera.isMirrored))
                        Toggle("白边", isOn: editBinding(model, \.camera.hasBorder))
                        Toggle("阴影", isOn: editBinding(model, \.camera.hasShadow))
                    }
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12))
                    SliderRow(title: "美颜", value: editBinding(model, \.camera.beauty), range: 0...1) { "\(Int($0 * 100))%" }
                    SliderRow(title: "补光", value: editBinding(model, \.camera.lighting), range: 0...1) { "\(Int($0 * 100))%" }
                }
            } else {
                Text("这段录制没有摄像头画面。你可以边播放边补录一段出镜讲解，画面和声音会一起加入成片。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Rectangle().fill(Theme.hairline).frame(height: 1)
            SectionTitle("补录讲解")
            switch model.narrationState {
            case .idle:
                Button {
                    model.startNarration()
                } label: {
                    Label(model.hasCamera ? "重新录制讲解" : "从播放头开始录制讲解", systemImage: "record.circle")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.large)
                Text("录制时会播放视频（静音避免回声），讲完点「完成」。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.4))
                if model.hasCamera {
                    Button("移除摄像头画面", role: .destructive) { model.removeCamera() }
                        .controlSize(.small)
                }
            case .recording:
                Button {
                    model.stopNarration()
                } label: {
                    Label("完成讲解", systemImage: "stop.fill")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.large)
                .tint(.red)
                .buttonStyle(.borderedProminent)
            case .saving:
                HStack {
                    ProgressView().controlSize(.small)
                    Text("正在保存讲解…").font(.system(size: 12))
                }
            }
        }
    }

    private var cornerGrid: some View {
        let corners: [[OverlayCorner]] = [[.topLeft, .topRight], [.bottomLeft, .bottomRight]]
        return VStack(spacing: 6) {
            ForEach(0..<2, id: \.self) { row in
                HStack(spacing: 6) {
                    ForEach(corners[row], id: \.self) { corner in
                        Button {
                            model.update { $0.camera.corner = corner }
                        } label: {
                            ZStack(alignment: alignment(for: corner)) {
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(model.edit.camera.corner == corner ? Theme.accent.opacity(0.35) : Theme.raised)
                                Circle()
                                    .fill(model.edit.camera.corner == corner ? Color.white : Color.white.opacity(0.4))
                                    .frame(width: 12, height: 12)
                                    .padding(6)
                            }
                            .frame(height: 38)
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(model.edit.camera.corner == corner ? Theme.accent : .clear, lineWidth: 1.5))
                        }
                        .buttonStyle(.plain)
                        .help(corner.displayName)
                    }
                }
            }
        }
    }

    private func alignment(for corner: OverlayCorner) -> Alignment {
        switch corner {
        case .topLeft: return .topLeading
        case .topRight: return .topTrailing
        case .bottomLeft: return .bottomLeading
        case .bottomRight: return .bottomTrailing
        }
    }
}

// MARK: - Captions

private struct CaptionsPanel: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionTitle("字幕")
            HStack(spacing: 8) {
                Picker("", selection: editBinding(model, \.captionStyle.language)) {
                    ForEach(SubtitleLanguage.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .frame(width: 92)
                Button {
                    model.transcribe()
                } label: {
                    if model.isTranscribing {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("识别中 \(Int(model.transcriptionProgress * 100))%")
                        }
                        .frame(maxWidth: .infinity)
                    } else {
                        Label(model.edit.captions.isEmpty ? "自动识别字幕" : "重新识别", systemImage: "waveform")
                            .frame(maxWidth: .infinity)
                    }
                }
                .disabled(model.isTranscribing)
            }
            CaptionEngineRow(model: model)
            VStack(alignment: .leading, spacing: 5) {
                Text("专有词").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.secondaryText)
                TextField("产品名、人名等，用逗号分隔", text: $model.captionVocabulary, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .lineLimit(1...3)
                    .padding(7)
                    .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 6))
                Text("识别时会优先认出这些词，例如：Demo Studio, Claude, 小红书")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.4))
            }
            if !model.edit.captions.isEmpty {
                CaptionReplaceRow(model: model)
            }
            ToggleRow(title: "在视频中显示字幕", isOn: editBinding(model, \.captionStyle.isVisible))
            if model.edit.captionStyle.isVisible {
                SliderRow(title: "字号", value: editBinding(model, \.captionStyle.fontSize),
                          range: CaptionStyle.fontRange) { "\(Int($0))" }
            }

            HStack {
                Text("\(model.edit.captions.count) 条").font(.system(size: 11)).foregroundStyle(Theme.secondaryText)
                Spacer()
                Button {
                    model.addCaption()
                } label: {
                    Label("在播放头添加", systemImage: "plus")
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.accent)
            }

            if model.edit.captions.isEmpty {
                Text("识别完成后，字幕会出现在这里和时间轴上，可以逐条修改文字和时间。")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.4))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                LazyVStack(spacing: 8) {
                    ForEach(model.edit.captions.indices, id: \.self) { index in
                        CaptionRow(model: model, index: index)
                    }
                }
            }
        }
    }
}

/// Chooses the recognizer, and downloads the Whisper model the first time it is wanted.
private struct CaptionEngineRow: View {
    @ObservedObject var model: EditorModel
    @ObservedObject private var store = WhisperModelStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("识别引擎").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.secondaryText)
            Picker("", selection: $model.captionEngine) {
                ForEach(CaptionEngine.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(model.isTranscribing)
            if model.captionEngine == .whisper {
                whisperStatus
            } else {
                hint("苹果自带的语音识别，无需下载；中英混说时专有名词容易认错。")
            }
        }
        .onAppear { store.refresh() }
    }

    @ViewBuilder
    private var whisperStatus: some View {
        switch store.state {
        case .ready:
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                hint("模型已就绪，在本机识别，不上传音频。")
                Spacer(minLength: 0)
                Menu {
                    Button("删除模型（释放 \(Self.sizeText)）", role: .destructive) { store.remove() }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
        case .missing:
            VStack(alignment: .leading, spacing: 6) {
                hint("准确率更高，尤其是中英混说的产品名。首次使用需要下载约 \(Self.sizeText) 的模型。")
                Button {
                    store.download()
                } label: {
                    Label("下载模型（\(Self.sizeText)）", systemImage: "arrow.down.circle")
                        .frame(maxWidth: .infinity)
                }
            }
        case .downloading(let fraction):
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: fraction)
                HStack {
                    hint("正在下载模型 \(Int(fraction * 100))%  ·  可以继续编辑")
                    Spacer()
                    Button("取消") { store.cancelDownload() }
                        .buttonStyle(.plain)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.accent)
                }
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                Text(message).font(.system(size: 10.5)).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    store.download()
                } label: {
                    Label("重新下载", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private static var sizeText: String {
        ByteCountFormatter.string(fromByteCount: WhisperModelStore.totalDownloadSize, countStyle: .file)
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10.5))
            .foregroundStyle(.white.opacity(0.4))
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Fixes a word the recognizer got wrong everywhere at once.
private struct CaptionReplaceRow: View {
    @ObservedObject var model: EditorModel
    @State private var find = ""
    @State private var replacement = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("查找替换").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.secondaryText)
            HStack(spacing: 6) {
                field("识别错的词", text: $find)
                Image(systemName: "arrow.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.white.opacity(0.4))
                field("改成", text: $replacement)
                Button("全部替换") {
                    if model.replaceInCaptions(find, with: replacement) > 0 {
                        find = ""
                        replacement = ""
                    }
                }
                .controlSize(.small)
                .disabled(find.isEmpty)
            }
        }
    }

    private func field(_ prompt: String, text: Binding<String>) -> some View {
        TextField(prompt, text: text)
            .textFieldStyle(.plain)
            .font(.system(size: 12))
            .padding(6)
            .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 6))
            .onSubmit {
                if model.replaceInCaptions(find, with: replacement) > 0 {
                    find = ""
                    replacement = ""
                }
            }
    }
}

private struct CaptionRow: View {
    @ObservedObject var model: EditorModel
    let index: Int

    var body: some View {
        let cue = model.edit.captions[index]
        let isSelected = model.selectedCaptionID == index
        let isCurrent = model.currentTime >= cue.start && model.currentTime < cue.end
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button {
                    model.selectedCaptionID = index
                    model.pause()
                    model.seek(to: cue.start + 0.01)
                } label: {
                    Text("\(formatTime(cue.start, precise: true)) → \(formatTime(cue.end, precise: true))")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(isCurrent ? Theme.caption : Theme.secondaryText)
                }
                .buttonStyle(.plain)
                .help("跳到这条字幕")
                Spacer()
                Stepper("", onIncrement: { shift(0.1) }, onDecrement: { shift(-0.1) })
                    .labelsHidden()
                    .controlSize(.mini)
                    .help("整体前后移动 0.1 秒")
                Button {
                    model.selectedCaptionID = index
                    model.deleteSelection()
                } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white.opacity(0.4))
            }
            TextField("字幕文字", text: Binding(
                get: { model.edit.captions.indices.contains(index) ? model.edit.captions[index].text : "" },
                set: { text in model.updateCaption(index) { $0.text = text } }
            ), axis: .vertical)
            .textFieldStyle(.plain)
            .font(.system(size: 12.5))
            .lineLimit(1...4)
            .padding(7)
            .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 6))
        }
        .padding(9)
        .background(isSelected ? Theme.caption.opacity(0.18) : Theme.raised, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(isSelected ? Theme.caption : .clear, lineWidth: 1))
    }

    private func shift(_ delta: Double) {
        model.updateCaption(index) { cue in
            let length = cue.end - cue.start
            cue.start = max(0, cue.start + delta)
            cue.end = cue.start + length
        }
    }
}
