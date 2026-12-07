import Foundation

/// One decision per screen, walked through in order.
///
/// The window is sized to its content and cannot be resized or scrolled, so every setting on one
/// page grows the window past the bottom of the display and puts the record button out of reach.
enum SetupStep: Int, CaseIterable, Identifiable {
    case scope
    case background
    case camera
    case zoom
    case audio
    case subtitles

    var id: Int { rawValue }

    /// 1-based, for display.
    var number: Int { rawValue + 1 }

    var title: String {
        switch self {
        case .scope: return "录制范围"
        case .background: return "画面背景"
        case .camera: return "摄像头画中画"
        case .zoom: return "点击放大跟随"
        case .audio: return "音频"
        case .subtitles: return "AI 字幕"
        }
    }

    var isFirst: Bool { self == Self.allCases.first }
    var isLast: Bool { self == Self.allCases.last }

    var next: SetupStep? { SetupStep(rawValue: rawValue + 1) }
    var previous: SetupStep? { SetupStep(rawValue: rawValue - 1) }
}
