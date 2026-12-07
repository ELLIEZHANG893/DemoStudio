import AppKit
import CoreImage
import CoreVideo
import Foundation

/// Shows the frames that are being written, including the live zoom and camera composition.
/// The window is excluded from ScreenCaptureKit so it cannot recursively appear in the recording.
final class LivePreviewWindow: NSWindow {
    private let preview = NSImageView(frame: .zero)
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var lastFrameTime: TimeInterval = 0

    init() {
        super.init(
            contentRect: CGRect(x: 0, y: 0, width: 480, height: 270),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )

        title = "录制画面预览"
        isReleasedWhenClosed = false
        isRestorable = false
        isOpaque = true
        backgroundColor = .black
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        sharingType = .none
        preview.imageScaling = .scaleProportionallyUpOrDown
        preview.wantsLayer = true
        preview.layer?.backgroundColor = NSColor.black.cgColor
        contentView = preview
        center()
    }

    var captureWindowID: CGWindowID { CGWindowID(windowNumber) }

    /// Converts at a capped rate to keep preview work from competing with the recording writer.
    func display(_ pixelBuffer: CVPixelBuffer) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastFrameTime >= 1.0 / 20 else { return }
        lastFrameTime = now

        let image = CIImage(cvPixelBuffer: pixelBuffer)
        guard let cgImage = context.createCGImage(image, from: image.extent) else { return }
        let nsImage = NSImage(
            cgImage: cgImage,
            size: NSSize(width: image.extent.width, height: image.extent.height)
        )

        DispatchQueue.main.async { [weak self] in
            self?.preview.image = nsImage
        }
    }
}
