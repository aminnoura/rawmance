import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins

// Expert tools modelled on RawTherapee's Exposure, Detail, Color, Advanced, Transform and Raw tabs,
// and its Selective Editing (local adjustment spots). Everything is built from Core Image's own
// filters, works on any file type (the RAW block only on RAW files) and is scaled to the image size
// so a 1600 px preview and a full-size export look alike.

/// The Advanced tab of the editor. All defaults are neutral.
public struct AdvancedSettings: Codable, Sendable, Hashable {
    // MARK: Wavelet levels (RawTherapee: Advanced › Wavelet Levels › Contrast)
    /// Contrast of each detail level, finest first. −100…100 (0 = unchanged). Empty = off.
    public var waveletContrast: [Double] = []
    /// Change brightness detail only (no colour noise, no colour shifts).
    public var waveletLumaOnly = true

    // MARK: Tone equalizer (Exposure › Tone Equalizer)
    /// Exposure of five tonal bands: blacks, shadows, midtones, highlights, whites. −100…100 (= ±2 EV).
    public var toneEqualizer: [Double] = []
    /// How smoothly the bands follow the photo (regularization). 0…100
    public var toneEqSmoothing = 40.0
    /// Shifts the bands darker (−) or brighter (+), in EV. −3…3
    public var toneEqPivot = 0.0

    // MARK: Shadows / Highlights (Exposure › Shadows/Highlights)
    public var shHighlights = 0.0      // 0…100
    public var shHighlightWidth = 70.0 // tonal width 10…100
    public var shShadows = 0.0         // 0…100
    public var shShadowWidth = 30.0    // tonal width 10…100
    public var shRadius = 40.0         // 0…100

    // MARK: Dynamic range compression (Exposure › Dynamic Range Compression)
    public var drcAmount = 0.0  // 0…100
    public var drcDetail = 50.0 // 0…100: larger keeps more local contrast
    public var drcAnchor = 50.0 // 0…100: brightness that stays put

    // MARK: Local contrast (Exposure › Local Contrast)
    public var lcAmount = 0.0     // 0…100
    public var lcRadius = 40.0    // 0…100
    public var lcDarkness = 100.0 // 0…300 % (dark side of edges)
    public var lcLightness = 100.0 // 0…300 % (light side of edges)

    // MARK: Sharpening (Detail › Sharpening, Microcontrast)
    public enum SharpenMethod: Int, Codable, Sendable, CaseIterable { case deconvolution, unsharpMask }
    public var sharpMethod: SharpenMethod = .deconvolution
    public var sharpAmount = 0.0       // 0…100
    public var sharpRadius = 0.75      // 0.3…3 px at full size
    public var sharpIterations = 20.0  // RL 5…50
    public var sharpDamping = 0.0      // RL 0…100
    public var sharpHaloControl = 0.0  // USM 0…100
    public var sharpThreshold = 20.0   // contrast threshold 0…100: only edges above it are sharpened
    public var microContrast = 0.0     // 0…100
    public var microUniformity = 30.0  // 0…100: spares strong edges

    // MARK: Noise (Detail › Impulse NR, Noise Reduction › Chrominance)
    public var impulseNR = 0.0 // 0…100
    public var chromaNR = 0.0  // 0…100
    // MARK: Portrait light (face landmarks)
    /// Brightens the eye sockets (dark under top light / spotlights). 0…100
    public var eyeLight = 0.0
    /// Opens shadows on faces only. 0…100
    public var faceLight = 0.0
    /// Brightness of the faces only, EV −1…1.
    public var faceExposure = 0.0
    /// Measures each photo's faces and brings them to a natural brightness on their own (added to
    /// `faceExposure`): spotlit faces calm down, faces in shadow open up, the rest keeps its exposure.
    public var exposeForFaces = false

    // MARK: RAW development (Raw tab, Transform › Lens profile)
    public var rawLensCorrection = true
    public var rawBoost = 100.0       // % of the camera's tone curve 0…100
    public var rawShadowBoost = 100.0 // % 0…200
    public var rawSharpness = 100.0   // % of the RAW engine's sharpening 0…200
    public var rawMoire = 0.0         // 0…100
    public var rawManualNR = false
    public var rawLuminanceNR = 0.0   // 0…100
    public var rawColorNR = 0.0       // 0…100

    // MARK: Colour (Color › Vibrance, Channel Mixer, Black-and-White, Soft Light)
    public var pastelTones = 0.0     // −100…100
    public var saturatedTones = 0.0  // −100…100
    public var protectSkin = true
    /// Channel mixer rows (output red, green, blue from input R, G, B), percent.
    public var mixerRed: [Double] = [100, 0, 0]
    public var mixerGreen: [Double] = [0, 100, 0]
    public var mixerBlue: [Double] = [0, 0, 100]
    public var bwEnabled = false
    public var bwRed = 30.0, bwGreen = 59.0, bwBlue = 11.0 // −100…200 %
    public var softLight = 0.0 // 0…100

    // MARK: Tone curve mode (Exposure › Tone curve mode)
    public enum CurveMode: Int, Codable, Sendable, CaseIterable { case standard, filmLike, luminance }
    public var curveMode: CurveMode = .standard

    // MARK: Perspective (Transform › Perspective)
    public var perspectiveVertical = 0.0   // −100…100
    public var perspectiveHorizontal = 0.0 // −100…100

    public init() {}

