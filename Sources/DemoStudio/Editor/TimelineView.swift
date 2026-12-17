import SwiftUI

/// Ruler, clip with trim handles, zoom track and caption track, with one playhead across them.
struct TimelineView: View {
    @ObservedObject var model: EditorModel

    private let inset: CGFloat = 20
    private let rulerHeight: CGFloat = 22
    private let clipY: CGFloat = 30
    private let clipHeight: CGFloat = 40
    private let zoomY: CGFloat = 78
    private let zoomHeight: CGFloat = 34
    private let captionY: CGFloat = 120
    private let captionHeight: CGFloat = 24

    @State private var zoomHover: CGFloat?

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            GeometryReader { proxy in
                let width = max(1, proxy.size.width - inset * 2)
                ZStack(alignment: .topLeading) {
                    ruler(width: width)
                    clipLane(width: width)
                    zoomLane(width: width)
                    captionLane(width: width)
                    playhead(width: width, height: proxy.size.height)
                }
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                .coordinateSpace(name: "timeline")
            }
        }
    }

    // MARK: - Geometry

    private func x(_ time: Double, _ width: CGFloat) -> CGFloat {
        inset + CGFloat(time / max(model.duration, 0.01)) * width
    }

    private func time(_ x: CGFloat, _ width: CGFloat) -> Double {
        min(max(Double((x - inset) / width) * model.duration, 0), model.duration)
    }

    private func seconds(forWidth dx: CGFloat, _ width: CGFloat) -> Double {
        Double(dx / width) * model.duration
    }

    // MARK: - Toolbar

    private var toolbar: some View {
        HStack(spacing: 6) {
            TimelineButton(icon: "plus.magnifyingglass", title: "添加缩放", shortcut: "Z") { model.addZoom() }
            TimelineButton(icon: "text.badge.plus", title: "添加字幕", shortcut: "C") { model.addCaption() }
            Rectangle().fill(Theme.hairline).frame(width: 1, height: 18).padding(.horizontal, 4)
            TimelineButton(icon: "arrow.right.to.line", title: "设为开头", shortcut: "I") {
                model.setTrim(start: model.currentTime)
            }
            TimelineButton(icon: "arrow.left.to.line", title: "设为结尾", shortcut: "O") {
                model.setTrim(end: model.currentTime)
            }
            if model.selectedZoomID != nil || model.selectedCaptionID != nil {
                TimelineButton(icon: "trash", title: "删除所选", shortcut: "⌫") { model.deleteSelection() }
            }
            Spacer()
            Text("拖动色块调整位置与时长 · 双击缩放轨道空白处添加 · 空格播放")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.35))
        }
        .padding(.horizontal, 14)
        .frame(height: 36)
    }

    // MARK: - Ruler

    private func ruler(width: CGFloat) -> some View {
        let step = tickStep(width: width)
        let count = Int(model.duration / step)
        return ZStack(alignment: .topLeading) {
            Color.white.opacity(0.001)
            ForEach(0...max(count, 0), id: \.self) { index in
                let t = Double(index) * step
                let isMajor = t.truncatingRemainder(dividingBy: 1) == 0
                VStack(alignment: .leading, spacing: 2) {
                    Rectangle().fill(.white.opacity(isMajor ? 0.3 : 0.15)).frame(width: 1, height: isMajor ? 6 : 3)
                    if isMajor {
                        Text(formatTime(t))
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.4))
                            .fixedSize()
                    }
                }
                .offset(x: x(t, width))
            }
        }
        .frame(height: rulerHeight)
        .contentShape(Rectangle())
        .gesture(scrubGesture(width: width))
    }

    private func tickStep(width: CGFloat) -> Double {
        let target = Double(width) / 90
        let raw = model.duration / max(target, 1)
        for candidate in [0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300] where candidate >= raw {
            return candidate
        }
        return 600
    }

    private func scrubGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("timeline"))
            .onChanged { value in
                if model.isPlaying { model.pause() }
                model.seek(to: time(value.location.x, width))
            }
    }

    // MARK: - Clip and trim

    private func clipLane(width: CGFloat) -> some View {
        let startX = x(model.trimStart, width)
        let endX = x(model.trimEnd, width)
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 8)
                .fill(Theme.raised)
                .frame(width: width, height: clipHeight)
                .offset(x: inset)
                .gesture(scrubGesture(width: width))
            // Kept part.
            RoundedRectangle(cornerRadius: 8)
                .fill(LinearGradient(
                    colors: [Color(red: 0.25, green: 0.26, blue: 0.31), Color(red: 0.2, green: 0.21, blue: 0.25)],
                    startPoint: .top, endPoint: .bottom
                ))
                .overlay(
                    HStack(spacing: 6) {
                        Image(systemName: "display")
                        Text("录屏").lineLimit(1)
                        if model.hasCamera {
                            Image(systemName: "person.crop.square").padding(.leading, 4)
                        }
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.7))
                    .padding(.leading, 16),
                    alignment: .leading
                )
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.trim, lineWidth: 2))
                .frame(width: max(endX - startX, 4), height: clipHeight)
                .offset(x: startX)
                .allowsHitTesting(false)

            trimHandle(at: startX, isStart: true, width: width)
            trimHandle(at: endX, isStart: false, width: width)
        }
        .offset(y: clipY)
    }

    private func trimHandle(at position: CGFloat, isStart: Bool, width: CGFloat) -> some View {
        TrimHandle(isStart: isStart)
            .frame(width: 12, height: clipHeight)
            .offset(x: isStart ? position : position - 12)
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named("timeline"))
                    .onChanged { value in
                        let t = time(value.location.x, width)
                        if isStart { model.setTrim(start: t) } else { model.setTrim(end: t) }
                        model.seek(to: isStart ? model.trimStart : model.trimEnd)
                    }
            )
            .help(isStart ? "拖动调整开头" : "拖动调整结尾")
    }

    // MARK: - Zoom lane

    private func zoomLane(width: CGFloat) -> some View {
        let segments = model.edit.zoomSegments.sorted { $0.start < $1.start }
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 7)
                .fill(Color.white.opacity(0.035))
                .frame(width: width, height: zoomHeight)
                .overlay(alignment: .leading) {
                    if segments.isEmpty {
                        Text("缩放轨道 · 双击添加缩放")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.3))
                            .padding(.leading, 12)
                    }
                }
                .offset(x: inset)
                .onContinuousHover(coordinateSpace: .named("timeline")) { phase in
                    if case .active(let point) = phase { zoomHover = point.x } else { zoomHover = nil }
                }
                .onTapGesture(count: 2, coordinateSpace: .named("timeline")) { point in
                    model.addZoom(at: time(point.x, width))
                }
                .onTapGesture {
                    model.selectedZoomID = nil
                }

            if let hover = zoomHover, !segments.contains(where: { x($0.start, width) <= hover && hover <= x($0.end, width) }) {
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(Theme.zoom.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    .overlay(Image(systemName: "plus").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.zoom))
                    .frame(width: 40, height: zoomHeight)
                    .offset(x: hover - 20)
                    .allowsHitTesting(false)
            }

            ForEach(Array(segments.enumerated()), id: \.element.id) { index, segment in
                let previousEnd = index > 0 ? segments[index - 1].end : 0
                let nextStart = index + 1 < segments.count ? segments[index + 1].start : model.duration
                ZoomBlock(
                    segment: segment,
                    isSelected: model.selectedZoomID == segment.id,
                    width: max(x(segment.end, width) - x(segment.start, width), 6),
                    height: zoomHeight,
                    pointsToSeconds: { seconds(forWidth: $0, width) },
                    bounds: previousEnd...nextStart,
                    onSelect: {
                        model.selectedZoomID = segment.id
                        model.inspectorTab = .zoom
                    },
                    onChange: { start, end in
                        model.update { edit in
                            guard let i = edit.zoomSegments.firstIndex(where: { $0.id == segment.id }) else { return }
                            edit.zoomSegments[i].start = start
                            edit.zoomSegments[i].end = end
                            edit.zoomSegments[i].isAutomatic = false
                        }
                    }
                )
                .offset(x: x(segment.start, width))
            }
        }
        .offset(y: zoomY)
    }

    // MARK: - Caption lane

    private func captionLane(width: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.white.opacity(0.025))
                .frame(width: width, height: captionHeight)
                .overlay(alignment: .leading) {
                    if model.edit.captions.isEmpty {
                        Text(model.isTranscribing ? "正在识别字幕…" : "字幕轨道")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.white.opacity(0.28))
                            .padding(.leading, 12)
                    }
                }
                .offset(x: inset)
            ForEach(Array(model.edit.captions.enumerated()), id: \.offset) { index, cue in
                let isSelected = model.selectedCaptionID == index
                Text(cue.text)
                    .font(.system(size: 10.5, weight: .medium))
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .frame(width: max(x(cue.end, width) - x(cue.start, width) - 1, 3), height: captionHeight, alignment: .leading)
                    .background(Theme.caption.opacity(isSelected ? 0.9 : 0.45), in: RoundedRectangle(cornerRadius: 5))
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.white.opacity(isSelected ? 0.9 : 0), lineWidth: 1.5))
                    .clipped()
                    .offset(x: x(cue.start, width))
                    .onTapGesture {
                        model.selectedCaptionID = index
                        model.inspectorTab = .captions
                        model.pause()
                        model.seek(to: cue.start + 0.01)
                    }
                    .help(cue.text)
            }
        }
        .offset(y: captionY)
    }

    // MARK: - Playhead

    private func playhead(width: CGFloat, height: CGFloat) -> some View {
        let position = x(model.currentTime, width)
        return ZStack(alignment: .top) {
            Rectangle().fill(Color.white).frame(width: 1.5, height: height)
            PlayheadKnob().fill(Color.white).frame(width: 12, height: 14)
        }
        .frame(width: 14)
        .offset(x: position - 7)
        .contentShape(Rectangle().size(width: 14, height: 18))
        .gesture(scrubGesture(width: width))
        .shadow(color: .black.opacity(0.5), radius: 2)
    }
}

