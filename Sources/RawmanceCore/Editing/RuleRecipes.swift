import Foundation
import CoreGraphics

/// The "no AI" editor: a professional starting point per scene type, adjusted from the measured
/// statistics (harsh light, clipping, high ISO, colour cast, faces). This is what every photo gets
/// when AI is off, and what an AI answer falls back to when a call fails.
public enum RuleRecipes {
    public static func recipe(for a: SceneAnalysis, style override: EditStyle? = nil, autoStraighten: Bool = true) -> EditRecipe {
        var r = EditRecipe()
        r.scene = sceneDescription(a)

        switch a.category {
        case .sports:
            r.style = .vivid
            r.contrast = 12; r.clarity = 25; r.vibrance = 20; r.sharpen = 45; r.shadows = 20; r.highlights = -25
        case .portrait:
            r.style = .soft
            r.contrast = -4; r.clarity = 0; r.vibrance = 8; r.saturation = -4; r.shadows = 18; r.highlights = -20
            r.sharpen = 20; r.temperature = 150; r.vignette = 15; r.exposure = 0.1
        case .people:
            r.style = .natural
            r.contrast = 6; r.clarity = 10; r.vibrance = 12; r.shadows = 20; r.highlights = -20; r.sharpen = 30
        case .landscape:
            r.style = .vivid
            r.contrast = 12; r.clarity = 30; r.vibrance = 30; r.saturation = 4; r.highlights = -40; r.shadows = 25
            r.sharpen = 35; r.vignette = 10
        case .sunset:
            r.style = .vivid
            r.temperature = 350; r.contrast = 14; r.vibrance = 30; r.saturation = 6; r.highlights = -45; r.shadows = 15
            r.clarity = 15; r.vignette = 15; r.exposure = -0.15
        case .night:
            r.style = .natural
            r.contrast = 10; r.highlights = -40; r.shadows = 10; r.clarity = 10; r.vibrance = 12; r.noiseReduction = 45
            r.sharpen = 15; r.exposure = -0.1
        case .indoor:
            r.style = .natural
            r.contrast = 6; r.shadows = 22; r.highlights = -25; r.vibrance = 10; r.clarity = 10; r.sharpen = 25
        case .food:
            r.style = .vivid
            r.temperature = 200; r.contrast = 10; r.vibrance = 25; r.clarity = 20; r.shadows = 15; r.highlights = -15
            r.sharpen = 35; r.exposure = 0.15
        case .architecture:
            r.style = .dramatic
            r.contrast = 14; r.clarity = 35; r.vibrance = 8; r.highlights = -35; r.shadows = 25; r.sharpen = 40
        case .wildlife:
            r.style = .natural
            r.contrast = 10; r.clarity = 25; r.vibrance = 18; r.highlights = -25; r.shadows = 15; r.sharpen = 50
        case .macro:
            r.style = .vivid
            r.contrast = 8; r.clarity = 20; r.vibrance = 25; r.highlights = -20; r.shadows = 10; r.sharpen = 40
            r.vignette = 12
        case .general:
            r.style = .natural
            r.contrast = 8; r.clarity = 15; r.vibrance = 15; r.highlights = -25; r.shadows = 15; r.sharpen = 30
        }

        // Harsh light: lots of clipping on both ends → open the shadows, pull the highlights.
        if a.clipHigh > 0.02 { r.highlights -= min(35, a.clipHigh * 600) }
        if a.clipLow > 0.05 { r.shadows += min(25, a.clipLow * 200) }
        if let ev = a.lightEV, ev >= 14, a.category != .sunset { r.shadows += 8; r.highlights -= 8 }

        // Already very saturated → hold back on colour.
        if a.meanSaturation > 0.5 { r.vibrance *= 0.4; r.saturation = min(r.saturation, 0) }

        // Noise reduction from ISO.
        if let iso = a.iso {
            let nr: Double = iso >= 12800 ? 70 : iso >= 6400 ? 55 : iso >= 3200 ? 40 : iso >= 1600 ? 25 : iso >= 800 ? 12 : 0
            r.noiseReduction = max(r.noiseReduction, nr)
            if iso >= 3200 { r.sharpen *= 0.6; r.clarity *= 0.7 }
        }

        // White balance: measured per photo on its near-grey pixels at render time. Sunsets keep most
        // of their warmth, night and food shots part of their mood.
        switch a.category {
        case .sunset: r.autoWhiteBalance = 25
        case .night: r.autoWhiteBalance = 45
        case .food: r.autoWhiteBalance = 55
        case .portrait, .people: r.autoWhiteBalance = 70
        default: r.autoWhiteBalance = 80
        }

        // Tone: per-photo black/white points and shadow opening (gentler at night, where dark is right).
        r.autoTone = a.category == .night ? 30 : a.category == .sunset ? 50 : 70
        // Flat, low-contrast light (overcast, haze) gets more contrast; harsh light gets less.
        let range = a.p99 - a.p01
        if range < 0.65 { r.contrast += min(10, (0.65 - range) * 40); r.dehaze = max(r.dehaze, min(20, (0.65 - range) * 60)) }
        if a.clipHigh > 0.03 && a.clipLow > 0.03 { r.contrast -= 6 }

        // Bright sky / harsh sun: bring clouds back without darkening the ground.
        let outdoor: Set<SceneCategory> = [.landscape, .sunset, .architecture, .general, .sports, .wildlife, .people]
        let harsh = a.clipHigh > 0.004 || a.p99 > 0.97 || (a.lightEV ?? 0) >= 13
        if outdoor.contains(a.category), harsh {
            r.skyRecovery = min(85, 35 + a.clipHigh * 2500 + max(0, (a.lightEV ?? 12) - 13) * 8)
        }

        // Sharpening adapted to how soft the photo is (variance of Laplacian: low = soft), and kept
        // to edges so skies, skin and noise stay smooth.
        if a.sharpness < 60 { r.sharpen += 15 } else if a.sharpness < 120 { r.sharpen += 8 } else if a.sharpness > 600 { r.sharpen *= 0.8 }
        r.sharpenMasking = a.category == .portrait || a.category == .people ? 70 : a.category == .landscape ? 35 : 50
        if let iso = a.iso, iso >= 1600 { r.sharpenMasking = max(r.sharpenMasking, 65) }
        if a.chromaticAberration > 0.22 {
            r.defringe = min(75, ((a.chromaticAberration - 0.18) * 140).rounded())
        }

        if let override { applyStyle(override, to: &r) }

        if autoStraighten { r.straighten = straightenAngle(for: a) }
        r.source = "Rules"
        return r.clamped()
    }

