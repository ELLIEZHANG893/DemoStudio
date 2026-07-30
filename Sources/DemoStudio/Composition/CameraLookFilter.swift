import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// Soft beauty and studio-style lighting for the camera bubble.
///
/// Kept as pure Core Image so the on-screen preview and the baked recording share one path.
/// Amounts are 0…1; zero short-circuits so an untouched look costs nothing.
enum CameraLookFilter {
    /// Softens skin by blending a mild blur back over the original, then lifts midtones slightly
    /// so faces do not go muddy. Stronger amounts stay well below the plastic-filter look.
    static func applyBeauty(_ image: CIImage, amount: Double) -> CIImage {
        let amount = clamp01(amount)
        guard amount > 0.001 else { return image }

        let radius = 1.2 + amount * 4.5
        let blurred = image
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
            .cropped(to: image.extent)

        // Keep most of the original so edges and eyes stay sharp; only a fraction of the blur
        // lands on the face.
        let mix = 0.18 + amount * 0.42
        let smoothed = blurred.applyingFilter("CIDissolveTransition", parameters: [
            kCIInputTargetImageKey: image,
            kCIInputTimeKey: NSNumber(value: 1.0 - mix)
        ])

        // A touch of highlight recovery after smoothing, otherwise skin can look flat.
        return smoothed.applyingFilter("CIHighlightShadowAdjust", parameters: [
            "inputHighlightAmount": 1.0 - amount * 0.15,
            "inputShadowAmount": amount * 0.12
        ])
    }

    /// Studio fill light: lift shadows, add a soft warm key, and a faint radial glow so the
    /// face reads as lit rather than merely brightened.
    static func applyLighting(_ image: CIImage, amount: Double) -> CIImage {
        let amount = clamp01(amount)
        guard amount > 0.001 else { return image }

        var lit = image.applyingFilter("CIHighlightShadowAdjust", parameters: [
            "inputHighlightAmount": 1.0,
            "inputShadowAmount": amount * 0.55
        ])

        lit = lit.applyingFilter("CIColorControls", parameters: [
            kCIInputBrightnessKey: amount * 0.06,
            kCIInputContrastKey: 1.0 + amount * 0.08,
            kCIInputSaturationKey: 1.0 + amount * 0.12
        ])

        // Slight warmth, like a ring light rather than a cold LED panel.
        lit = lit.applyingFilter("CITemperatureAndTint", parameters: [
            "inputNeutral": CIVector(x: 6500 + amount * 900, y: amount * 80),
            "inputTargetNeutral": CIVector(x: 6500, y: 0)
        ])

        if let glow = softKeyLight(over: lit, amount: amount) {
            lit = glow
        }

        return lit
    }

    static func apply(_ image: CIImage, beauty: Double, lighting: Double) -> CIImage {
        // Lighting first so beauty smooths the relit skin rather than the raw shadows.
        var output = applyLighting(image, amount: lighting)
        output = applyBeauty(output, amount: beauty)
        return output
    }

    // MARK: - Helpers

    /// A soft centred glow screened over the face — the cheap stand-in for a ring light.
    private static func softKeyLight(over image: CIImage, amount: Double) -> CIImage? {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return nil }

        let centre = CIVector(
            x: extent.midX,
            y: extent.midY + extent.height * 0.08
        )
        let radius0 = min(extent.width, extent.height) * 0.15
        let radius1 = min(extent.width, extent.height) * (0.55 + amount * 0.2)

        let gradient = CIFilter.radialGradient()
        gradient.center = CGPoint(x: centre.x, y: centre.y)
        gradient.radius0 = Float(radius0)
        gradient.radius1 = Float(radius1)
        gradient.color0 = CIColor(red: 1, green: 0.96, blue: 0.9, alpha: CGFloat(0.22 * amount))
        gradient.color1 = CIColor(red: 1, green: 0.96, blue: 0.9, alpha: 0)

        guard let light = gradient.outputImage?.cropped(to: extent) else { return nil }
        return light.applyingFilter("CIScreenBlendMode", parameters: [
            kCIInputBackgroundImageKey: image
        ])
    }

    private static func clamp01(_ value: Double) -> Double {
        min(1, max(0, value))
    }
}