    public static let waveletLevels = 7
    public static let toneBands = ["Blacks", "Shadows", "Midtones", "Highlights", "Whites"]
    /// Band centres, EV below white (before the pivot).
    static let toneCentres: [Double] = [-8, -5.5, -3, -1.5, 0]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            ((try? c.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
        }
        let d = AdvancedSettings()
        waveletContrast = v(.waveletContrast, d.waveletContrast); waveletLumaOnly = v(.waveletLumaOnly, d.waveletLumaOnly)
        toneEqualizer = v(.toneEqualizer, d.toneEqualizer); toneEqSmoothing = v(.toneEqSmoothing, d.toneEqSmoothing)
        toneEqPivot = v(.toneEqPivot, d.toneEqPivot)
        shHighlights = v(.shHighlights, d.shHighlights); shHighlightWidth = v(.shHighlightWidth, d.shHighlightWidth)
        shShadows = v(.shShadows, d.shShadows); shShadowWidth = v(.shShadowWidth, d.shShadowWidth); shRadius = v(.shRadius, d.shRadius)
        drcAmount = v(.drcAmount, d.drcAmount); drcDetail = v(.drcDetail, d.drcDetail); drcAnchor = v(.drcAnchor, d.drcAnchor)
        lcAmount = v(.lcAmount, d.lcAmount); lcRadius = v(.lcRadius, d.lcRadius)
        lcDarkness = v(.lcDarkness, d.lcDarkness); lcLightness = v(.lcLightness, d.lcLightness)
        sharpMethod = v(.sharpMethod, d.sharpMethod); sharpAmount = v(.sharpAmount, d.sharpAmount)
        sharpRadius = v(.sharpRadius, d.sharpRadius); sharpIterations = v(.sharpIterations, d.sharpIterations)
        sharpDamping = v(.sharpDamping, d.sharpDamping); sharpHaloControl = v(.sharpHaloControl, d.sharpHaloControl)
        sharpThreshold = v(.sharpThreshold, d.sharpThreshold)
        microContrast = v(.microContrast, d.microContrast); microUniformity = v(.microUniformity, d.microUniformity)
        impulseNR = v(.impulseNR, d.impulseNR); chromaNR = v(.chromaNR, d.chromaNR)
        eyeLight = v(.eyeLight, d.eyeLight); faceLight = v(.faceLight, d.faceLight)
        exposeForFaces = v(.exposeForFaces, d.exposeForFaces); faceExposure = v(.faceExposure, d.faceExposure)
        rawLensCorrection = v(.rawLensCorrection, d.rawLensCorrection); rawBoost = v(.rawBoost, d.rawBoost)
        rawShadowBoost = v(.rawShadowBoost, d.rawShadowBoost); rawSharpness = v(.rawSharpness, d.rawSharpness)
        rawMoire = v(.rawMoire, d.rawMoire); rawManualNR = v(.rawManualNR, d.rawManualNR)
        rawLuminanceNR = v(.rawLuminanceNR, d.rawLuminanceNR); rawColorNR = v(.rawColorNR, d.rawColorNR)
        pastelTones = v(.pastelTones, d.pastelTones); saturatedTones = v(.saturatedTones, d.saturatedTones)
        protectSkin = v(.protectSkin, d.protectSkin)
        mixerRed = v(.mixerRed, d.mixerRed); mixerGreen = v(.mixerGreen, d.mixerGreen); mixerBlue = v(.mixerBlue, d.mixerBlue)
        bwEnabled = v(.bwEnabled, d.bwEnabled); bwRed = v(.bwRed, d.bwRed); bwGreen = v(.bwGreen, d.bwGreen); bwBlue = v(.bwBlue, d.bwBlue)
        softLight = v(.softLight, d.softLight); curveMode = v(.curveMode, d.curveMode)
        perspectiveVertical = v(.perspectiveVertical, d.perspectiveVertical)
        perspectiveHorizontal = v(.perspectiveHorizontal, d.perspectiveHorizontal)
    }

    public func clamped() -> AdvancedSettings {
        var a = self
        func c(_ v: Double, _ lo: Double, _ hi: Double, _ fallback: Double = 0) -> Double {
            v.isFinite ? min(max(v, lo), hi) : fallback
        }
        func list(_ x: [Double], _ n: Int, _ lo: Double, _ hi: Double) -> [Double] {
            let v = (0..<n).map { $0 < x.count ? c(x[$0], lo, hi) : 0 }
            return v.allSatisfy { $0 == 0 } ? [] : v
        }
        a.waveletContrast = list(waveletContrast, Self.waveletLevels, -100, 100)
        a.toneEqualizer = list(toneEqualizer, Self.toneBands.count, -100, 100)
        a.toneEqSmoothing = c(toneEqSmoothing, 0, 100, 40); a.toneEqPivot = c(toneEqPivot, -3, 3)
        a.shHighlights = c(shHighlights, 0, 100); a.shShadows = c(shShadows, 0, 100)
        a.shHighlightWidth = c(shHighlightWidth, 10, 100, 70); a.shShadowWidth = c(shShadowWidth, 10, 100, 30)
        a.shRadius = c(shRadius, 0, 100, 40)
        a.drcAmount = c(drcAmount, 0, 100); a.drcDetail = c(drcDetail, 0, 100, 50); a.drcAnchor = c(drcAnchor, 0, 100, 50)
        a.lcAmount = c(lcAmount, 0, 100); a.lcRadius = c(lcRadius, 0, 100, 40)
        a.lcDarkness = c(lcDarkness, 0, 300, 100); a.lcLightness = c(lcLightness, 0, 300, 100)
        a.sharpAmount = c(sharpAmount, 0, 100); a.sharpRadius = c(sharpRadius, 0.3, 3, 0.75)
        a.sharpIterations = c(sharpIterations, 5, 50, 20).rounded(); a.sharpDamping = c(sharpDamping, 0, 100)
        a.sharpHaloControl = c(sharpHaloControl, 0, 100); a.sharpThreshold = c(sharpThreshold, 0, 100, 20)
        a.microContrast = c(microContrast, 0, 100); a.microUniformity = c(microUniformity, 0, 100, 30)
        a.impulseNR = c(impulseNR, 0, 100); a.chromaNR = c(chromaNR, 0, 100)
        a.eyeLight = c(eyeLight, 0, 100); a.faceLight = c(faceLight, 0, 100)
        a.faceExposure = c(faceExposure, -1, 1)
        a.rawBoost = c(rawBoost, 0, 100, 100); a.rawShadowBoost = c(rawShadowBoost, 0, 200, 100)
        a.rawSharpness = c(rawSharpness, 0, 200, 100); a.rawMoire = c(rawMoire, 0, 100)
        a.rawLuminanceNR = c(rawLuminanceNR, 0, 100); a.rawColorNR = c(rawColorNR, 0, 100)
        a.pastelTones = c(pastelTones, -100, 100); a.saturatedTones = c(saturatedTones, -100, 100)
        func row(_ x: [Double], _ identity: [Double]) -> [Double] {
            x.count == 3 ? x.map { c($0, -200, 200) } : identity
        }
        a.mixerRed = row(mixerRed, [100, 0, 0]); a.mixerGreen = row(mixerGreen, [0, 100, 0]); a.mixerBlue = row(mixerBlue, [0, 0, 100])
        a.bwRed = c(bwRed, -100, 200, 30); a.bwGreen = c(bwGreen, -100, 200, 59); a.bwBlue = c(bwBlue, -100, 200, 11)
        a.softLight = c(softLight, 0, 100)
        a.perspectiveVertical = c(perspectiveVertical, -100, 100); a.perspectiveHorizontal = c(perspectiveHorizontal, -100, 100)
        return a
    }