    /// Built-in warmth and tint offset associated with a look style, so switching looks in the
    /// editor replaces the previous look's offset instead of accumulating infinitely.
    public static func styleWarmthTint(_ style: EditStyle) -> (warmth: Double, tint: Double) {
        switch style {
        case .film: return (200, 0)
        case .golden: return (300, 0)
        case .nordic: return (-300, 0)
        default:
            if let t = LookCatalog.def(style)?.tweak { return (t.warmth, t.tint) }
            return (0, 0)
        }
    }

    /// Re-targets a recipe to a different look, keeping its corrective parts.
    public static func applyStyle(_ style: EditStyle, to r: inout EditRecipe) {
        guard style != r.style else { return }
        let oldOffset = styleWarmthTint(r.style)
        r.temperature -= oldOffset.warmth
        r.tint -= oldOffset.tint
        if r.style.family == .gallery { GalleryLooks.remove(r.style, from: &r) }
        r.style = style
        switch style {
        case .natural:
            r.contrast = min(r.contrast, 8); r.vibrance = min(r.vibrance, 15); r.saturation = min(r.saturation, 0)
            r.clarity = min(r.clarity, 15); r.vignette = min(r.vignette, 8)
        case .vivid:
            r.contrast = max(r.contrast, 12); r.vibrance = max(r.vibrance, 28); r.saturation = max(r.saturation, 4)
            r.clarity = max(r.clarity, 20)
        case .dramatic:
            r.contrast = max(r.contrast, 20); r.clarity = max(r.clarity, 40); r.vibrance = min(max(r.vibrance, 5), 15)
            r.saturation = -8; r.highlights = min(r.highlights, -40); r.shadows = min(r.shadows, 15)
            r.vignette = max(r.vignette, 25); r.exposure = min(r.exposure, -0.2)
        case .soft:
            r.contrast = min(r.contrast, -6); r.clarity = 0; r.vibrance = min(r.vibrance, 10); r.saturation = -4
            r.shadows = max(r.shadows, 20); r.highlights = min(r.highlights, -20); r.exposure = max(r.exposure, 0.1)
            r.sharpen = min(r.sharpen, 25)
        case .film:
            r.contrast = 4; r.clarity = min(r.clarity, 10); r.vibrance = 0; r.saturation = -12
            r.temperature += 200; r.vignette = max(r.vignette, 18)
        case .bw, .sepia, .selenium, .infrared:
            r.contrast = max(r.contrast, 18); r.clarity = max(r.clarity, 25); r.vibrance = 0; r.saturation = 0
            r.vignette = max(r.vignette, 15)
        case .cinematic:
            r.contrast = max(r.contrast, 10); r.clarity = max(r.clarity, 20); r.vibrance = min(max(r.vibrance, 10), 25)
            r.saturation = min(r.saturation, 0); r.highlights = min(r.highlights, -30); r.vignette = max(r.vignette, 20)
        case .golden:
            r.temperature += 300; r.vibrance = max(r.vibrance, 20); r.shadows = max(r.shadows, 10)
        case .nordic:
            r.temperature -= 300; r.vibrance = min(r.vibrance, 10); r.clarity = max(r.clarity, 15)
        case .portra:
            r.contrast = min(r.contrast, 4); r.clarity = min(r.clarity, 10); r.vibrance = min(r.vibrance, 12)
            r.shadows = max(r.shadows, 15); r.sharpen = min(r.sharpen, 30)
        case .moody:
            r.contrast = max(r.contrast, 8); r.clarity = max(r.clarity, 25); r.vibrance = min(r.vibrance, 5)
            r.highlights = min(r.highlights, -35); r.vignette = max(r.vignette, 30); r.exposure = min(r.exposure, -0.2)
        case .pastel:
            r.contrast = min(r.contrast, -10); r.clarity = 0; r.vibrance = min(r.vibrance, 5)
            r.shadows = max(r.shadows, 25); r.exposure = max(r.exposure, 0.15)
        case .crossProcess:
            r.contrast = max(r.contrast, 10); r.vibrance = max(r.vibrance, 15)
        case .matte, .fade:
            r.contrast = min(r.contrast, 0); r.clarity = min(r.clarity, 10); r.vibrance = min(r.vibrance, 10)
            r.vignette = max(r.vignette, 10)
        case .bleachBypass:
            r.contrast = max(r.contrast, 20); r.clarity = max(r.clarity, 45); r.vibrance = 0; r.saturation = min(r.saturation, 0)
        case .highKey:
            r.contrast = min(r.contrast, 0); r.highlights = min(r.highlights, -10); r.shadows = max(r.shadows, 30)
            r.vignette = 0; r.exposure = max(r.exposure, 0.2)
        case .lowKey:
            r.contrast = max(r.contrast, 15); r.clarity = max(r.clarity, 25); r.shadows = min(r.shadows, 0)
            r.vignette = max(r.vignette, 35); r.exposure = min(r.exposure, -0.3)
        default:
            if style.isMonochrome { r.vibrance = 0; r.saturation = 0 }
            LookCatalog.def(style)?.tweak.apply(to: &r)
            if style.family == .gallery { GalleryLooks.apply(style, to: &r) }
        }
    }

    /// Level the horizon only where a horizon matters and the tilt is plausible (small, not intended).
    public static func straightenAngle(for a: SceneAnalysis) -> Double {
        guard let angle = a.horizonAngle,
              [.landscape, .sunset, .architecture].contains(a.category),
              abs(angle) >= 0.4, abs(angle) <= 6 else { return 0 }
        return angle
    }

    /// Target mid-tone brightness (gamma encoded) for the automatic exposure step.
    public static func targetBrightness(for category: SceneCategory, style: EditStyle) -> Double {
        var t: Double
        switch category {
        case .night: t = 0.30
        case .sunset: t = 0.40
        case .portrait, .food: t = 0.48
        case .indoor, .people: t = 0.45
        default: t = 0.44
        }
        if style == .dramatic { t -= 0.04 }
        if style == .soft { t += 0.03 }
        return t
    }

    public static func sceneDescription(_ a: SceneAnalysis) -> String {
        let labels = a.labels.prefix(3).map(\.name)
        let what = labels.isEmpty ? a.category.title.lowercased() : labels.joined(separator: ", ")
        return "\(what) · \(a.lightDescription)"
    }
}
