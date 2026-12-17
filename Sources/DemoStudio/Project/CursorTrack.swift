import CoreGraphics
import Foundation

/// What the pointer did while recording, saved next to the video so the cursor can be redrawn,
/// smoothed and resized after the fact, and so zooms can be suggested from the clicks.
///
/// Positions are fractions of the recorded area (origin bottom-left); times are seconds from the
/// first video frame.
struct CursorTrack: Codable, Equatable {
    struct Click: Codable, Equatable {
        var time: Double
        var x: Double
        var y: Double
        /// When the button came back up. Longer than a tap means a drag or a hold.
        var releaseTime: Double

        var point: NormalizedPoint { NormalizedPoint(x: x, y: y) }
    }

    struct ShapeChange: Codable, Equatable {
        var time: Double
        var shapeID: String
    }

    /// One recorded pointer shape.
    struct Shape: Codable, Equatable {
        /// PNG inside the project package.
        var file: String
        /// Size in points.
        var width: Double
        var height: Double
        /// Hot spot in points from the top-left, as AppKit reports it.
        var hotSpotX: Double
        var hotSpotY: Double
    }

    /// Flattened (time, x, y) triples, which keeps a ten-minute track to a couple of megabytes.
    var samples: [Double] = []
    var clicks: [Click] = []
    var shapeChanges: [ShapeChange] = []
    var shapes: [String: Shape] = [:]

    var sampleCount: Int { samples.count / 3 }

    func sample(_ index: Int) -> (time: Double, x: Double, y: Double) {
        (samples[index * 3], samples[index * 3 + 1], samples[index * 3 + 2])
    }

    mutating func append(time: Double, x: Double, y: Double) {
        samples.append(contentsOf: [time, x, y])
    }

    static func load(from url: URL) -> CursorTrack? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(CursorTrack.self, from: data)
    }

    func write(to url: URL) throws {
        let data = try JSONEncoder().encode(self)
        try data.write(to: url, options: .atomic)
    }
}

/// The cursor track resampled onto a fixed clock, with the smoothing applied. Built once per
/// smoothing value and then read from the render thread, so it is immutable after `init`.
final class CursorPath: @unchecked Sendable {
    static let rate: Double = 120

    let track: CursorTrack
    let duration: Double
    let smoothing: Double

    private let rawX: [Double]
    private let rawY: [Double]
    private let smoothX: [Double]
    private let smoothY: [Double]
    /// Much slower than the pointer itself; this is what a "follow cursor" zoom looks at.
    private let followX: [Double]
    private let followY: [Double]
    /// Seconds since the pointer last moved, per resampled step.
    private let idleFor: [Double]

    var isEmpty: Bool { track.sampleCount == 0 }

    init(track: CursorTrack, duration: Double, smoothing: Double) {
        self.track = track
        self.duration = max(duration, 0.01)
        self.smoothing = smoothing

        let count = Int((self.duration * Self.rate).rounded(.up)) + 2
        var rawX = [Double](repeating: 0.5, count: count)
        var rawY = [Double](repeating: 0.5, count: count)
        var idle = [Double](repeating: 0, count: count)

        // Resample with linear interpolation between recorded samples.
        let sampleCount = track.sampleCount
        if sampleCount > 0 {
            var cursor = 0
            var lastMoveTime = 0.0
            var lastX = track.sample(0).x
            var lastY = track.sample(0).y
            for step in 0..<count {
                let time = Double(step) / Self.rate
                while cursor + 1 < sampleCount, track.sample(cursor + 1).time <= time {
                    cursor += 1
                }
                let a = track.sample(cursor)
                var x = a.x
                var y = a.y
                if cursor + 1 < sampleCount, time > a.time {
                    let b = track.sample(cursor + 1)
                    let span = max(b.time - a.time, 1e-6)
                    let f = min(max((time - a.time) / span, 0), 1)
                    x = a.x + (b.x - a.x) * f
                    y = a.y + (b.y - a.y) * f
                }
                rawX[step] = x
                rawY[step] = y
                if abs(x - lastX) > 0.0005 || abs(y - lastY) > 0.0005 {
                    lastMoveTime = time
                    lastX = x
                    lastY = y
                }
                idle[step] = time - lastMoveTime
            }
        }

        self.rawX = rawX
        self.rawY = rawY
        idleFor = idle

        // Critically damped spring: no overshoot, frame-rate independent.
        let pointerTau = 0.012 + smoothing * 0.11
        var (sx, sy) = Self.spring(rawX, rawY, timeConstant: pointerTau)

        // Clicks must land exactly where they happened, so the smoothed path is pulled back
        // onto the raw one around every press.
        let pullWindow = 0.18
        for click in track.clicks {
            let first = max(0, Int(((click.time - pullWindow) * Self.rate).rounded(.down)))
            let last = min(count - 1, Int(((click.releaseTime + pullWindow) * Self.rate).rounded(.up)))
            guard first <= last else { continue }
            for step in first...last {
                let time = Double(step) / Self.rate
                let distance: Double
                if time < click.time {
                    distance = click.time - time
                } else if time > click.releaseTime {
                    distance = time - click.releaseTime
                } else {
                    distance = 0
                }
                let weight = Self.smoothstep(1 - distance / pullWindow)
                sx[step] += (rawX[step] - sx[step]) * weight
                sy[step] += (rawY[step] - sy[step]) * weight
            }
        }
        smoothX = sx
        smoothY = sy

        (followX, followY) = Self.spring(rawX, rawY, timeConstant: 0.45)
    }