// MARK: - Pieces

private struct TimelineButton: View {
    let icon: String
    let title: String
    let shortcut: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 11, weight: .semibold))
                Text(title).font(.system(size: 11.5, weight: .medium))
                Text(shortcut)
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.4))
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 3))
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(hovering ? Theme.raised : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(0.85))
        .onHover { hovering = $0 }
    }
}

private struct TrimHandle: View {
    let isStart: Bool

    var body: some View {
        UnevenRoundedRectangle(
            topLeadingRadius: isStart ? 8 : 0,
            bottomLeadingRadius: isStart ? 8 : 0,
            bottomTrailingRadius: isStart ? 0 : 8,
            topTrailingRadius: isStart ? 0 : 8
        )
        .fill(Theme.trim)
        .overlay(
            RoundedRectangle(cornerRadius: 1)
                .fill(.black.opacity(0.45))
                .frame(width: 2, height: 14)
        )
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { NSCursor.resizeLeftRight.set() } else { NSCursor.arrow.set() }
        }
    }
}

private struct PlayheadKnob: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addRoundedRect(in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height * 0.62), cornerSize: CGSize(width: 2.5, height: 2.5))
        path.move(to: CGPoint(x: 0, y: rect.height * 0.55))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.height))
        path.addLine(to: CGPoint(x: rect.width, y: rect.height * 0.55))
        path.closeSubpath()
        return path
    }
}

