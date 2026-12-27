import Foundation

/// Looks for dark galleries and indoor events: people lit by flash or a spotlight in a dark room,
/// bright artwork, coloured or beige walls, mixed tungsten / LED light, high ISO.
///
/// Tuned on real exhibition photos against the camera's own rendering, which is the starting point:
/// its exposure and white balance are kept, and only what needs it is changed.
/// - **Faces, one by one** (`exposeForFaces`): each face is measured and brought to a natural
///   brightness on its own, through a soft oval, so a spotlit face calms down and a face in shadow
///   opens up while the room and the artwork keep their exposure. Plus a little face shadow light.
/// - **Eyes**: eye-socket light (top light leaves the sockets dark), no clarity or dehaze.
/// - **Artwork and walls**: highlight recovery on the background only, so bright paintings keep their
///   colour; flash-lit skin keeps its natural contrast.
/// - **Skin**: light smoothing, calmer orange.
/// - **Noise**: the RAW engine's noise reduction plus a moderate pass, chroma NR, edge-masked sharpening.
enum GalleryLooks {
    typealias Setting = (key: WritableKeyPath<EditRecipe, Double>, value: Double)

    /// Settings shared by every gallery look. Light-handed on purpose: the camera's own exposure and
    /// white balance are the starting point (they are usually right in a gallery), improved gently.
    static let base: [Setting] = [
        (\.autoTone, 0), (\.autoWhiteBalance, 0),
        (\.exposure, 0), (\.contrast, 6), (\.midtoneContrast, 0), (\.blacks, -3), (\.whites, -3),
        (\.highlights, -10), (\.highlightRollOff, 0), (\.shadows, 10),
        (\.vibrance, 6), (\.saturation, 0), (\.clarity, 0), (\.dehaze, 0), (\.texture, 0),
        (\.vignette, 0), (\.grain, 0),
        (\.noiseReduction, 30), (\.sharpen, 20), (\.sharpenMasking, 80),
    ]

    /// Local and expert settings: these are also taken off again when switching to another look.
    static let local: [Setting] = [
        (\.subjectExposure, 0), (\.subjectContrast, 0), (\.subjectHighlights, 0), (\.subjectShadows, 0),
        (\.subjectTemperature, 0), (\.subjectVibrance, 0), (\.subjectTexture, 0), (\.subjectSaturation, 0),
        (\.backgroundExposure, 0), (\.backgroundContrast, 0), (\.backgroundHighlights, -30),
        (\.backgroundShadows, 10), (\.backgroundSaturation, 0), (\.backgroundTexture, 0), (\.backgroundClarity, 0),
        (\.skinSmoothing, 12),
        (\.advanced.eyeLight, 40), (\.advanced.faceLight, 40), (\.advanced.chromaNR, 30),
    ]

    /// What each look changes on top of `base` / `local`.
    static func overrides(_ style: EditStyle) -> [Setting] {
        switch style {
        case .galleryWarm:
            return [(\.vibrance, 4)]
        case .galleryPop:
            return [(\.contrast, 12), (\.midtoneContrast, 10), (\.blacks, -6), (\.vibrance, 14),
                    (\.backgroundClarity, 10), (\.vignette, 6)]
        case .gallerySpotlight:
            return [(\.exposure, 0), (\.highlights, -45), (\.highlightRollOff, 30), (\.whites, -12),
                    (\.backgroundHighlights, -55), (\.advanced.eyeLight, 50), (\.advanced.faceLight, 50)]
        case .galleryMoody:
            return [(\.exposure, -0.1), (\.contrast, 10), (\.saturation, -8), (\.shadows, 10),
                    (\.backgroundExposure, -0.3), (\.backgroundShadows, 0), (\.vignette, 20)]
        case .galleryMono:
            return [(\.contrast, 10), (\.midtoneContrast, 10), (\.vibrance, 0), (\.grain, 6)]
        default:
            return []
        }
    }

    /// Colour mixer (red, orange, yellow, green, aqua, blue, purple, magenta): calmer, slightly
    /// brighter skin under warm spotlights.
    static let skinSaturation: [Double] = [0, -6, 0, 0, 0, 0, 0, 0]
    static let skinLuminance: [Double] = [0, 0, 0, 0, 0, 0, 0, 0]

    static func settings(_ style: EditStyle) -> [Setting] {
        var all = base + local
        for o in overrides(style) {
            if let i = all.firstIndex(where: { $0.key == o.key }) { all[i] = o } else { all.append(o) }
        }
        return all
    }

    static func apply(_ style: EditStyle, to r: inout EditRecipe) {
        for s in settings(style) { r[keyPath: s.key] = s.value }
        // The camera's exposure and white balance, plus only the look's own colour offset.
        r.autoExposure = false
        let offset = RuleRecipes.styleWarmthTint(style)
        r.temperature = offset.warmth; r.tint = offset.tint
        r.subjectMask = 1
        r.advanced.exposeForFaces = true
        r.advanced.faceExposure = 0
        if !style.isMonochrome, r.hslSaturation.allSatisfy({ $0 == 0 }), r.hslLuminance.allSatisfy({ $0 == 0 }) {
            r.hslSaturation = skinSaturation
            r.hslLuminance = skinLuminance
        }
    }

    /// Takes off what a gallery look set that other looks don't touch (masks, portrait light, colour
    /// mixer), so switching to another look doesn't carry them along. Values changed by hand since
    /// are kept.
    static func remove(_ style: EditStyle, from r: inout EditRecipe) {
        let defaults = EditRecipe()
        let localKeys = Set(local.map(\.key))
        for s in settings(style) where localKeys.contains(s.key) {
            if r[keyPath: s.key] == s.value { r[keyPath: s.key] = defaults[keyPath: s.key] }
        }
        r.advanced.exposeForFaces = false
        if r.hslSaturation == skinSaturation && r.hslLuminance == skinLuminance {
            r.hslSaturation = []; r.hslLuminance = []
        }
    }
}
