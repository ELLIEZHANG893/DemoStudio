import CoreGraphics
import Foundation

/// Quick placements. The bubble's actual position is a free-form coordinate; these only compute
/// the well-aligned spots a user would otherwise have to hit by hand.
enum OverlayCorner: String, CaseIterable, Identifiable {
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .topLeft: return "左上"
        case .topRight: return "右上"
        case .bottomLeft: return "左下"
        case .bottomRight: return "右下"
        }
    }
}

/// What the position control shows. `custom` is an indicator rather than a choice: it appears
/// once the bubble has been dragged off a preset.
enum OverlayPositionPreset: Hashable, Identifiable {
    case corner(OverlayCorner)
    case custom

    static let allCases: [OverlayPositionPreset] =
        OverlayCorner.allCases.map(OverlayPositionPreset.corner) + [.custom]

    var id: String {
        switch self {
        case .corner(let corner): return corner.rawValue
        case .custom: return "custom"
        }
    }

    var displayName: String {
        switch self {
        case .corner(let corner): return corner.displayName
        case .custom: return "自定义"
        }
    }
}

enum OverlayShape: String, CaseIterable, Identifiable {
    case circle
    case roundedRectangle

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .circle: return "圆形"
        case .roundedRectangle: return "圆角矩形"
        }
    }

    /// Corner radius for a bubble of the given edge length, in the same unit as `edge`.
    func cornerRadius(forEdge edge: CGFloat) -> CGFloat {
        switch self {
        case .circle: return edge / 2
        case .roundedRectangle: return edge * 0.18
        }
    }
}

/// Where the bubble sits and how it looks.
///
/// All geometry is expressed relative to the *recorded area* rather than the display, so the
/// same numbers work for a full-screen recording and for a hand-picked region.
struct CameraOverlaySettings: Equatable {
    /// Bubble edge length in points. PRD range is 50-300.
    static let minimumSize: Double = 50
    static let maximumSize: Double = 300
    /// How close to the standard margin a drag has to land before it snaps there.
    static let snapThreshold: CGFloat = 20

    var isEnabled: Bool
    var size: Double
    /// Bubble centre as a fraction of the recorded area, origin bottom-left. Storing a
    /// fraction rather than a corner or a pixel offset keeps the position meaningful when the
    /// bubble is resized, the output is rescaled, or the recorded region changes.
    var normalizedCenter: CGPoint
    var shape: OverlayShape
    var hasBorder: Bool
    var hasShadow: Bool
    /// Selfie view convention: what the user sees should match a mirror.
    var isMirrored: Bool
    /// 0…1 soft skin smoothing. Applied in the shared look filter so preview and file match.
    var beautyAmount: Double
    /// 0…1 studio fill light (shadow lift + warm key). Same shared filter as beauty.
    var lightingAmount: Double

    /// The centre here is a stand-in; `RecorderViewModel` snaps it to the bottom-right preset
    /// as soon as it knows how big the recorded area actually is.
    static let `default` = CameraOverlaySettings(
        isEnabled: false,
        size: 180,
        normalizedCenter: CGPoint(x: 0.85, y: 0.15),
        shape: .circle,
        hasBorder: true,
        hasShadow: true,
        isMirrored: true,
        // Mild defaults so turning the camera on already looks polished; both can go to zero.
        beautyAmount: 0.45,
        lightingAmount: 0.4
    )

    static let lookAmountRange: ClosedRange<Double> = 0...1

    // MARK: - Derived metrics

    /// Distance from the bubble to the two nearest edges, in points and proportional to the
    /// bubble so the inset still looks right at every size.
    var marginInPoints: CGFloat {
        max(12, size * 0.14)
    }

    var borderWidthInPoints: CGFloat {
        max(2, size * 0.022)
    }

    var shadowBlurInPoints: CGFloat {
        max(6, size * 0.07)
    }

    /// Capped so the bubble can never be larger than the area it has to sit in, which is
    /// reachable once a small region is selected.
    func edge(inAreaSize areaSize: CGSize) -> CGFloat {
        let limit = max(1, min(areaSize.width, areaSize.height) - 8)
        return min(CGFloat(size), limit)
    }

    // MARK: - Geometry