/// A zoom on the timeline: drag the body to move it, drag an edge to change its length.
private struct ZoomBlock: View {
    let segment: ZoomSegment
    let isSelected: Bool
    let width: CGFloat
    let height: CGFloat
    let pointsToSeconds: (CGFloat) -> Double
    let bounds: ClosedRange<Double>
    let onSelect: () -> Void
    let onChange: (Double, Double) -> Void

    @State private var origin: (start: Double, end: Double)?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7)
                .fill(
                    LinearGradient(
                        colors: [Theme.zoom.opacity(isSelected ? 1 : 0.85), Theme.zoom.opacity(isSelected ? 0.85 : 0.65)],
                        startPoint: .top, endPoint: .bottom
                    )
                )
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.white.opacity(isSelected ? 0.95 : 0.12), lineWidth: isSelected ? 2 : 1))

            if width > 46 {
                HStack(spacing: 4) {
                    Image(systemName: segment.focusMode == .followCursor ? "cursorarrow.motionlines" : "scope")
                    Text(String(format: "%.1f×", segment.scale))
                    if segment.isAutomatic, width > 90 {
                        Text("自动").foregroundStyle(.white.opacity(0.6))
                    }
                }
                .font(.system(size: 10.5, weight: .semibold))
                .lineLimit(1)
                .padding(.horizontal, 10)
            }

            HStack {
                edgeHandle(isLeading: true)
                Spacer(minLength: 0)
                edgeHandle(isLeading: false)
            }
        }
        .frame(width: width, height: height)
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .gesture(
            DragGesture(minimumDistance: 2)
                .onChanged { value in
                    let base = origin ?? (segment.start, segment.end)
                    if origin == nil {
                        origin = base
                        onSelect()
                    }
                    let length = base.end - base.start
                    var start = base.start + pointsToSeconds(value.translation.width)
                    start = min(max(start, bounds.lowerBound), bounds.upperBound - length)
                    onChange(start, start + length)
                }
                .onEnded { _ in origin = nil }
        )
    }

    private func edgeHandle(isLeading: Bool) -> some View {
        Rectangle()
            .fill(Color.white.opacity(isSelected ? 0.35 : 0.001))
            .frame(width: 7)
            .padding(.vertical, 6)
            .clipShape(Capsule())
            .contentShape(Rectangle().inset(by: -3))
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.set() } else { NSCursor.arrow.set() }
            }
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        let base = origin ?? (segment.start, segment.end)
                        if origin == nil {
                            origin = base
                            onSelect()
                        }
                        let delta = pointsToSeconds(value.translation.width)
                        if isLeading {
                            let start = min(max(base.start + delta, bounds.lowerBound), base.end - ZoomSegment.minimumDuration)
                            onChange(start, base.end)
                        } else {
                            let end = max(min(base.end + delta, bounds.upperBound), base.start + ZoomSegment.minimumDuration)
                            onChange(base.start, end)
                        }
                    }
                    .onEnded { _ in origin = nil }
            )
    }
}
