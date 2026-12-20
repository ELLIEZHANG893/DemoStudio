import CoreGraphics
import Foundation

/// Where the virtual camera is looking: how far it is pushed in, and the visible part of the
/// recording as a rectangle in normalized area coordinates (origin bottom-left).
struct CameraState: Equatable {
    var scale: Double
    var viewport: CGRect

    static let identity = CameraState(scale: 1, viewport: CGRect(x: 0, y: 0, width: 1, height: 1))
}

/// Evaluates the zoom track at any time. Deterministic and stateless per query, which is what
/// lets the preview scrub anywhere and still match the exported file frame for frame.
struct ZoomEvaluator {
    /// Segments that sit closer together than this are joined: instead of pulling out and
    /// pushing back in, the camera pans straight across.
    static let joinGap: Double = 1.2

    private struct Chain {
        var segments: [ZoomSegment]
        var start: Double { segments.first!.start }
        var end: Double { segments.last!.end }
    }

    private let chains: [Chain]
    private let transition: Double
    private let cursor: CursorPath?

    init(segments: [ZoomSegment], style: ZoomStyle, cursor: CursorPath?) {
        transition = style.speed.transition
        self.cursor = cursor
        var chains: [Chain] = []
        for segment in segments.sorted(by: { $0.start < $1.start }) where segment.duration > 0.05 {
            if var last = chains.last, segment.start - last.end < Self.joinGap {
                last.segments.append(segment)
                chains[chains.count - 1] = last
            } else {
                chains.append(Chain(segments: [segment]))
            }
        }
        self.chains = chains
    }

    func state(at time: Double) -> CameraState {
        guard let chain = chains.first(where: { time >= $0.start && time <= $0.end }) else {
            return .identity
        }

        // Envelope: how far into the zoom we are, 0 at rest, 1 fully in.
        let ramp = min(transition, (chain.end - chain.start) / 2)
        let envelope: Double
        if time < chain.start + ramp {
            envelope = Self.ease((time - chain.start) / ramp)
        } else if time > chain.end - ramp {
            envelope = Self.ease((chain.end - time) / ramp)
        } else {
            envelope = 1
        }

        // Inside a chain, blend from one segment's target to the next across the gap.
        var scale = chain.segments[0].scale
        var focus = focusPoint(of: chain.segments[0], at: time)
        for index in chain.segments.indices.dropFirst() {
            let previous = chain.segments[index - 1]
            let next = chain.segments[index]
            let blendStart = min(previous.end, next.start) - transition * 0.25
            let blendEnd = max(previous.end, next.start) + transition * 0.75
            guard time >= blendStart else { break }
            let progress = Self.ease((time - blendStart) / max(blendEnd - blendStart, 0.01))
            let nextFocus = focusPoint(of: next, at: time)
            scale += (next.scale - scale) * progress
            focus = CGPoint(
                x: focus.x + (nextFocus.x - focus.x) * progress,
                y: focus.y + (nextFocus.y - focus.y) * progress
            )
        }

        let current = 1 + (scale - 1) * envelope
        return Self.camera(scale: current, focus: focus)
    }

    /// Clamping keeps the viewport inside the recording, which is what stops a corner click
    /// from showing anything beyond the edge. At scale 1 the clamp pins the centre, so pushing
    /// in naturally starts from the middle and drifts towards the focus.
    static func camera(scale: Double, focus: CGPoint) -> CameraState {
        let size = 1 / max(scale, 1)
        let half = size / 2
        let center = CGPoint(
            x: min(max(focus.x, half), 1 - half),
            y: min(max(focus.y, half), 1 - half)
        )
        return CameraState(
            scale: max(scale, 1),
            viewport: CGRect(x: center.x - half, y: center.y - half, width: size, height: size)
        )
    }

    private func focusPoint(of segment: ZoomSegment, at time: Double) -> CGPoint {
        switch segment.focusMode {
        case .manual:
            return segment.manualFocus.cgPoint
        case .followCursor:
            guard let cursor, !cursor.isEmpty else { return segment.manualFocus.cgPoint }
            // Before the zoom has finished coming in, aim at where the pointer will be, so the
            // camera does not swing as it arrives.
            let lookAt = min(max(time, segment.start + transition), segment.end)
            return cursor.followPosition(at: lookAt).cgPoint
        }
    }

    /// Smoother-step: zero velocity and acceleration at both ends, which is what reads as a
    /// "camera operator" move rather than a mechanical one.
    static func ease(_ value: Double) -> Double {
        let t = min(max(value, 0), 1)
        return t * t * t * (t * (t * 6 - 15) + 10)
    }
}

/// Turns clicks into suggested zoom segments.
enum ZoomSuggester {
    /// Clicks closer together than this belong to the same burst of activity.
    static let burstGap: Double = 2.6
    /// Zoom in a little before the first click so the camera has arrived when it happens.
    static let leadIn: Double = 0.55
    /// Stay in after the last click so the result of the click can be seen.
    static let hold: Double = 1.8

    static func suggest(
        from track: CursorTrack,
        duration: Double,
        style: ZoomStyle
    ) -> [ZoomSegment] {
        let clicks = track.clicks.sorted { $0.time < $1.time }
        guard !clicks.isEmpty else { return [] }

        var groups: [[CursorTrack.Click]] = []
        for click in clicks {
            if let last = groups.last?.last, click.time - max(last.time, last.releaseTime) < burstGap {
                groups[groups.count - 1].append(click)
            } else {
                groups.append([click])
            }
        }

        var segments: [ZoomSegment] = []
        for group in groups {
            guard let first = group.first, let last = group.last else { continue }
            let start = max(0, first.time - leadIn - style.speed.transition * 0.5)
            let end = min(duration, max(last.releaseTime, last.time) + hold + style.speed.transition)
            guard end - start >= ZoomSegment.minimumDuration else { continue }
            segments.append(ZoomSegment(
                start: start,
                end: end,
                scale: style.defaultScale,
                focusMode: .followCursor,
                manualFocus: first.point,
                isAutomatic: true
            ))
        }

        // Overlaps after padding collapse into one segment.
        var merged: [ZoomSegment] = []
        for segment in segments {
            if var last = merged.last, segment.start <= last.end {
                last.end = max(last.end, segment.end)
                merged[merged.count - 1] = last
            } else {
                merged.append(segment)
            }
        }
        return merged
    }
}