    // MARK: - Queries

    func position(at time: Double) -> NormalizedPoint {
        sample(smoothX, smoothY, at: time)
    }

    func followPosition(at time: Double) -> NormalizedPoint {
        sample(followX, followY, at: time)
    }

    func idleDuration(at time: Double) -> Double {
        guard !idleFor.isEmpty else { return 0 }
        let index = min(max(Int((time * Self.rate).rounded()), 0), idleFor.count - 1)
        return idleFor[index]
    }

    /// The most recent press at or before `time`, with its age, if it is younger than `within`.
    func recentClick(at time: Double, within: Double) -> (click: CursorTrack.Click, age: Double)? {
        // Clicks are few, so a reverse scan is plenty fast.
        for click in track.clicks.reversed() where click.time <= time {
            let age = time - click.time
            return age <= within ? (click, age) : nil
        }
        return nil
    }

    /// Whether a button is held at `time`.
    func isPressed(at time: Double) -> Bool {
        track.clicks.contains { time >= $0.time && time <= $0.releaseTime }
    }

    func shapeID(at time: Double) -> String? {
        var current: String?
        for change in track.shapeChanges {
            if change.time > time { break }
            current = change.shapeID
        }
        return current ?? track.shapeChanges.first?.shapeID
    }

    // MARK: - Helpers

    private func sample(_ xs: [Double], _ ys: [Double], at time: Double) -> NormalizedPoint {
        guard !xs.isEmpty else { return .center }
        let position = min(max(time * Self.rate, 0), Double(xs.count - 1))
        let index = Int(position)
        let next = min(index + 1, xs.count - 1)
        let f = position - Double(index)
        return NormalizedPoint(
            x: xs[index] + (xs[next] - xs[index]) * f,
            y: ys[index] + (ys[next] - ys[index]) * f
        )
    }

    private static func spring(
        _ xs: [Double],
        _ ys: [Double],
        timeConstant: Double
    ) -> ([Double], [Double]) {
        guard let firstX = xs.first, let firstY = ys.first else { return (xs, ys) }
        let dt = 1 / rate
        // Critically damped second-order system with natural frequency 1/tau.
        let omega = 1 / max(timeConstant, 0.001)
        var x = firstX, y = firstY, vx = 0.0, vy = 0.0
        var outX = xs, outY = ys
        // Sub-steps keep the explicit integration stable for small time constants.
        let substeps = max(1, Int((dt * omega * 4).rounded(.up)))
        let h = dt / Double(substeps)
        for i in 0..<xs.count {
            for _ in 0..<substeps {
                let ax = omega * omega * (xs[i] - x) - 2 * omega * vx
                let ay = omega * omega * (ys[i] - y) - 2 * omega * vy
                vx += ax * h
                vy += ay * h
                x += vx * h
                y += vy * h
            }
            outX[i] = x
            outY[i] = y
        }
        return (outX, outY)
    }

    static func smoothstep(_ value: Double) -> Double {
        let t = min(max(value, 0), 1)
        return t * t * (3 - 2 * t)
    }
}
