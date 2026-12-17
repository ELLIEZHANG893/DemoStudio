import AppKit
import QuartzCore

/// Records where the pointer is, when buttons go down and up, and which pointer shape the system
/// is showing — without any permission prompt.
///
/// It polls device state instead of installing a global event monitor: monitors need the
/// Accessibility privilege, which the App Sandbox denies, whereas the pointer position and button
/// state are free to read.
@MainActor
final class CursorRecorder {
    private static let interval: TimeInterval = 1.0 / 120
    /// Asking AppKit for the current cursor is not free, and shapes change rarely.
    private static let shapeEvery = 4

    private var timer: Timer?
    private var area: CGRect = .zero
    private var package: URL?
    private var tick = 0

    private var samples: [Double] = []
    private var clicks: [CursorTrack.Click] = []
    private var shapeChanges: [CursorTrack.ShapeChange] = []
    private var shapes: [String: CursorTrack.Shape] = [:]
    private var pendingPress: (time: Double, x: Double, y: Double)?
    private var lastPoint: CGPoint?
    private var lastShapeKey: String?

    /// Starts polling. Times are recorded on the host clock and rebased when the recording ends.
    func start(area: CGRect, package: URL) {
        stop()
        self.area = area
        self.package = package
        samples.removeAll()
        clicks.removeAll()
        shapeChanges.removeAll()
        shapes.removeAll()
        pendingPress = nil
        lastPoint = nil
        lastShapeKey = nil
        tick = 0

        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] tick in
            guard let self else {
                tick.invalidate()
                return
            }
            MainActor.assumeIsolated { self.poll() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        poll()
    }

    /// Stops polling and returns the track with times relative to `startHostTime`, the first
    /// video frame.
    func finish(startHostTime: Double, duration: Double) -> CursorTrack {
        let now = CACurrentMediaTime()
        if let press = pendingPress {
            clicks.append(CursorTrack.Click(time: press.time, x: press.x, y: press.y, releaseTime: now))
            pendingPress = nil
        }
        stop()

        var track = CursorTrack()
        track.samples.reserveCapacity(samples.count)
        var index = 0
        while index + 2 < samples.count {
            let time = samples[index] - startHostTime
            if time >= -0.5, time <= duration + 0.5 {
                track.append(time: max(0, time), x: samples[index + 1], y: samples[index + 2])
            }
            index += 3
        }
        track.clicks = clicks.compactMap { click in
            let time = click.time - startHostTime
            guard time >= 0, time <= duration else { return nil }
            return CursorTrack.Click(
                time: time,
                x: click.x,
                y: click.y,
                releaseTime: min(duration, max(time, click.releaseTime - startHostTime))
            )
        }
        track.shapeChanges = shapeChanges.map {
            CursorTrack.ShapeChange(time: max(0, $0.time - startHostTime), shapeID: $0.shapeID)
        }
        track.shapes = shapes
        return track
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func poll() {
        let now = CACurrentMediaTime()
        let location = NSEvent.mouseLocation
        let x = Double(area.width > 0 ? (location.x - area.minX) / area.width : 0.5)
        let y = Double(area.height > 0 ? (location.y - area.minY) / area.height : 0.5)

        if lastPoint != location {
            samples.append(contentsOf: [now, x, y])
            lastPoint = location
        } else if samples.isEmpty {
            samples.append(contentsOf: [now, x, y])
        }

        let isDown = NSEvent.pressedMouseButtons & 0x1 != 0
        if isDown, pendingPress == nil {
            // Clicks on Demo Studio's own controls are not part of the demo.
            if !isOwnWindow(at: location), area.contains(location) {
                pendingPress = (now, x, y)
            }
        } else if !isDown, let press = pendingPress {
            clicks.append(CursorTrack.Click(time: press.time, x: press.x, y: press.y, releaseTime: now))
            pendingPress = nil
        }

        tick += 1
        if tick % Self.shapeEvery == 0 {
            recordShape(at: now)
        }
    }

    private func isOwnWindow(at point: CGPoint) -> Bool {
        NSApp.windows.contains { window in
            window.isVisible && !window.ignoresMouseEvents && window.frame.contains(point)
        }
    }

    // MARK: - Pointer shape

    private func recordShape(at time: Double) {
        guard let cursor = NSCursor.currentSystem else { return }
        let image = cursor.image
        let size = image.size
        guard size.width > 0, size.height > 0 else { return }
        let hot = cursor.hotSpot
        let key = String(format: "%.1f_%.1f_%.1f_%.1f", size.width, size.height, hot.x, hot.y)
        guard key != lastShapeKey else { return }
        lastShapeKey = key

        if shapes[key] == nil, let package, let png = Self.renderPNG(image, scale: 4) {
            let folder = package.appendingPathComponent("cursors", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let name = "cursor-\(shapes.count).png"
            if (try? png.write(to: folder.appendingPathComponent(name))) != nil {
                shapes[key] = CursorTrack.Shape(
                    file: "cursors/\(name)",
                    width: size.width,
                    height: size.height,
                    hotSpotX: hot.x,
                    hotSpotY: hot.y
                )
            }
        }
        if shapes[key] != nil {
            shapeChanges.append(CursorTrack.ShapeChange(time: time, shapeID: key))
        }
    }

    private static func renderPNG(_ image: NSImage, scale: CGFloat) -> Data? {
        let width = Int((image.size.width * scale).rounded(.up))
        let height = Int((image.size.height * scale).rounded(.up))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }
        rep.size = image.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: CGRect(origin: .zero, size: image.size))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }
}