    // MARK: What is switched on

    public var hasChannelMixer: Bool { mixerRed != [100, 0, 0] || mixerGreen != [0, 100, 0] || mixerBlue != [0, 0, 100] }
    var hasToneEqualizer: Bool { toneEqualizer.contains { $0 != 0 } }
    var hasWavelets: Bool { waveletContrast.contains { $0 != 0 } }
    var hasPerspective: Bool { abs(perspectiveVertical) >= 0.5 || abs(perspectiveHorizontal) >= 0.5 }
    public var hasRawChanges: Bool {
        !rawLensCorrection || rawBoost != 100 || rawShadowBoost != 100 || rawSharpness != 100 || rawMoire > 0 || rawManualNR
    }

    /// Short names of the tools in use, for the recipe summary.
    public var activeTools: [String] {
        var t: [String] = []
        if hasWavelets { t.append("Wavelets") }
        if hasToneEqualizer { t.append("Tone EQ") }
        if shHighlights > 0 || shShadows > 0 { t.append("S/H") }
        if drcAmount > 0 { t.append("DRC") }
        if lcAmount > 0 { t.append("Local contrast") }
        if sharpAmount > 0 { t.append(sharpMethod == .deconvolution ? "RL sharpen" : "USM") }
        if microContrast > 0 { t.append("Microcontrast") }
        if impulseNR > 0 || chromaNR > 0 { t.append("NR") }
        if eyeLight > 0 || faceLight > 0 || faceExposure != 0 { t.append("Face light") }
        if exposeForFaces { t.append("Face exposure") }
        if hasRawChanges { t.append("RAW") }
        if pastelTones != 0 || saturatedTones != 0 { t.append("Vibrance+") }
        if hasChannelMixer { t.append("Mixer") }
        if bwEnabled { t.append("B&W") }
        if softLight > 0 { t.append("Soft light") }
        if curveMode != .standard { t.append("Curve mode") }
        if hasPerspective { t.append("Perspective") }
        return t
    }
}

/// One local adjustment, like a RawTherapee Selective Editing spot: a shape (ellipse, rectangle or the
/// whole frame) with a soft transition, optionally limited to colours like the one under its centre
/// (scope) and to a brightness range, with its own set of adjustments.
public struct SelectiveSpot: Codable, Sendable, Hashable, Identifiable {
    public enum Shape: Int, Codable, Sendable, CaseIterable { case ellipse, rectangle }
    public enum Mode: Int, Codable, Sendable, CaseIterable {
        /// Edits inside the shape.
        case normal
        /// Restores the photo as it was before the spots, inside the shape (protects an area).
        case excluding
        /// Whole frame; only scope and brightness range select (a colour-range mask).
        case fullImage
    }
    public var id = UUID()
    public var name = "Spot"
    public var enabled = true
    public var shape: Shape = .ellipse
    public var mode: Mode = .normal
    /// Centre, 0…1 of the frame (top-left origin, before crop).
    public var centerX = 0.5, centerY = 0.5
    /// Half-width / half-height as a fraction of the frame width / height.
    public var width = 0.2, height = 0.2
    /// Degrees, counter-clockwise.
    public var angle = 0.0
    /// Soft transition, % of the shape. 1…100
    public var feather = 50.0
    /// Colour scope: 100 = every colour; lower = only colours close to the one under the centre.
    public var scope = 100.0
    /// Brightness range (perceptual %), soft edges.
    public var lumaLow = 0.0, lumaHigh = 100.0

    public var exposure = 0.0     // EV −2…2
    public var contrast = 0.0     // −50…50
    public var highlights = 0.0   // −100…100
    public var shadows = 0.0      // −100…100
    public var temperature = 0.0  // K −2000…2000
    public var tint = 0.0         // −50…50
    public var saturation = 0.0   // −100…100
    public var vibrance = 0.0     // −50…80
    public var hue = 0.0          // degrees −180…180
    public var clarity = 0.0      // −100…100
    public var texture = 0.0      // −100…100 (sharpens / smooths)
    public var blur = 0.0         // 0…100

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            ((try? c.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
        }
        let d = SelectiveSpot()
        id = v(.id, UUID()); name = v(.name, d.name); enabled = v(.enabled, d.enabled)
        shape = v(.shape, d.shape); mode = v(.mode, d.mode)
        centerX = v(.centerX, d.centerX); centerY = v(.centerY, d.centerY)
        width = v(.width, d.width); height = v(.height, d.height); angle = v(.angle, d.angle)
        feather = v(.feather, d.feather); scope = v(.scope, d.scope)
        lumaLow = v(.lumaLow, d.lumaLow); lumaHigh = v(.lumaHigh, d.lumaHigh)
        exposure = v(.exposure, d.exposure); contrast = v(.contrast, d.contrast)
        highlights = v(.highlights, d.highlights); shadows = v(.shadows, d.shadows)
        temperature = v(.temperature, d.temperature); tint = v(.tint, d.tint)
        saturation = v(.saturation, d.saturation); vibrance = v(.vibrance, d.vibrance); hue = v(.hue, d.hue)
        clarity = v(.clarity, d.clarity); texture = v(.texture, d.texture); blur = v(.blur, d.blur)
    }

