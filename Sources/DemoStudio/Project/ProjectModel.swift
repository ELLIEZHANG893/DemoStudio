import CoreGraphics
import Foundation

// MARK: - Basic value types

/// A point inside the recorded area, as fractions of its width and height with the origin at the
/// bottom-left — the same convention as AppKit and Core Image, so no axis ever has to be flipped.
struct NormalizedPoint: Codable, Equatable, Hashable {
    var x: Double
    var y: Double

    static let center = NormalizedPoint(x: 0.5, y: 0.5)

    var cgPoint: CGPoint { CGPoint(x: x, y: y) }
}

struct RGBAColor: Codable, Equatable, Hashable {
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double = 1

    static let white = RGBAColor(red: 1, green: 1, blue: 1)
    static let black = RGBAColor(red: 0, green: 0, blue: 0)

    init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    init(hex: UInt32) {
        red = Double((hex >> 16) & 0xFF) / 255
        green = Double((hex >> 8) & 0xFF) / 255
        blue = Double(hex & 0xFF) / 255
        alpha = 1
    }

    var cgColor: CGColor {
        CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }
}

// MARK: - Background

enum BackgroundKind: String, Codable, CaseIterable, Identifiable {
    case wallpaper
    case solid
    case image
    case none

    var id: String { rawValue }
}

struct BackgroundStyle: Codable, Equatable {
    var kind: BackgroundKind = .wallpaper
    /// One of `WallpaperPreset.all`.
    var wallpaperID: String = WallpaperPreset.defaultID
    var solidColor = RGBAColor(hex: 0x1E1F24)
    /// Path inside the project package, so a moved project keeps its background.
    var imageFile: String?
    /// Distance between the canvas edge and the recording, in pixels of a 1080p canvas.
    var padding: Double = 84
    /// Corner radius of the recording, in pixels of a 1080p canvas.
    var cornerRadius: Double = 18
    /// 0…1.
    var shadow: Double = 0.7

    static let paddingRange: ClosedRange<Double> = 0...220
    static let cornerRange: ClosedRange<Double> = 0...60
}

// MARK: - Cursor

enum ClickEffect: String, Codable, CaseIterable, Identifiable {
    case none
    case ripple
    case pulse

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return "无"
        case .ripple: return "波纹"
        case .pulse: return "光圈"
        }
    }
}

enum CursorAppearance: String, Codable, CaseIterable, Identifiable {
    /// The shapes the system showed while recording (arrow, I-beam, hand …).
    case system
    /// Always the arrow, which reads best when the pointer is the hero of the video.
    case arrow

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "跟随系统形状"
        case .arrow: return "统一箭头"
        }
    }
}

struct CursorStyle: Codable, Equatable {
    var isVisible = true
    /// Multiplier on the real on-screen size.
    var size: Double = 1.6
    /// 0 follows the raw path, 1 is very floaty.
    var smoothing: Double = 0.55
    var hidesWhenIdle = true
    var idleDelay: Double = 2.5
    var clickEffect: ClickEffect = .ripple
    var clickColor = RGBAColor(hex: 0x6C5CE7)
    var appearance: CursorAppearance = .system

    static let sizeRange: ClosedRange<Double> = 0.8...4
}

// MARK: - Zoom

enum ZoomFocusMode: String, Codable, CaseIterable, Identifiable {
    case followCursor
    case manual

    var id: String { rawValue }

    var title: String {
        switch self {
        case .followCursor: return "跟随光标"
        case .manual: return "固定位置"
        }
    }
}

struct ZoomSegment: Codable, Equatable, Identifiable {
    var id = UUID()
    /// Source time the zoom starts animating in.
    var start: Double
    /// Source time the zoom is fully back out.
    var end: Double
    var scale: Double
    var focusMode: ZoomFocusMode = .followCursor
    var manualFocus: NormalizedPoint = .center
    /// Produced by the click analysis rather than placed by hand. Regenerating only replaces
    /// these, so a hand-made zoom survives.
    var isAutomatic = false

    var duration: Double { end - start }

    static let minimumDuration: Double = 0.6
    static let scaleRange: ClosedRange<Double> = 1.1...4
}

enum ZoomSpeed: String, Codable, CaseIterable, Identifiable {
    case slow
    case medium
    case fast

    var id: String { rawValue }

    var title: String {
        switch self {
        case .slow: return "舒缓"
        case .medium: return "适中"
        case .fast: return "利落"
        }
    }

    /// Seconds spent easing in and out.
    var transition: Double {
        switch self {
        case .slow: return 1.0
        case .medium: return 0.7
        case .fast: return 0.45
        }
    }
}

struct ZoomStyle: Codable, Equatable {
    var defaultScale: Double = 1.8
    var speed: ZoomSpeed = .medium
}

// MARK: - Camera

struct CameraLayout: Codable, Equatable {
    var isVisible = true
    var corner: OverlayCorner = .bottomRight
    /// Bubble edge as a fraction of the canvas height.
    var size: Double = 0.24
    var shape: OverlayShape = .circle
    var isMirrored = true
    var hasBorder = false
    var hasShadow = true
    var beauty: Double = 0.35
    var lighting: Double = 0.3

    static let sizeRange: ClosedRange<Double> = 0.12...0.5
}

// MARK: - Captions

struct CaptionStyle: Codable, Equatable {
    var isVisible = true
    /// Point size on a 1080p canvas.
    var fontSize: Double = 40
    var language: SubtitleLanguage = .automatic

    static let fontRange: ClosedRange<Double> = 24...72
}

// MARK: - Edit state

/// Everything the user can change after recording. The media files are never touched; the
/// preview and the exporter both render from this.
struct EditState: Codable, Equatable {
    var trimStart: Double = 0
    /// nil means the end of the recording.
    var trimEnd: Double?
    var background = BackgroundStyle()
    var cursor = CursorStyle()
    var zoom = ZoomStyle()
    var zoomSegments: [ZoomSegment] = []
    var camera = CameraLayout()
    var captions: [SubtitleSegment] = []
    var captionStyle = CaptionStyle()
}

// MARK: - Manifest

struct ScreenAsset: Codable, Equatable {
    var file: String
    var pixelWidth: Int
    var pixelHeight: Int
    /// Recorded area in points, which is the space the cursor and the camera are measured in.
    var pointWidth: Double
    var pointHeight: Double
    var frameRate: Int
    var hasAudio: Bool
    /// When true the system pointer is already in the pixels and no cursor is drawn on top.
    var cursorIsBakedIn: Bool
}

struct CameraAsset: Codable, Equatable {
    var file: String
    /// Seconds after the start of the screen recording that the first camera frame belongs to.
    var offset: Double
    /// A narration recorded in the editor carries its own voice track.
    var hasAudio: Bool
}

struct ProjectManifest: Codable, Equatable {
    static let currentFormat = 1

    var format = ProjectManifest.currentFormat
    var name: String
    var createdAt: Date
    var duration: Double
    var screen: ScreenAsset
    var camera: CameraAsset?
    var cursorFile: String?
    var edit = EditState()

    var effectiveTrimEnd: Double {
        min(edit.trimEnd ?? duration, duration)
    }
}

// MARK: - Codable conformances for types shared with recording

extension OverlayCorner: Codable {}
extension OverlayShape: Codable {}
extension SubtitleLanguage: Codable {}