    /// Bubble frame in points within the recorded area, origin bottom-left.
    func bubbleRect(inAreaSize areaSize: CGSize) -> CGRect {
        let edge = edge(inAreaSize: areaSize)
        let center = CGPoint(
            x: normalizedCenter.x * areaSize.width,
            y: normalizedCenter.y * areaSize.height
        )
        let rect = CGRect(
            x: center.x - edge / 2,
            y: center.y - edge / 2,
            width: edge,
            height: edge
        )
        return clamp(rect, inAreaSize: areaSize)
    }

    /// The same frame in video pixels, which is the space Core Image composites in.
    func bubbleRect(inVideoSize videoSize: CGSize, areaSize: CGSize) -> CGRect {
        let scale = pixelsPerPoint(videoSize: videoSize, areaSize: areaSize)
        let rect = bubbleRect(inAreaSize: areaSize)
        return CGRect(
            x: (rect.minX * scale).rounded(),
            y: (rect.minY * scale).rounded(),
            width: (rect.width * scale).rounded(),
            height: (rect.height * scale).rounded()
        )
    }

    func pixelsPerPoint(videoSize: CGSize, areaSize: CGSize) -> CGFloat {
        areaSize.width > 0 ? videoSize.width / areaSize.width : 1
    }

    // MARK: - Positioning

    /// Snaps a dragged frame onto the standard margin when it lands close to it, so a
    /// hand-placed bubble lines up as neatly as a preset one.
    func snap(rect: CGRect, inAreaSize areaSize: CGSize) -> CGRect {
        var rect = rect
        let margin = marginInPoints
        let threshold = Self.snapThreshold

        if abs(rect.minX - margin) < threshold {
            rect.origin.x = margin
        } else if abs((areaSize.width - rect.maxX) - margin) < threshold {
            rect.origin.x = areaSize.width - margin - rect.width
        }

        if abs(rect.minY - margin) < threshold {
            rect.origin.y = margin
        } else if abs((areaSize.height - rect.maxY) - margin) < threshold {
            rect.origin.y = areaSize.height - margin - rect.height
        }

        return clamp(rect, inAreaSize: areaSize)
    }

    mutating func setCenter(fromRect rect: CGRect, inAreaSize areaSize: CGSize) {
        guard areaSize.width > 0, areaSize.height > 0 else { return }
        normalizedCenter = CGPoint(
            x: rect.midX / areaSize.width,
            y: rect.midY / areaSize.height
        )
    }

    mutating func move(to corner: OverlayCorner, inAreaSize areaSize: CGSize) {
        setCenter(fromRect: rect(for: corner, inAreaSize: areaSize), inAreaSize: areaSize)
    }

    /// The preset the bubble currently sits on, or nil when it has been dragged somewhere else.
    func matchingCorner(inAreaSize areaSize: CGSize) -> OverlayCorner? {
        let current = bubbleRect(inAreaSize: areaSize)
        return OverlayCorner.allCases.first { corner in
            let target = clamp(rect(for: corner, inAreaSize: areaSize), inAreaSize: areaSize)
            return abs(target.midX - current.midX) < 1 && abs(target.midY - current.midY) < 1
        }
    }

    private func rect(for corner: OverlayCorner, inAreaSize areaSize: CGSize) -> CGRect {
        let edge = edge(inAreaSize: areaSize)
        let margin = marginInPoints

        let x: CGFloat
        let y: CGFloat
        switch corner {
        case .topLeft:
            x = margin
            y = areaSize.height - edge - margin
        case .topRight:
            x = areaSize.width - edge - margin
            y = areaSize.height - edge - margin
        case .bottomLeft:
            x = margin
            y = margin
        case .bottomRight:
            x = areaSize.width - edge - margin
            y = margin
        }
        return CGRect(x: x, y: y, width: edge, height: edge)
    }

    private func clamp(_ rect: CGRect, inAreaSize areaSize: CGSize) -> CGRect {
        var rect = rect
        rect.origin.x = min(max(0, rect.origin.x), max(0, areaSize.width - rect.width))
        rect.origin.y = min(max(0, rect.origin.y), max(0, areaSize.height - rect.height))
        return rect
    }
}
