import CoreGraphics
import Foundation

/// An original, procedurally drawn background: a base colour with a few soft colour blobs,
/// which gives the warm abstract "wallpaper" look without shipping any image assets.
struct WallpaperPreset: Identifiable, Equatable {
    struct Blob: Equatable {
        /// Centre as a fraction of the canvas, origin bottom-left.
        var center: CGPoint
        /// Radius as a fraction of the canvas width.
        var radius: CGFloat
        var color: RGBAColor
    }

    var id: String
    var name: String
    var base: RGBAColor
    var blobs: [Blob]
    /// Dark wallpapers get a lighter shadow so the window does not disappear into them.
    var isDark = false

    static let defaultID = "apricot"

    static func preset(id: String) -> WallpaperPreset {
        all.first { $0.id == id } ?? all[0]
    }

    static let all: [WallpaperPreset] = [
        WallpaperPreset(
            id: "apricot", name: "杏桃",
            base: RGBAColor(hex: 0xF6C9A8),
            blobs: [
                Blob(center: CGPoint(x: 0.05, y: 0.95), radius: 0.65, color: RGBAColor(hex: 0xFFE3B8)),
                Blob(center: CGPoint(x: 0.95, y: 0.1), radius: 0.7, color: RGBAColor(hex: 0xC98BB0)),
                Blob(center: CGPoint(x: 0.75, y: 0.85), radius: 0.45, color: RGBAColor(hex: 0xF4A28C))
            ]
        ),
        WallpaperPreset(
            id: "lavender", name: "薰衣草",
            base: RGBAColor(hex: 0xCFC6F5),
            blobs: [
                Blob(center: CGPoint(x: 0.1, y: 0.1), radius: 0.7, color: RGBAColor(hex: 0x8E8CE8)),
                Blob(center: CGPoint(x: 0.9, y: 0.9), radius: 0.6, color: RGBAColor(hex: 0xF3D7F4)),
                Blob(center: CGPoint(x: 0.85, y: 0.2), radius: 0.4, color: RGBAColor(hex: 0xB7A6F0))
            ]
        ),
        WallpaperPreset(
            id: "lagoon", name: "海湾",
            base: RGBAColor(hex: 0x7FC4D8),
            blobs: [
                Blob(center: CGPoint(x: 0.0, y: 0.0), radius: 0.8, color: RGBAColor(hex: 0x2F5F9E)),
                Blob(center: CGPoint(x: 1.0, y: 1.0), radius: 0.6, color: RGBAColor(hex: 0xB9EBE0)),
                Blob(center: CGPoint(x: 0.7, y: 0.3), radius: 0.35, color: RGBAColor(hex: 0x58A8C9))
            ]
        ),
        WallpaperPreset(
            id: "matcha", name: "抹茶",
            base: RGBAColor(hex: 0xC9E4B8),
            blobs: [
                Blob(center: CGPoint(x: 0.1, y: 0.9), radius: 0.6, color: RGBAColor(hex: 0xF1F5C8)),
                Blob(center: CGPoint(x: 0.9, y: 0.05), radius: 0.7, color: RGBAColor(hex: 0x6FAE8C)),
                Blob(center: CGPoint(x: 0.6, y: 0.6), radius: 0.3, color: RGBAColor(hex: 0xA8D5A2))
            ]
        ),
        WallpaperPreset(
            id: "rose", name: "玫瑰",
            base: RGBAColor(hex: 0xF5B8C4),
            blobs: [
                Blob(center: CGPoint(x: 0.95, y: 0.95), radius: 0.6, color: RGBAColor(hex: 0xFFE0D2)),
                Blob(center: CGPoint(x: 0.05, y: 0.05), radius: 0.75, color: RGBAColor(hex: 0xD3668C)),
                Blob(center: CGPoint(x: 0.3, y: 0.8), radius: 0.35, color: RGBAColor(hex: 0xF7A7B5))
            ]
        ),
        WallpaperPreset(
            id: "sky", name: "晴空",
            base: RGBAColor(hex: 0xBFD9F6),
            blobs: [
                Blob(center: CGPoint(x: 0.1, y: 0.9), radius: 0.7, color: RGBAColor(hex: 0xF5F9FF)),
                Blob(center: CGPoint(x: 0.95, y: 0.05), radius: 0.7, color: RGBAColor(hex: 0x5D8FE0)),
                Blob(center: CGPoint(x: 0.65, y: 0.75), radius: 0.35, color: RGBAColor(hex: 0x9CC3F2))
            ]
        ),
        WallpaperPreset(
            id: "dusk", name: "暮色",
            base: RGBAColor(hex: 0x2B2540),
            blobs: [
                Blob(center: CGPoint(x: 0.0, y: 1.0), radius: 0.7, color: RGBAColor(hex: 0x6A3F8F)),
                Blob(center: CGPoint(x: 1.0, y: 0.0), radius: 0.7, color: RGBAColor(hex: 0xC2557A)),
                Blob(center: CGPoint(x: 0.8, y: 0.9), radius: 0.4, color: RGBAColor(hex: 0x3B3E8C))
            ],
            isDark: true
        ),
        WallpaperPreset(
            id: "graphite", name: "石墨",
            base: RGBAColor(hex: 0x1B1D22),
            blobs: [
                Blob(center: CGPoint(x: 0.15, y: 0.9), radius: 0.7, color: RGBAColor(hex: 0x3A3F4B)),
                Blob(center: CGPoint(x: 0.9, y: 0.1), radius: 0.6, color: RGBAColor(hex: 0x2A2E37))
            ],
            isDark: true
        )
    ]
}

/// Solid colours offered next to the colour well.
enum SolidSwatch {
    static let all: [RGBAColor] = [
        RGBAColor(hex: 0x111216),
        RGBAColor(hex: 0xF4F1EC),
        RGBAColor(hex: 0x6C5CE7),
        RGBAColor(hex: 0x00B894),
        RGBAColor(hex: 0xFF7675),
        RGBAColor(hex: 0xFDCB6E)
    ]
}
