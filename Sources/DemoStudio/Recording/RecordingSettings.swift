import CoreGraphics
import CoreMedia
import Foundation

/// Longest-edge targets, so the preset works for both landscape and portrait displays.
enum ResolutionPreset: String, CaseIterable, Identifiable {
    case native
    case fullHD
    case twoK
    case fourK

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .native: return "跟随屏幕"
        case .fullHD: return "1080p"
        case .twoK: return "2K"
        case .fourK: return "4K"
        }
    }

    /// `nil` keeps the display's native pixel size.
    var maxLongEdge: Int? {
        switch self {
        case .native: return nil
        case .fullHD: return 1920
        case .twoK: return 2560
        case .fourK: return 3840
        }
    }
}

enum FrameRatePreset: Int, CaseIterable, Identifiable {
    case fps30 = 30
    case fps60 = 60

    var id: Int { rawValue }
    var displayName: String { "\(rawValue) fps" }
    var minimumFrameInterval: CMTime { CMTime(value: 1, timescale: CMTimeScale(rawValue)) }
}

struct RecordingSettings: Equatable {
    var resolution: ResolutionPreset
    var frameRate: FrameRatePreset
    /// nil records the whole display.
    var region: CaptureRegion?
    var window: CaptureWindow?

    static let `default` = RecordingSettings(
        resolution: .native,
        frameRate: .fps60,
        region: nil,
        window: nil
    )

    /// ScreenCaptureKit source size. Scales the native pixels down to the selected limit while
    /// preserving the source aspect ratio.
    func capturePixelSize(forNativePixelSize native: CGSize) -> CGSize {
        let longEdge = max(native.width, native.height)
        guard longEdge > 0 else { return CGSize(width: 1920, height: 1080) }

        var width = native.width
        var height = native.height

        if let target = maxLongEdgeAsDouble, longEdge > target {
            let scale = target / longEdge
            width = (native.width * scale).rounded()
            height = (native.height * scale).rounded()
        }

        return CGSize(width: makeEven(width), height: makeEven(height))
    }

    /// Export canvas is always landscape 16:9. The captured screen is fitted inside it by the
    /// compositor, with the selected background filling the remaining space.
    func outputPixelSize(forNativePixelSize native: CGSize) -> CGSize {
        let sourceLongEdge = max(native.width, native.height)
        guard sourceLongEdge > 0 else { return CGSize(width: 1920, height: 1080) }

        let targetLongEdge = maxLongEdgeAsDouble ?? sourceLongEdge
        let width = min(sourceLongEdge, targetLongEdge)
        let height = width * 9 / 16
        return CGSize(width: makeEven(width), height: makeEven(height))
    }

    /// Screen content compresses well, but demos are full of text that must stay legible,
    /// so budget generously and clamp to a sane range.
    func averageBitRate(forOutputPixelSize size: CGSize) -> Int {
        let pixelsPerSecond = size.width * size.height * Double(frameRate.rawValue)
        let estimate = Int(pixelsPerSecond * 0.1)
        return min(max(estimate, 8_000_000), 120_000_000)
    }

    private var maxLongEdgeAsDouble: Double? {
        resolution.maxLongEdge.map(Double.init)
    }

    private func makeEven(_ value: Double) -> Double {
        let rounded = max(2, Int(value.rounded()))
        return Double(rounded % 2 == 0 ? rounded : rounded - 1)
    }
}
