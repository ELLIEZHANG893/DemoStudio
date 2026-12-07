import CoreGraphics
import Foundation

enum BackgroundPreset: String, CaseIterable, Identifiable {
    case warm
    case lilac
    case ocean
    case custom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .warm: return "暖色渐变"
        case .lilac: return "柔和紫色"
        case .ocean: return "海蓝渐变"
        case .custom: return "自定义图片"
        }
    }
}

struct BackgroundSettings: Equatable {
    var isEnabled = true
    var preset: BackgroundPreset = .warm
    var customImagePath: String?

    static let `default` = BackgroundSettings()

    var summary: String {
        guard isEnabled else { return "关闭" }
        if preset == .custom, customImagePath != nil { return "自定义图片" }
        return preset.displayName
    }
}