    public func clamped() -> SelectiveSpot {
        var s = self
        func c(_ v: Double, _ lo: Double, _ hi: Double, _ fallback: Double = 0) -> Double {
            v.isFinite ? min(max(v, lo), hi) : fallback
        }
        s.centerX = c(centerX, 0, 1, 0.5); s.centerY = c(centerY, 0, 1, 0.5)
        s.width = c(width, 0.01, 1.5, 0.2); s.height = c(height, 0.01, 1.5, 0.2)
        s.angle = c(angle, -180, 180); s.feather = c(feather, 1, 100, 50); s.scope = c(scope, 0, 100, 100)
        s.lumaLow = c(lumaLow, 0, 100); s.lumaHigh = c(lumaHigh, 0, 100, 100)
        if s.lumaHigh < s.lumaLow { s.lumaHigh = s.lumaLow }
        s.exposure = c(exposure, -2, 2); s.contrast = c(contrast, -50, 50)
        s.highlights = c(highlights, -100, 100); s.shadows = c(shadows, -100, 100)
        s.temperature = c(temperature, -2000, 2000); s.tint = c(tint, -50, 50)
        s.saturation = c(saturation, -100, 100); s.vibrance = c(vibrance, -50, 80); s.hue = c(hue, -180, 180)
        s.clarity = c(clarity, -100, 100); s.texture = c(texture, -100, 100); s.blur = c(blur, 0, 100)
        if s.name.count > 40 { s.name = String(s.name.prefix(40)) }
        return s
    }

    /// True when the spot changes nothing (no adjustment, or switched off).
    public var isNeutral: Bool {
        guard enabled else { return true }
        if mode == .excluding { return false }
        return [exposure, contrast, highlights, shadows, temperature, tint, saturation, vibrance, hue, clarity, texture, blur]
            .allSatisfy { $0 == 0 }
    }

    var regionEdit: PhotoRenderer.RegionEdit {
        PhotoRenderer.RegionEdit(exposure: exposure, contrast: contrast, highlights: highlights, shadows: shadows,
                                 temperature: temperature, tint: tint, saturation: saturation, vibrance: vibrance,
                                 clarity: clarity, texture: texture)
    }
}

// MARK: - Image maths from built-in filters

enum CIMath {
    static let luma = CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0)

    /// RGB × k, alpha forced to 1.
    static func scaled(_ i: CIImage, _ k: Double) -> CIImage {
        i.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: k, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: k, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: k, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
    }

    /// ka·a + kb·b per channel (signed, unclamped), alpha 1. Both terms are doubled and added with
    /// alpha 1 each (Core Image is premultiplied, so an alpha-0 term would be zeroed); resetting the
    /// alpha of the sum (2) to 1 divides the doubling back out.
    static func add(_ a: CIImage, _ ka: Double, _ b: CIImage, _ kb: Double) -> CIImage {
        scaled(a, 2 * ka)
            .applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: scaled(b, 2 * kb)])
            .applyingFilter("CIColorMatrix", parameters: [
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
    }

    /// Σ kᵢ·imageᵢ.
    static func sum(_ terms: [(CIImage, Double)], extent: CGRect) -> CIImage {
        let live = terms.filter { $0.1 != 0 }
        guard var acc = live.first.map({ scaled($0.0, $0.1) }) else {
            return CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: extent)
        }
        for (img, k) in live.dropFirst() { acc = add(acc, 1, img, k) }
        return acc.cropped(to: extent)
    }

    /// Luminance (linear) copied into R, G and B.
    static func lumaGrey(_ i: CIImage) -> CIImage {
        i.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": luma, "inputGVector": luma, "inputBVector": luma,
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
    }

    static func blur(_ i: CIImage, _ sigma: Double) -> CIImage {
        sigma < 0.2 ? i : i.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: i.extent)
    }

    /// Per-channel max(x, 0).
    static func positive(_ i: CIImage) -> CIImage {
        let black = CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: i.extent)
        return i.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: black])
    }

    /// Per-channel |x|.
    static func absolute(_ i: CIImage) -> CIImage {
        i.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: scaled(i, -1)])
    }

    /// `a` → `b` by t (0…1).
    static func mix(_ a: CIImage, _ b: CIImage, _ t: Double) -> CIImage {
        guard t > 0 else { return a }
        return t >= 1 ? b : add(a, 1 - t, b, t).cropped(to: a.extent)
    }

    /// Edge-aware smooth luminance (grey, linear, 0…1): computed small, blurred by `sigmaFraction` of the
    /// long edge, and upsampled guided by the photo so it stops at real edges (no halos).
    static func smoothLuma(_ img: CIImage, long: Double, sigmaFraction: Double) -> CIImage {
        let extent = img.extent
        let grey = lumaGrey(img).applyingFilter("CIColorClamp")
        guard long > 560 else { return blur(grey, sigmaFraction * long) }
        let scale = 512 / long
        let small = grey.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let blurred = blur(small, sigmaFraction * 512)
        let up = CIFilter.edgePreserveUpsample()
        up.inputImage = img; up.smallImage = blurred; up.spatialSigma = 3; up.lumaSigma = 0.15
        let fallback = blurred.transformed(by: CGAffineTransform(scaleX: 1 / scale, y: 1 / scale))
        return (up.outputImage ?? fallback).applyingFilter("CIColorClamp").cropped(to: extent)
    }

    /// Multiplies each pixel by 2^ev(L), where L is the pixel's smoothed luminance (linear).
    /// The gain is a function of L baked into a colour cube (indexed by L^¼ so the deep shadows get
    /// enough samples); it is stored ÷4 so it fits 0…1 (up to +2 EV).
    static func applyGain(_ img: CIImage, smoothLuma: CIImage, key: String, ev: (Double) -> Double) -> CIImage {
        let n = 32
        let cube = GainCubes.cube(key: key, n: n) { t in
            let l = pow(t, 4)
            return min(max(pow(2, min(max(ev(max(l, 1e-6)), -6), 2)) / 4, 0), 1)
        }
        let index = smoothLuma.applyingFilter("CIGammaAdjust", parameters: ["inputPower": 0.25])
        let f = CIFilter.colorCube()
        f.inputImage = index; f.cubeDimension = Float(n); f.cubeData = cube
        guard let gain = f.outputImage else { return img }
        let product = img.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: gain])
        return scaled(product, 4).cropped(to: img.extent)
    }

    static func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(max((x - a) / max(b - a, 1e-6), 0), 1)
        return t * t * (3 - 2 * t)
    }
}

