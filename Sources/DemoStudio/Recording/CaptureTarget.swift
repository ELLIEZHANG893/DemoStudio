import AppKit
import CoreGraphics
import Foundation

/// What to record. Every rectangle is in global AppKit coordinates (origin at the bottom-left of
/// the primary display, y up).
enum CaptureTarget: Equatable {
    case display(CGDirectDisplayID)
    case window(CaptureWindow)
    case region(display: CGDirectDisplayID, rect: CGRect)

    var displayID: CGDirectDisplayID? {
        switch self {
        case .display(let id): return id
        case .region(let id, _): return id
        case .window: return nil
        }
    }

    /// The recorded area on screen.
    var areaRect: CGRect {
        switch self {
        case .display(let id): return NSScreen.screen(for: id)?.frame ?? .zero
        case .window(let window): return window.frame
        case .region(_, let rect): return rect
        }
    }

    var title: String {
        switch self {
        case .display(let id):
            let name = NSScreen.screen(for: id)?.localizedName ?? "显示器"
            return NSScreen.screens.count > 1 ? name : "整个屏幕"
        case .window(let window): return window.displayName
        case .region(_, let rect): return "区域 \(Int(rect.width))×\(Int(rect.height))"
        }
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
            ?? CGMainDisplayID()
    }

    static func screen(for displayID: CGDirectDisplayID) -> NSScreen? {
        screens.first { $0.displayID == displayID }
    }

    /// The screen under the pointer, which is where the user is looking.
    static var underMouse: NSScreen? {
        let location = NSEvent.mouseLocation
        return screens.first { NSMouseInRect(location, $0.frame, false) } ?? main
    }

    /// Height of the primary display, needed to flip between CoreGraphics global coordinates
    /// (top-left origin) and AppKit ones (bottom-left origin).
    static var primaryHeight: CGFloat {
        screens.first?.frame.height ?? 0
    }

    static func appKitRect(fromGlobalCG rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }
}