/// Cache of gain cubes (a cube's value depends only on its red index).
enum GainCubes {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: Data] = [:]

    static func cube(key: String, n: Int, _ f: (Double) -> Double) -> Data {
        if let d = lock.withLock({ cache[key] }) { return d }
        let row = (0..<n).map { Float(f(Double($0) / Double(n - 1))) }
        var values = [Float](repeating: 1, count: n * n * n * 4)
        var i = 0
        for _ in 0..<(n * n) {
            for r in 0..<n {
                values[i] = row[r]; values[i + 1] = row[r]; values[i + 2] = row[r]
                i += 4
            }
        }
        let data = values.withUnsafeBufferPointer { Data(buffer: $0) }
        lock.withLock {
            if cache.count > 32 { cache.removeAll() }
            cache[key] = data
        }
        return data
    }
}

// MARK: - The tools

extension PhotoRenderer {
    /// Noise and channel tools that belong before tone work: impulse and chroma noise reduction,
    /// channel mixer, black-and-white.
    static func advancedPre(_ input: CIImage, _ a: AdvancedSettings, long: Double, draft: Bool) -> CIImage {
        var img = input
        let extent = img.extent
        if a.impulseNR > 0 && !draft {
            let median = img.applyingFilter("CIMedianFilter").cropped(to: extent)
            let diff = CIMath.lumaGrey(CIMath.absolute(CIMath.add(img, 1, median, -1)))
            // Outliers (differences above the threshold) take the median value.
            let thr = 0.02 + 0.25 * (1 - a.impulseNR / 100), k = 1 / 0.04
            let mask = diff.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: k, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: k, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: k, w: 0),
                "inputBiasVector": CIVector(x: -thr * k, y: -thr * k, z: -thr * k, w: 0)]).applyingFilter("CIColorClamp")
            img = blend(median, over: img, mask: mask)
        }
        if a.chromaNR > 0 && !draft {
            // Colour from a blurred copy, brightness from the original: colour blotches go, detail stays.
            let sigma = max(1, long * 0.0012 * (0.5 + a.chromaNR / 100 * 3))
            let soft = CIMath.blur(img, sigma)
            // Scaled by brightness (not offset): a dark pixel next to a bright, colourful one stays dark
            // instead of keeping a rim of that colour (red around skin on black clothes).
            // The blend modes clip at 1, so the ratio is taken against 8× the blurred brightness and
            // scaled back afterwards (details up to 8× brighter than their surroundings survive).
            let k = 8.0
            let den = CIMath.lumaGrey(soft).applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: k, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: k, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: k, w: 0)])
                .applyingFilter("CIColorClamp", parameters: [
                    "inputMinComponents": CIVector(x: 0.004, y: 0.004, z: 0.004, w: 1),
                    "inputMaxComponents": CIVector(x: 1000, y: 1000, z: 1000, w: 1)])
            // CIDivideBlendMode: background ÷ input.
            let ratio = den.applyingFilter("CIDivideBlendMode", parameters: [kCIInputBackgroundImageKey: CIMath.lumaGrey(img)])
            let chroma = soft.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: ratio])
                .applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: k, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: k, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: k, w: 0)])
                .cropped(to: extent)
            img = CIMath.mix(img, chroma, min(1, a.chromaNR / 40))
        }
        if a.hasChannelMixer && !a.bwEnabled {
            func v(_ r: [Double]) -> CIVector { CIVector(x: r[0] / 100, y: r[1] / 100, z: r[2] / 100, w: 0) }
            img = img.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": v(a.mixerRed), "inputGVector": v(a.mixerGreen), "inputBVector": v(a.mixerBlue)])
        }
        if a.bwEnabled {
            var s = a.bwRed + a.bwGreen + a.bwBlue
            if abs(s) < 5 { s = 100 }
            let row = CIVector(x: a.bwRed / s, y: a.bwGreen / s, z: a.bwBlue / s, w: 0)
            img = img.applyingFilter("CIColorMatrix", parameters: ["inputRVector": row, "inputGVector": row, "inputBVector": row])
        }
        return img.cropped(to: extent)
    }

    /// Tone tools driven by smoothed luminance: shadows/highlights with tonal width, tone equalizer and
    /// dynamic range compression. Applied on the exposure probe too, so auto exposure accounts for them.
    static func advancedTone(_ input: CIImage, _ a: AdvancedSettings, long: Double) -> CIImage {
        var img = input
        if a.shHighlights > 0 || a.shShadows > 0 {
            let lum = CIMath.smoothLuma(img, long: long, sigmaFraction: max(0.001, a.shRadius / 100 * 0.04))
            let sh = a.shShadows / 100, hi = a.shHighlights / 100
            let sw = 0.12 + a.shShadowWidth / 100 * 0.6, hw = 0.12 + a.shHighlightWidth / 100 * 0.6
            let key = String(format: "sh|%.2f|%.2f|%.3f|%.3f", sh, hi, sw, hw)
            img = CIMath.applyGain(img, smoothLuma: lum, key: key) { l in
                let p = pow(l, 1 / 2.2)
                return sh * 1.6 * (1 - CIMath.smoothstep(0, sw, p)) - hi * 1.4 * CIMath.smoothstep(1 - hw, 1, p)
            }
        }
        if a.hasToneEqualizer {
            let lum = CIMath.smoothLuma(img, long: long, sigmaFraction: 0.002 + a.toneEqSmoothing / 100 * 0.03)
            let bands = a.toneEqualizer, pivot = a.toneEqPivot
            let key = "teq|" + bands.map { String(format: "%.1f", $0) }.joined(separator: ",") + String(format: "|%.2f", pivot)
            img = CIMath.applyGain(img, smoothLuma: lum, key: key) { l in
                let x = log2(l) - pivot
                var sum = 0.0, wsum = 0.0
                for (k, c) in AdvancedSettings.toneCentres.enumerated() {
                    // The end bands extend to the ends of the range.
                    let d = (k == 0 && x < c) || (k == bands.count - 1 && x > c) ? 0 : x - c
                    let w = exp(-d * d / (2 * 1.1 * 1.1))
                    sum += w * (k < bands.count ? bands[k] : 0) / 100 * 2
                    wsum += w
                }
                return wsum > 0 ? sum / wsum : 0
            }
        }
        if a.drcAmount > 0 {
            let lum = CIMath.smoothLuma(img, long: long, sigmaFraction: 0.004 + a.drcDetail / 100 * 0.05)
            let k = a.drcAmount / 100 * 0.55, anchor = -5 + a.drcAnchor / 100 * 4
            img = CIMath.applyGain(img, smoothLuma: lum, key: String(format: "drc|%.3f|%.2f", k, anchor)) { l in
                min(max(-k * (log2(l) - anchor), -2.5), 2)
            }
        }
        return img
    }

    /// Multi-scale contrast: RawTherapee's local contrast and wavelet levels.
    static func advancedDetail(_ input: CIImage, _ a: AdvancedSettings, long: Double) -> CIImage {
        var img = input
        let extent = img.extent
        if a.lcAmount > 0 {
            let sigma = long * (0.002 + a.lcRadius / 100 * 0.02)
            let detail = CIMath.add(CIMath.lumaGrey(img), 1, CIMath.lumaGrey(CIMath.blur(img, sigma)), -1)
            let amt = a.lcAmount / 100 * 1.2, dark = a.lcDarkness / 100, light = a.lcLightness / 100
            // img + amt·(dark·detail + (light − dark)·max(detail, 0))
            img = CIMath.sum([(img, 1), (detail, amt * dark), (CIMath.positive(detail), amt * (light - dark))], extent: extent)
        }
        if a.hasWavelets {
            // Level k is the difference between Gaussian blurs k−1 and k (σ doubling each level).
            // Σ wₖ(Bₖ₋₁ − Bₖ) regrouped as a weighted sum of the blurs.
            let w = (0..<AdvancedSettings.waveletLevels).map { $0 < a.waveletContrast.count ? a.waveletContrast[$0] / 100 : 0 }
            let n = w.count
            var terms: [(CIImage, Double)] = [(img, w[0])]
            for k in 1...n {
                let coef = (k < n ? w[k] : 0) - w[k - 1]
                if coef != 0 { terms.append((CIMath.blur(img, max(0.5, long * 0.00035 * pow(2, Double(k - 1)))), coef)) }
            }
            var detail = CIMath.sum(terms, extent: extent)
            if a.waveletLumaOnly { detail = CIMath.lumaGrey(detail) }
            img = CIMath.add(img, 1, detail, 1).cropped(to: extent)
        }
        return img
    }

    /// Soft light (applied on gamma-encoded values, as the blend mode expects).
    static func advancedSoftLight(_ img: CIImage, _ a: AdvancedSettings) -> CIImage {
        guard a.softLight > 0 else { return img }
        let enc = img.applyingFilter("CILinearToSRGBToneCurve")
        let soft = enc.applyingFilter("CISoftLightBlendMode", parameters: [kCIInputBackgroundImageKey: enc])
            .applyingFilter("CISRGBToneCurveToLinear")
        return CIMath.mix(img, soft.cropped(to: img.extent), a.softLight / 100)
    }

    /// Capture-style sharpening (Richardson–Lucy deconvolution or unsharp mask with halo control) and
    /// microcontrast, limited to edges above the contrast threshold.
    static func advancedSharpen(_ input: CIImage, _ a: AdvancedSettings, long: Double) -> CIImage {
        var img = input
        let extent = img.extent
        let scale = long / 6000
        if a.sharpAmount > 0 {
            let sigma = max(0.4, a.sharpRadius * scale)
            var sharp: CIImage
            switch a.sharpMethod {
            case .deconvolution:
                let floor = CIVector(x: 0.001, y: 0.001, z: 0.001, w: 1)
                let observed = img.applyingFilter("CIColorClamp", parameters: [
                    "inputMinComponents": floor, "inputMaxComponents": CIVector(x: 64, y: 64, z: 64, w: 1)])
                var estimate = observed
                let damp = a.sharpDamping / 100
                for _ in 0..<Int(a.sharpIterations) {
                    let reblurred = CIMath.blur(estimate, sigma).applyingFilter("CIColorClamp", parameters: [
                        "inputMinComponents": floor, "inputMaxComponents": CIVector(x: 64, y: 64, z: 64, w: 1)])
                    // ratio = observed / reblurred, pulled towards 1 by damping and limited for stability.
                    var ratio = reblurred.applyingFilter("CIDivideBlendMode", parameters: [kCIInputBackgroundImageKey: observed])
                    ratio = ratio.applyingFilter("CIColorMatrix", parameters: [
                        "inputRVector": CIVector(x: 1 - damp, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 1 - damp, z: 0, w: 0),
                        "inputBVector": CIVector(x: 0, y: 0, z: 1 - damp, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                        "inputBiasVector": CIVector(x: damp, y: damp, z: damp, w: 1)])
                        .applyingFilter("CIColorClamp", parameters: [
                            "inputMinComponents": CIVector(x: 0.5, y: 0.5, z: 0.5, w: 1),
                            "inputMaxComponents": CIVector(x: 2, y: 2, z: 2, w: 1)])
                    estimate = estimate.applyingFilter("CIMultiplyCompositing", parameters: [
                        kCIInputBackgroundImageKey: CIMath.blur(ratio.cropped(to: extent), sigma)]).cropped(to: extent)
                }
                sharp = CIMath.mix(img, estimate, a.sharpAmount / 100)
            case .unsharpMask:
                let f = CIFilter.unsharpMask()
                f.inputImage = img; f.radius = Float(max(0.6, a.sharpRadius * scale * 1.5)); f.intensity = Float(a.sharpAmount / 100 * 1.5)
                sharp = (f.outputImage ?? img).cropped(to: extent)
                if a.sharpHaloControl > 0 {
                    // Keep each pixel within its neighbours' range: no bright or dark rims.
                    let r = max(1, scale * 2)
                    let lo = img.clampedToExtent().applyingFilter("CIMorphologyMinimum", parameters: [kCIInputRadiusKey: r]).cropped(to: extent)
                    let hi = img.clampedToExtent().applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: r]).cropped(to: extent)
                    let limited = sharp.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: lo])
                        .applyingFilter("CIMinimumCompositing", parameters: [kCIInputBackgroundImageKey: hi]).cropped(to: extent)
                    sharp = CIMath.mix(sharp, limited, a.sharpHaloControl / 100)
                }
            }
            img = a.sharpThreshold > 0 ? blend(sharp, over: img, mask: edgeMask(img, long: long, masking: a.sharpThreshold)) : sharp
        }
        if a.microContrast > 0 {
            let f = CIFilter.unsharpMask()
            f.inputImage = img; f.radius = Float(max(1, scale * 2.5)); f.intensity = Float(a.microContrast / 100 * 1.2)
            let micro = (f.outputImage ?? img).cropped(to: extent)
            let u = a.microUniformity / 100
            // Weaker on edges that already have strong contrast.
            let mask = edgeMask(img, long: long, masking: 45).applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: -u, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: -u, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: -u, w: 0), "inputBiasVector": CIVector(x: 1, y: 1, z: 1, w: 0)])
            img = blend(micro, over: img, mask: mask)
        }
        return img
    }

    /// Keystone correction: the edge that converged is stretched out so verticals (or horizontals)
    /// become parallel; the frame stays full (the stretched parts are cropped).
    static func advancedPerspective(_ img: CIImage, _ a: AdvancedSettings) -> CIImage {
        guard a.hasPerspective else { return img }
        let e = img.extent, w = e.width, h = e.height
        let v = a.perspectiveVertical / 100 * 0.35, hz = a.perspectiveHorizontal / 100 * 0.35
        var tl = CGPoint(x: e.minX, y: e.maxY), tr = CGPoint(x: e.maxX, y: e.maxY)
        var bl = CGPoint(x: e.minX, y: e.minY), br = CGPoint(x: e.maxX, y: e.minY)
        if v > 0 { tl.x -= v * w / 2; tr.x += v * w / 2 } else if v < 0 { bl.x += v * w / 2; br.x -= v * w / 2 }
        if hz > 0 { tr.y += hz * h / 2; br.y -= hz * h / 2 } else if hz < 0 { tl.y -= hz * h / 2; bl.y += hz * h / 2 }
        let f = CIFilter.perspectiveTransform()
        f.inputImage = img; f.topLeft = tl; f.topRight = tr; f.bottomLeft = bl; f.bottomRight = br
        return (f.outputImage ?? img).cropped(to: e)
    }

    /// RAW-engine settings of the Advanced tab.
    static func applyAdvancedRAW(_ raw: CIRAWFilter, _ a: AdvancedSettings) {
        if raw.isLensCorrectionSupported { raw.isLensCorrectionEnabled = a.rawLensCorrection }
        if a.rawBoost != 100 { raw.boostAmount = min(max(raw.boostAmount * Float(a.rawBoost / 100), 0), 1) }
        if a.rawShadowBoost != 100 { raw.boostShadowAmount = min(max(raw.boostShadowAmount * Float(a.rawShadowBoost / 100), 0), 2) }
        if a.rawSharpness != 100, raw.isSharpnessSupported {
            raw.sharpnessAmount = max(0, raw.sharpnessAmount * Float(a.rawSharpness / 100))
        }
        if a.rawMoire > 0, raw.isMoireReductionSupported {
            raw.moireReductionAmount = max(raw.moireReductionAmount, Float(a.rawMoire / 100))
        }
        if a.rawManualNR {
            if raw.isLuminanceNoiseReductionSupported { raw.luminanceNoiseReductionAmount = Float(a.rawLuminanceNR / 100) }
            if raw.isColorNoiseReductionSupported { raw.colorNoiseReductionAmount = Float(a.rawColorNR / 100) }
        }
    }

    // MARK: Selective editing

    static let sampleContext = CIContext(options: [.cacheIntermediates: false, .name: "Rawmance.spots"])

    /// Average colour (working space, linear) of a small patch around a point (CI coordinates).
    static func sampleColor(_ img: CIImage, at p: CGPoint, radius: CGFloat) -> (Double, Double, Double) {
        let rect = CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2).intersection(img.extent)
        guard !rect.isEmpty else { return (0.18, 0.18, 0.18) }
        let f = CIFilter.areaAverage()
        f.inputImage = img; f.extent = rect
        guard let out = f.outputImage else { return (0.18, 0.18, 0.18) }
        var px = [Float](repeating: 0, count: 4)
        sampleContext.render(out, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                             format: .RGBAf, colorSpace: nil)
        return (Double(px[0]), Double(px[1]), Double(px[2]))
    }

    /// The selection of one spot (white = selected): shape × colour scope × brightness range.
    static func spotMask(_ s: SelectiveSpot, image img: CIImage, long: Double) -> CIImage {
        let extent = img.extent
        let W = extent.width, H = extent.height
        let center = CGPoint(x: extent.minX + CGFloat(s.centerX) * W, y: extent.minY + CGFloat(1 - s.centerY) * H)
        var mask: CIImage
        if s.mode == .fullImage {
            mask = CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: extent)
        } else {
            let ax = max(2, CGFloat(s.width) * W), ay = max(2, CGFloat(s.height) * H)
            let f = CGFloat(min(max(s.feather / 100, 0.01), 1))
            let shape: CIImage
            switch s.shape {
            case .ellipse:
                // Unit circle (radius 1000), squeezed to the ellipse.
                let g = CIFilter.radialGradient()
                g.center = .zero; g.radius0 = Float(1000 * (1 - f)); g.radius1 = 1000
                g.color0 = CIColor(red: 1, green: 1, blue: 1); g.color1 = CIColor(red: 0, green: 0, blue: 0)
                shape = (g.outputImage ?? CIImage.empty()).transformed(by: CGAffineTransform(scaleX: ax / 1000, y: ay / 1000))
            case .rectangle:
                // Built small (1000 units for the longer half-side) and blurred for the transition.
                let u = 1000 / max(ax, ay)
                let rx = ax * u, ry = ay * u
                let inner = CGRect(x: -rx * (1 - f / 2), y: -ry * (1 - f / 2), width: 2 * rx * (1 - f / 2), height: 2 * ry * (1 - f / 2))
                let black = CIImage(color: CIColor(red: 0, green: 0, blue: 0))
                let box = CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: inner).composited(over: black)
                    .cropped(to: inner.insetBy(dx: -2200, dy: -2200))
                let soft = box.applyingGaussianBlur(sigma: Double(max(1, min(rx, ry) * f * 0.45)))
                shape = soft.composited(over: black).transformed(by: CGAffineTransform(scaleX: 1 / u, y: 1 / u))
            }
            let rotate = CGAffineTransform(rotationAngle: CGFloat(s.angle * .pi / 180))
            mask = shape.transformed(by: rotate.concatenating(CGAffineTransform(translationX: center.x, y: center.y)))
                .cropped(to: extent)
        }
        if s.scope < 99.5 {
            // Distance to the colour under the centre, in a gamma-encoded opponent space (L, r−g, yellow−blue).
            let ref = sampleColor(img, at: center, radius: max(2, long * 0.008))
            func enc(_ v: Double) -> Double { v <= 0.0031308 ? 12.92 * max(v, 0) : 1.055 * pow(v, 1 / 2.4) - 0.055 }
            let (er, eg, eb) = (enc(ref.0), enc(ref.1), enc(ref.2))
            let rowL = (0.3, 0.59, 0.11), rowA = (0.5, -0.5, 0.0), rowB = (0.25, 0.25, -0.5)
            func dot(_ r: (Double, Double, Double)) -> Double { r.0 * er + r.1 * eg + r.2 * eb }
            let opp = img.applyingFilter("CILinearToSRGBToneCurve").applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: rowL.0, y: rowL.1, z: rowL.2, w: 0),
                "inputGVector": CIVector(x: rowA.0, y: rowA.1, z: rowA.2, w: 0),
                "inputBVector": CIVector(x: rowB.0, y: rowB.1, z: rowB.2, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(x: -dot(rowL), y: -dot(rowA), z: -dot(rowB), w: 1)])
            let squared = opp.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: opp])
            // weight = 1 − d²/t², colour differences count more than brightness differences.
            let t = 0.03 + pow(s.scope / 100, 1.5) * 0.45, t2 = t * t
            let row = CIVector(x: -0.6 / t2, y: -2.5 / t2, z: -2.5 / t2, w: 0)
            var near = squared.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": row, "inputGVector": row, "inputBVector": row,
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputBiasVector": CIVector(x: 1, y: 1, z: 1, w: 1)])
                .applyingFilter("CIColorClamp")
            near = smoothed(near)
            near = CIMath.blur(near, max(0.7, long * 0.0012)).cropped(to: extent)
            mask = mask.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: near]).cropped(to: extent)
        }
        if s.lumaLow > 0.5 || s.lumaHigh < 99.5 {
            // Perceptual brightness between low and high, with soft 8 % edges.
            let p = CIMath.lumaGrey(img).applyingFilter("CIColorClamp").applyingFilter("CIGammaAdjust", parameters: ["inputPower": 1 / 2.2])
            let soft = 0.08
            func ramp(_ at: Double, rising: Bool) -> CIImage {
                let k = (rising ? 1 : -1) / soft, b = rising ? -(at - soft) / soft : (at + soft) / soft
                return p.applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: k, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: k, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: k, w: 0), "inputBiasVector": CIVector(x: b, y: b, z: b, w: 0)])
                    .applyingFilter("CIColorClamp")
            }
            var range = CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: extent)
            if s.lumaLow > 0.5 { range = ramp(s.lumaLow / 100, rising: true) }
            if s.lumaHigh < 99.5 {
                range = range.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: ramp(s.lumaHigh / 100, rising: false)])
            }
            range = CIMath.blur(smoothed(range.cropped(to: extent)), max(0.7, long * 0.0008)).cropped(to: extent)
            mask = mask.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: range]).cropped(to: extent)
        }
        return mask
    }

    /// Smoothstep on a 0…1 grey image.
    private static func smoothed(_ i: CIImage) -> CIImage {
        i.applyingFilter("CIToneCurve", parameters: [
            "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: 0.25, y: 0.16),
            "inputPoint2": CIVector(x: 0.5, y: 0.5), "inputPoint3": CIVector(x: 0.75, y: 0.84),
            "inputPoint4": CIVector(x: 1, y: 1)])
    }

    /// Applies the spots in order. An excluding spot brings back the photo as it was before the spots.
    /// `showMask`: tints that spot's selection red (preview only).
    static func applySpots(_ input: CIImage, spots: [SelectiveSpot], long: Double, showMask: UUID?) -> CIImage {
        var img = input
        let extent = img.extent
        let before = input
        for s in spots where s.enabled || s.id == showMask {
            let wantsMask = s.id == showMask
            guard !s.isNeutral || wantsMask else { continue }
            let mask = spotMask(s, image: img, long: long)
            if s.enabled && !s.isNeutral {
                if s.mode == .excluding {
                    img = blend(before, over: img, mask: mask)
                } else {
                    var edited = img
                    if s.blur > 0 { edited = CIMath.blur(edited, s.blur / 100 * long * 0.01) }
                    edited = s.regionEdit.apply(edited, mask: mask, long: long)
                    if s.hue != 0 {
                        edited = edited.applyingFilter("CIHueAdjust", parameters: [kCIInputAngleKey: s.hue * .pi / 180])
                    }
                    img = blend(edited.cropped(to: extent), over: img, mask: mask)
                }
            }
            if wantsMask {
                let red = CIImage(color: CIColor(red: 1, green: 0.12, blue: 0.18)).cropped(to: extent)
                img = blend(CIMath.mix(img, red, 0.5), over: img, mask: mask)
            }
        }
        return img.cropped(to: extent)
    }
}
