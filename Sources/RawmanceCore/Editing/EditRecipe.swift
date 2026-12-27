import Foundation
import CoreGraphics

/// Overall look applied on top of the corrective adjustments.
public enum EditStyle: String, Codable, Sendable, CaseIterable, Identifiable {
    case natural, vivid, dramatic, soft
    case cinematic, golden, nordic, portra, moody, pastel
    case crossProcess = "crossprocess"
    case film, matte, fade
    case bleachBypass = "bleach"
    case highKey = "highkey", lowKey = "lowkey"
    case bw, sepia, selenium, infrared
    // Professional looks (definitions in LookCatalog.swift)
    case portraitClean = "portraitclean"
    case portraitWarmSkin = "portraitwarmskin"
    case portraitSoftGlow = "portraitsoftglow"
    case portraitEditorial = "portraiteditorial"
    case portraitBridal = "portraitbridal"
    case portraitGolden = "portraitgolden"
    case portraitStudioMatte = "portraitstudiomatte"
    case portraitRosy = "portraitrosy"
    case portraitBeauty = "portraitbeauty"
    case portraitMoody = "portraitmoody"
    case portraitClassicFilm = "portraitclassicfilm"
    case portraitFashionCool = "portraitfashioncool"
    case landAlpine = "landalpine"
    case landLush = "landlush"
    case landDesert = "landdesert"
    case landOcean = "landocean"
    case landAutumn = "landautumn"
    case landMist = "landmist"
    case landEpicSky = "landepicsky"
    case landTropical = "landtropical"
    case landEarth = "landearth"
    case landNationalPark = "landnationalpark"
    case landCoastal = "landcoastal"
    case landHighlands = "landhighlands"
    case landGlacier = "landglacier"
    case landSavannah = "landsavannah"
    case streetGrit = "streetgrit"
    case streetUrbanCool = "streeturbancool"
    case streetConcrete = "streetconcrete"
    case streetMetroTeal = "streetmetroteal"
    case streetDocumentary = "streetdocumentary"
    case streetRain = "streetrain"
    case streetSunlit = "streetsunlit"
    case streetFaded = "streetfaded"
    case streetNeoPastel = "streetneopastel"
    case streetGritty = "streetgritty"
    case cineTealOrange = "cinetealorange"
    case cineBlockbuster = "cineblockbuster"
    case cineIndie = "cineindie"
    case cineNoirColor = "cinenoircolor"
    case cineWestern = "cinewestern"
    case cineSciFi = "cinescifi"
    case cineThriller = "cinethriller"
    case cineRomance = "cineromance"
    case cineFantasy = "cinefantasy"
    case cineNightDrama = "cinenightdrama"
    case cineRetro70 = "cineretro70"
    case cineMuted = "cinemuted"
    case stockWarm160 = "stockwarm160"
    case stockWarm400 = "stockwarm400"
    case stockSlide50 = "stockslide50"
    case stockSlide100 = "stockslide100"
    case stockConsumer200 = "stockconsumer200"
    case stockCine500T = "stockcine500t"
    case stockExpired = "stockexpired"
    case stockInstant = "stockinstant"
    case stockChrome = "stockchrome"
    case stockPro800 = "stockpro800"
    case stockPushed1600 = "stockpushed1600"
    case stockSoft100 = "stocksoft100"
    case vint70s = "vint70s"
    case vint80s = "vint80s"
    case vint60s = "vint60s"
    case vintInstantFade = "vintinstantfade"
    case vintPostcard = "vintpostcard"
    case vintLomo = "vintlomo"
    case vintTeal = "vintteal"
    case vintDustyRose = "vintdustyrose"
    case vintSunBleached = "vintsunbleached"
    case vintKodachromeish = "vintkodachromeish"
    case moodSpring = "moodspring"
    case moodSummer = "moodsummer"
    case moodAutumn = "moodautumn"
    case moodWinter = "moodwinter"
    case moodRainy = "moodrainy"
    case moodGoldenAfternoon = "moodgoldenafternoon"
    case moodBlueHour = "moodbluehour"
    case moodFoggy = "moodfoggy"
    case moodMelancholy = "moodmelancholy"
    case moodDreamy = "mooddreamy"
    case nightNeon = "nightneon"
    case nightCityLights = "nightcitylights"
    case nightTungstenFix = "nighttungstenfix"
    case nightCyberpunk = "nightcyberpunk"
    case nightMoonlight = "nightmoonlight"
    case nightStars = "nightstars"
    case foodFresh = "foodfresh"
    case foodRustic = "foodrustic"
    case foodProduct = "foodproduct"
    case foodDarkMoody = "fooddarkmoody"
    case foodBakery = "foodbakery"
    case foodCleanWhite = "foodcleanwhite"
    case bwSoft = "bwsoft"
    case bwHighContrast = "bwhighcontrast"
    case bwMatte = "bwmatte"
    case bwRedFilter = "bwredfilter"
    case bwGreenFilter = "bwgreenfilter"
    case bwBlueFilter = "bwbluefilter"
    case bwPlatinum = "bwplatinum"
    case bwCyanotype = "bwcyanotype"
    case bwWarmTone = "bwwarmtone"
    case bwNoir = "bwnoir"
    // Dark galleries and indoor events with spotlights and mixed light (GalleryLooks.swift)
    case galleryClean = "galleryclean"
    case galleryWarm = "gallerywarm"
    case galleryPop = "gallerypop"
    case gallerySpotlight = "galleryspotlight"
    case galleryMoody = "gallerymoody"
    case galleryMono = "gallerymono"
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .natural: "Natural"
        case .vivid: "Vivid"
        case .dramatic: "Dramatic"
        case .soft: "Soft"
        case .cinematic: "Cinematic"
        case .golden: "Golden Hour"
        case .nordic: "Cool Nordic"
        case .portra: "Portrait Film"
        case .moody: "Moody"
        case .pastel: "Pastel"
        case .crossProcess: "Cross Process"
        case .film: "Film"
        case .matte: "Matte"
        case .fade: "Faded"
        case .bleachBypass: "Bleach Bypass"
        case .highKey: "High Key"
        case .lowKey: "Low Key"
        case .bw: "Black & White"
        case .sepia: "Sepia"
        case .selenium: "Selenium"
        case .infrared: "Infrared B&W"
        default: LookCatalog.def(self)?.title ?? rawValue
        }
    }

    /// Groups for menus.
    public enum Family: String, CaseIterable, Sendable, Identifiable {
        case classic = "Classic", color = "Colour", film = "Film & Fade", light = "Light"
        case portrait = "Portrait", gallery = "Gallery & Events", landscape = "Landscape & Travel", urban = "Street & Urban", cinema = "Cinema"
        case stock = "Film Stock", vintage = "Vintage", seasons = "Seasons & Mood", night = "Night & Neon"
        case food = "Food & Product", mono = "Black & White"
        public var id: String { rawValue }
        public var styles: [EditStyle] { EditStyle.allCases.filter { $0.family == self } }
    }

    public var family: Family {
        switch self {
        case .natural, .vivid, .dramatic, .soft: .classic
        case .cinematic, .golden, .nordic, .portra, .moody, .pastel, .crossProcess: .color
        case .film, .matte, .fade, .bleachBypass: .film
        case .highKey, .lowKey: .light
        case .bw, .sepia, .selenium, .infrared: .mono
        default: LookCatalog.def(self)?.family ?? .classic
        }
    }

    public var isMonochrome: Bool { family == .mono || self == .galleryMono }
}

/// Parts of a recipe that can be copied / pasted / saved in a preset independently.
public enum EditGroup: String, Codable, Sendable, CaseIterable, Identifiable {
    case look, light, color, detail, effects, advanced, local, geometry
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .look: "Look"
        case .light: "Light"
        case .color: "Colour"
        case .detail: "Detail"
        case .effects: "Effects"
        case .advanced: "Advanced"
        case .local: "Masks & Retouch"
        case .geometry: "Crop & Rotate"
        }
    }
    /// Everything except crop/rotation, which belongs to one particular photo.
    public static let creative: Set<EditGroup> = [.look, .light, .color, .detail, .effects, .advanced, .local]
}

/// The complete set of edit decisions for one photo. Produced by the local rules, by an AI
/// provider or by hand; everything is relative to the camera's own rendering, and every value is
/// clamped to a safe range before use so a bad AI answer can never wreck an image.
public struct EditRecipe: Codable, Sendable, Hashable {
    /// Short human description, e.g. "football match, harsh daylight".
    public var scene: String = ""
    public var style: EditStyle = .natural
    /// How strongly the look's colour/tone treatment is applied. 0…1.5 (1 = as designed)
    public var lookStrength: Double = 1
    /// Normalise brightness automatically (per photo) before `exposure` is applied.
    public var autoExposure: Bool = true
    /// Exposure bias in EV on top of the automatic exposure normalisation. −2…2
    public var exposure: Double = 0
    /// White-balance shift in Kelvin, + warmer. −2000…2000
    public var temperature: Double = 0
    /// + magenta, − green. −50…50
    public var tint: Double = 0
    /// − recovers bright areas. −100…100
    public var highlights: Double = 0
    /// + lifts dark areas. −100…100
    public var shadows: Double = 0
    /// −50…50
    public var contrast: Double = 0
    /// −50…80
    public var vibrance: Double = 0
    /// −50…50
    public var saturation: Double = 0
    /// Local contrast / "pop". 0…100
    public var clarity: Double = 0
    /// Recovers bright skies and clouds: darkens and adds structure only to bright areas towards the
    /// top of the frame (edge-aware mask), so the ground keeps its light. 0…100
    public var skyRecovery: Double = 0
    /// Neutralises the camera's colour cast, measured on near-grey pixels of each photo. `temperature`
    /// and `tint` then act as a creative shift on top. 0…100 (strength)
    public var autoWhiteBalance: Double = 0
    /// Per-photo black/white points and edge-aware shadow opening. 0…100 (strength)
    public var autoTone: Double = 0
    /// Restricts sharpening to edges so skies, skin and noise stay smooth. 0…100
    public var sharpenMasking: Double = 0
    /// 0…100
    public var sharpen: Double = 0
    /// 0…100
    public var noiseReduction: Double = 0
    /// 0…100
    public var vignette: Double = 0
    /// Levels end points. −100…100
    public var whites: Double = 0
    public var blacks: Double = 0
    /// Smooth filmic compression of bright highlights. 0…100
    public var highlightRollOff: Double = 0
    /// Contrast concentrated in the midtones without clipping extremes. −50…50
    public var midtoneContrast: Double = 0
    /// + removes haze, − adds it. −100…100
    public var dehaze: Double = 0
    /// Fine detail; − smooths. −100…100
    public var texture: Double = 0
    /// Suppresses purple/cyan chromatic aberration fringes on high-contrast edges. 0…100
    public var defringe: Double = 0
    /// Barrel (−) / pincushion (+) lens distortion correction. −50…50
    public var lensDistortion: Double = 0
    /// Tone curves: output at inputs 0, .25, .5, .75, 1 (nil = straight).
    public var curve: [Double]?
    public var curveRed: [Double]?
    public var curveGreen: [Double]?
    public var curveBlue: [Double]?
    /// Colour mixer, one value per band (red, orange, yellow, green, aqua, blue, purple, magenta). −100…100
    public var hslHue: [Double] = []
    public var hslSaturation: [Double] = []
    public var hslLuminance: [Double] = []
    /// Colour grading: hue 0…360, saturation 0…100 per range; balance −100…100 (+ = more highlights).
    public var gradeShadowHue: Double = 220
    public var gradeShadowSat: Double = 0
    public var gradeMidHue: Double = 40
    public var gradeMidSat: Double = 0
    public var gradeHighlightHue: Double = 45
    public var gradeHighlightSat: Double = 0
    public var gradeBalance: Double = 0
    /// Imported creative LUT (.cube) by name, and its amount 0…1.
    public var lutName: String?
    public var lutAmount: Double = 1
    /// Film grain amount and size. 0…100
    public var grain: Double = 0
    public var grainSize: Double = 30
    /// Local adjustments through on-device masks (subject, background, sky). EV −2…2 / −100…100
    public var subjectExposure: Double = 0
    public var subjectSaturation: Double = 0
    public var backgroundExposure: Double = 0
    public var backgroundSaturation: Double = 0
    /// Fake shallow depth of field. 0…100
    public var backgroundBlur: Double = 0
    /// Separate edits for the subject and the background (each through its mask): contrast −50…50,
    /// highlights/shadows −100…100, temperature −2000…2000 K, tint −50…50, vibrance −50…80,
    /// clarity/texture −100…100 (negative softens).
    public var subjectContrast: Double = 0
    public var subjectHighlights: Double = 0
    public var subjectShadows: Double = 0
    public var subjectTemperature: Double = 0
    public var subjectTint: Double = 0
    public var subjectVibrance: Double = 0
    public var subjectClarity: Double = 0
    public var subjectTexture: Double = 0
    public var backgroundContrast: Double = 0
    public var backgroundHighlights: Double = 0
    public var backgroundShadows: Double = 0
    public var backgroundTemperature: Double = 0
    public var backgroundTint: Double = 0
    public var backgroundVibrance: Double = 0
    public var backgroundClarity: Double = 0
    public var backgroundTexture: Double = 0
    /// What counts as the subject: 0 = automatic (main subject, else people), 1 = people, 2 = main subject.
    public var subjectMask: Int = 0
    /// Graduated sky filter: exposure / saturation of the top of the frame (subject excluded),
    /// fading out over the top `skyCoverage` percent of the frame (10…90), tilted by `skyAngle` degrees.
    public var skyExposure: Double = 0
    public var skySaturation: Double = 0
    public var skyCoverage: Double = 45
    public var skyAngle: Double = 0
    /// Radial mask adjustments (spotlight or custom off-centre vignette).
    public var radialExposure: Double = 0
    public var radialContrast: Double = 0
    public var radialSaturation: Double = 0
    public var radialCenterX: Double = 0.5
    public var radialCenterY: Double = 0.5
    public var radialRadius: Double = 0.4
    public var radialFeather: Double = 50
    /// false = affects outside the circle, true = affects inside the circle.
    public var radialInvert: Bool = false
    /// Smooths skin of people (mask from person segmentation + skin tones). 0…100
    public var skinSmoothing: Double = 0
    /// Rotation to level the horizon, degrees. −10…10
    public var straighten: Double = 0
    /// Quarter turns clockwise, 0…3 (applied before everything else).
    public var quarterTurns: Int = 0
    public var flipHorizontal: Bool = false
    public var flipVertical: Bool = false
    /// Optional crop, normalised (0…1) with a top-left origin, relative to the rotated/levelled frame.
    public var crop: CGRect?
    /// Expert tools of the Advanced tab (wavelets, tone equalizer, deconvolution, RAW engine, …).
    public var advanced = AdvancedSettings()
    /// Selective editing: local adjustment spots, applied in order.
    public var spots: [SelectiveSpot] = []
    /// Who made the decisions ("Rules", "Ollama · gemma4", "Manual", …).
    public var source: String = "Rules"

    public init() {}

    /// No edits at all: the camera's own rendering of the RAW (or the JPEG as shot), without
    /// automatic exposure, tone, white balance or levelling.
    public static var original: EditRecipe {
        var r = EditRecipe()
        r.autoExposure = false
        r.source = "Original"
        return r
    }

    /// Tolerant decoding: fields added in later versions get their defaults, and an unknown
    /// value (e.g. a look from a newer version) never makes the whole cache unreadable.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            ((try? c.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
        }
        let d = EditRecipe()
        scene = v(.scene, d.scene)
        style = v(.style, d.style)
        lookStrength = v(.lookStrength, d.lookStrength)
        autoExposure = v(.autoExposure, d.autoExposure)
        exposure = v(.exposure, d.exposure)
        temperature = v(.temperature, d.temperature)
        tint = v(.tint, d.tint)
        highlights = v(.highlights, d.highlights)
        shadows = v(.shadows, d.shadows)
        contrast = v(.contrast, d.contrast)
        vibrance = v(.vibrance, d.vibrance)
        saturation = v(.saturation, d.saturation)
        clarity = v(.clarity, d.clarity)
        skyRecovery = v(.skyRecovery, d.skyRecovery)
        autoWhiteBalance = v(.autoWhiteBalance, d.autoWhiteBalance)
        autoTone = v(.autoTone, d.autoTone)
        sharpenMasking = v(.sharpenMasking, d.sharpenMasking)
        sharpen = v(.sharpen, d.sharpen)
        noiseReduction = v(.noiseReduction, d.noiseReduction)
        vignette = v(.vignette, d.vignette)
        straighten = v(.straighten, d.straighten)
        whites = v(.whites, d.whites); blacks = v(.blacks, d.blacks)
        highlightRollOff = v(.highlightRollOff, d.highlightRollOff)
        midtoneContrast = v(.midtoneContrast, d.midtoneContrast)
        dehaze = v(.dehaze, d.dehaze); texture = v(.texture, d.texture)
        defringe = v(.defringe, d.defringe); lensDistortion = v(.lensDistortion, d.lensDistortion)
        curve = v(.curve, d.curve); curveRed = v(.curveRed, d.curveRed)
        curveGreen = v(.curveGreen, d.curveGreen); curveBlue = v(.curveBlue, d.curveBlue)
        hslHue = v(.hslHue, d.hslHue); hslSaturation = v(.hslSaturation, d.hslSaturation)
        hslLuminance = v(.hslLuminance, d.hslLuminance)
        gradeShadowHue = v(.gradeShadowHue, d.gradeShadowHue); gradeShadowSat = v(.gradeShadowSat, d.gradeShadowSat)
        gradeMidHue = v(.gradeMidHue, d.gradeMidHue); gradeMidSat = v(.gradeMidSat, d.gradeMidSat)
        gradeHighlightHue = v(.gradeHighlightHue, d.gradeHighlightHue)
        gradeHighlightSat = v(.gradeHighlightSat, d.gradeHighlightSat)
        gradeBalance = v(.gradeBalance, d.gradeBalance)
        lutName = v(.lutName, d.lutName); lutAmount = v(.lutAmount, d.lutAmount)
        grain = v(.grain, d.grain); grainSize = v(.grainSize, d.grainSize)
        subjectExposure = v(.subjectExposure, d.subjectExposure)
        subjectSaturation = v(.subjectSaturation, d.subjectSaturation)
        backgroundExposure = v(.backgroundExposure, d.backgroundExposure)
        backgroundSaturation = v(.backgroundSaturation, d.backgroundSaturation)
        backgroundBlur = v(.backgroundBlur, d.backgroundBlur)
        subjectContrast = v(.subjectContrast, d.subjectContrast)
        subjectHighlights = v(.subjectHighlights, d.subjectHighlights)
        subjectShadows = v(.subjectShadows, d.subjectShadows)
        subjectTemperature = v(.subjectTemperature, d.subjectTemperature)
        subjectTint = v(.subjectTint, d.subjectTint)
        subjectVibrance = v(.subjectVibrance, d.subjectVibrance)
        subjectClarity = v(.subjectClarity, d.subjectClarity)
        subjectTexture = v(.subjectTexture, d.subjectTexture)
        backgroundContrast = v(.backgroundContrast, d.backgroundContrast)
        backgroundHighlights = v(.backgroundHighlights, d.backgroundHighlights)
        backgroundShadows = v(.backgroundShadows, d.backgroundShadows)
        backgroundTemperature = v(.backgroundTemperature, d.backgroundTemperature)
        backgroundTint = v(.backgroundTint, d.backgroundTint)
        backgroundVibrance = v(.backgroundVibrance, d.backgroundVibrance)
        backgroundClarity = v(.backgroundClarity, d.backgroundClarity)
        backgroundTexture = v(.backgroundTexture, d.backgroundTexture)
        subjectMask = v(.subjectMask, d.subjectMask)
        skyExposure = v(.skyExposure, d.skyExposure); skySaturation = v(.skySaturation, d.skySaturation)
        skyCoverage = v(.skyCoverage, d.skyCoverage); skyAngle = v(.skyAngle, d.skyAngle)
        radialExposure = v(.radialExposure, d.radialExposure)
        radialContrast = v(.radialContrast, d.radialContrast)
        radialSaturation = v(.radialSaturation, d.radialSaturation)
        radialCenterX = v(.radialCenterX, d.radialCenterX)
        radialCenterY = v(.radialCenterY, d.radialCenterY)
        radialRadius = v(.radialRadius, d.radialRadius)
        radialFeather = v(.radialFeather, d.radialFeather)
        radialInvert = v(.radialInvert, d.radialInvert)
        skinSmoothing = v(.skinSmoothing, d.skinSmoothing)
        quarterTurns = v(.quarterTurns, d.quarterTurns)
        flipHorizontal = v(.flipHorizontal, d.flipHorizontal)
        flipVertical = v(.flipVertical, d.flipVertical)
        crop = v(.crop, d.crop)
        advanced = v(.advanced, d.advanced)
        spots = v(.spots, d.spots)
        source = v(.source, d.source)
    }

    public func clamped() -> EditRecipe {
        var r = self
        func c(_ v: Double, _ lo: Double, _ hi: Double) -> Double { v.isFinite ? min(max(v, lo), hi) : 0 }
        r.lookStrength = lookStrength.isFinite ? min(max(lookStrength, 0), 1.5) : 1
        r.exposure = c(exposure, -2, 2)
        r.temperature = c(temperature, -2000, 2000)
        r.tint = c(tint, -50, 50)
        r.highlights = c(highlights, -100, 100)
        r.shadows = c(shadows, -100, 100)
        r.contrast = c(contrast, -50, 50)
        r.vibrance = c(vibrance, -50, 80)
        r.saturation = c(saturation, -50, 50)
        r.clarity = c(clarity, 0, 100)
        r.skyRecovery = c(skyRecovery, 0, 100)
        r.autoWhiteBalance = c(autoWhiteBalance, 0, 100)
        r.autoTone = c(autoTone, 0, 100)
        r.sharpenMasking = c(sharpenMasking, 0, 100)
        r.sharpen = c(sharpen, 0, 100)
        r.noiseReduction = c(noiseReduction, 0, 100)
        r.vignette = c(vignette, 0, 100)
        r.straighten = c(straighten, -10, 10)
        r.quarterTurns = ((quarterTurns % 4) + 4) % 4
        r.whites = c(whites, -100, 100); r.blacks = c(blacks, -100, 100)
        r.highlightRollOff = c(highlightRollOff, 0, 100)
        r.midtoneContrast = c(midtoneContrast, -50, 50)
        r.dehaze = c(dehaze, -100, 100); r.texture = c(texture, -100, 100)
        r.defringe = c(defringe, 0, 100); r.lensDistortion = c(lensDistortion, -50, 50)
        func curve(_ a: [Double]?) -> [Double]? {
            guard let a, a.count == 5 else { return nil }
            let v = a.map { c($0, 0, 1) }
            return v == Self.identityCurve ? nil : v
        }
        r.curve = curve(self.curve); r.curveRed = curve(curveRed)
        r.curveGreen = curve(curveGreen); r.curveBlue = curve(curveBlue)
        func bands(_ a: [Double]) -> [Double] {
            let v = (0..<8).map { $0 < a.count ? c(a[$0], -100, 100) : 0 }
            return v.allSatisfy { $0 == 0 } ? [] : v
        }
        r.hslHue = bands(hslHue); r.hslSaturation = bands(hslSaturation); r.hslLuminance = bands(hslLuminance)
        func hue(_ h: Double) -> Double { h.isFinite ? (h.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) : 0 }
        r.gradeShadowHue = hue(gradeShadowHue); r.gradeMidHue = hue(gradeMidHue); r.gradeHighlightHue = hue(gradeHighlightHue)
        r.gradeShadowSat = c(gradeShadowSat, 0, 100); r.gradeMidSat = c(gradeMidSat, 0, 100)
        r.gradeHighlightSat = c(gradeHighlightSat, 0, 100); r.gradeBalance = c(gradeBalance, -100, 100)
        r.lutAmount = lutName == nil ? 1 : c(lutAmount, 0, 1)
        if lutName?.isEmpty == true { r.lutName = nil }
        r.grain = c(grain, 0, 100); r.grainSize = c(grainSize, 0, 100)
        r.subjectExposure = c(subjectExposure, -2, 2); r.subjectSaturation = c(subjectSaturation, -100, 100)
        r.backgroundExposure = c(backgroundExposure, -2, 2); r.backgroundSaturation = c(backgroundSaturation, -100, 100)
        r.backgroundBlur = c(backgroundBlur, 0, 100)
        r.subjectContrast = c(subjectContrast, -50, 50)
        r.subjectHighlights = c(subjectHighlights, -100, 100)
        r.subjectShadows = c(subjectShadows, -100, 100)
        r.subjectTemperature = c(subjectTemperature, -2000, 2000)
        r.subjectTint = c(subjectTint, -50, 50)
        r.subjectVibrance = c(subjectVibrance, -50, 80)
        r.subjectClarity = c(subjectClarity, -100, 100)
        r.subjectTexture = c(subjectTexture, -100, 100)
        r.backgroundContrast = c(backgroundContrast, -50, 50)
        r.backgroundHighlights = c(backgroundHighlights, -100, 100)
        r.backgroundShadows = c(backgroundShadows, -100, 100)
        r.backgroundTemperature = c(backgroundTemperature, -2000, 2000)
        r.backgroundTint = c(backgroundTint, -50, 50)
        r.backgroundVibrance = c(backgroundVibrance, -50, 80)
        r.backgroundClarity = c(backgroundClarity, -100, 100)
        r.backgroundTexture = c(backgroundTexture, -100, 100)
        r.subjectMask = min(max(subjectMask, 0), 2)
        r.skyExposure = c(skyExposure, -2, 2); r.skySaturation = c(skySaturation, -100, 100)
        r.skyCoverage = skyCoverage.isFinite ? min(max(skyCoverage, 10), 90) : 45
        r.skyAngle = c(skyAngle, -180, 180)
        r.radialExposure = c(radialExposure, -2, 2)
        r.radialContrast = c(radialContrast, -50, 50)
        r.radialSaturation = c(radialSaturation, -100, 100)
        r.radialCenterX = radialCenterX.isFinite ? min(max(radialCenterX, 0), 1) : 0.5
        r.radialCenterY = radialCenterY.isFinite ? min(max(radialCenterY, 0), 1) : 0.5
        r.radialRadius = radialRadius.isFinite ? min(max(radialRadius, 0.05), 1.0) : 0.4
        r.radialFeather = radialFeather.isFinite ? min(max(radialFeather, 0), 100) : 50
        r.skinSmoothing = c(skinSmoothing, 0, 100)
        if let crop {
            // Small crops are allowed: Align crops tightly around a distant ball.
            let x = c(crop.minX, 0, 0.98), y = c(crop.minY, 0, 0.98)
            let w = c(crop.width, 0.02, 1 - x), h = c(crop.height, 0.02, 1 - y)
            // Ignore near-full-frame crops; they only lose pixels.
            r.crop = (w * h > 0.97) ? nil : CGRect(x: x, y: y, width: w, height: h)
        }
        r.advanced = advanced.clamped()
        r.spots = spots.prefix(Self.maxSpots).map { $0.clamped() }
        return r
    }

    public static let maxSpots = 24

    /// Copies the chosen groups of `other` into this recipe.
    public mutating func paste(_ other: EditRecipe, groups: Set<EditGroup>) {
        if groups.contains(.look) {
            style = other.style; lookStrength = other.lookStrength
            lutName = other.lutName; lutAmount = other.lutAmount
        }
        if groups.contains(.light) {
            autoExposure = other.autoExposure; exposure = other.exposure; contrast = other.contrast
            highlights = other.highlights; shadows = other.shadows; whites = other.whites; blacks = other.blacks
            highlightRollOff = other.highlightRollOff; midtoneContrast = other.midtoneContrast
            autoTone = other.autoTone; skyRecovery = other.skyRecovery
            curve = other.curve; curveRed = other.curveRed; curveGreen = other.curveGreen; curveBlue = other.curveBlue
        }
        if groups.contains(.color) {
            temperature = other.temperature; tint = other.tint; autoWhiteBalance = other.autoWhiteBalance
            vibrance = other.vibrance; saturation = other.saturation
            hslHue = other.hslHue; hslSaturation = other.hslSaturation; hslLuminance = other.hslLuminance
            gradeShadowHue = other.gradeShadowHue; gradeShadowSat = other.gradeShadowSat
            gradeMidHue = other.gradeMidHue; gradeMidSat = other.gradeMidSat
            gradeHighlightHue = other.gradeHighlightHue; gradeHighlightSat = other.gradeHighlightSat
            gradeBalance = other.gradeBalance
        }
        if groups.contains(.detail) {
            clarity = other.clarity; sharpen = other.sharpen; noiseReduction = other.noiseReduction
            sharpenMasking = other.sharpenMasking
            texture = other.texture; dehaze = other.dehaze; defringe = other.defringe
        }
        if groups.contains(.effects) {
            vignette = other.vignette; grain = other.grain; grainSize = other.grainSize
            lensDistortion = other.lensDistortion
        }
        if groups.contains(.advanced) { advanced = other.advanced }
        if groups.contains(.local) {
            spots = other.spots
            subjectExposure = other.subjectExposure; subjectSaturation = other.subjectSaturation
            backgroundExposure = other.backgroundExposure; backgroundSaturation = other.backgroundSaturation
            backgroundBlur = other.backgroundBlur; skyExposure = other.skyExposure; skySaturation = other.skySaturation
            subjectContrast = other.subjectContrast
            subjectHighlights = other.subjectHighlights
            subjectShadows = other.subjectShadows
            subjectTemperature = other.subjectTemperature
            subjectTint = other.subjectTint
            subjectVibrance = other.subjectVibrance
            subjectClarity = other.subjectClarity
            subjectTexture = other.subjectTexture
            backgroundContrast = other.backgroundContrast
            backgroundHighlights = other.backgroundHighlights
            backgroundShadows = other.backgroundShadows
            backgroundTemperature = other.backgroundTemperature
            backgroundTint = other.backgroundTint
            backgroundVibrance = other.backgroundVibrance
            backgroundClarity = other.backgroundClarity
            backgroundTexture = other.backgroundTexture
            subjectMask = other.subjectMask
            skyCoverage = other.skyCoverage; skyAngle = other.skyAngle
            radialExposure = other.radialExposure; radialContrast = other.radialContrast
            radialSaturation = other.radialSaturation
            radialCenterX = other.radialCenterX; radialCenterY = other.radialCenterY
            radialRadius = other.radialRadius; radialFeather = other.radialFeather; radialInvert = other.radialInvert
            skinSmoothing = other.skinSmoothing
        }
        if groups.contains(.geometry) {
            straighten = other.straighten; quarterTurns = other.quarterTurns
            flipHorizontal = other.flipHorizontal; flipVertical = other.flipVertical; crop = other.crop
            lensDistortion = other.lensDistortion
        }
    }

    public static let identityCurve: [Double] = [0, 0.25, 0.5, 0.75, 1]

    /// Band names of the colour mixer.
    public static let hslBands = ["Red", "Orange", "Yellow", "Green", "Aqua", "Blue", "Purple", "Magenta"]

    /// True when any colour-grading range has colour.
    public var hasGrading: Bool { gradeShadowSat > 0 || gradeMidSat > 0 || gradeHighlightSat > 0 }

    /// True when radial filter adjustments are active.
    public var hasRadialAdjustments: Bool {
        radialExposure != 0 || radialContrast != 0 || radialSaturation != 0
    }

    /// True when masks are needed (subject / person / sky / radial).
    public var hasLocalAdjustments: Bool {
        hasSubjectAdjustments || hasBackgroundAdjustments || skyExposure != 0 || skySaturation != 0 || skinSmoothing > 0 || hasRadialAdjustments
            || advanced.eyeLight > 0 || advanced.faceLight > 0 || advanced.faceExposure != 0 || advanced.exposeForFaces
    }

    public var hasSubjectAdjustments: Bool {
        subjectExposure != 0 || subjectSaturation != 0 || subjectContrast != 0 || subjectHighlights != 0 || subjectShadows != 0 || subjectTemperature != 0 || subjectTint != 0 || subjectVibrance != 0 || subjectClarity != 0 || subjectTexture != 0
    }

    public var hasBackgroundAdjustments: Bool {
        backgroundExposure != 0 || backgroundSaturation != 0 || backgroundBlur > 0 || backgroundContrast != 0 || backgroundHighlights != 0 || backgroundShadows != 0 || backgroundTemperature != 0 || backgroundTint != 0 || backgroundVibrance != 0 || backgroundClarity != 0 || backgroundTexture != 0
    }


    /// True when rotation, flips or a crop change the frame (so before/after can't be overlaid).
    public var changesGeometry: Bool { crop != nil || quarterTurns % 4 != 0 || flipHorizontal || flipVertical }

    /// One-line summary for the UI.
    public var summary: String {
        var parts: [String] = [style.title]
        if abs(lookStrength - 1) >= 0.05 { parts[0] += " \(Int((lookStrength * 100).rounded()))%" }
        func add(_ name: String, _ v: Double, _ unit: String = "") {
            guard abs(v) >= 1 else { return }
            parts.append("\(name) \(v > 0 ? "+" : "")\(Int(v.rounded()))\(unit)")
        }
        if !autoExposure { parts.append("Manual exposure") }
        if autoWhiteBalance >= 1 { parts.append("Auto WB") }
        if autoTone >= 1 { parts.append("Auto tone") }
        add("Sky recovery", skyRecovery)
        if abs(exposure) >= 0.05 { parts.append(String(format: "Exposure %+.1f EV", exposure)) }
        add("Temp", temperature, "K"); add("Tint", tint)
        add("Highlights", highlights); add("Shadows", shadows); add("Contrast", contrast)
        add("Vibrance", vibrance); add("Saturation", saturation); add("Clarity", clarity)
        add("Whites", whites); add("Blacks", blacks); add("Roll-off", highlightRollOff); add("Midtone", midtoneContrast)
        add("Dehaze", dehaze); add("Texture", texture); add("Defringe", defringe); add("Lens", lensDistortion)
        add("Sharpen", sharpen); add("Noise", noiseReduction); add("Vignette", vignette); add("Grain", grain)
        if curve != nil || curveRed != nil || curveGreen != nil || curveBlue != nil { parts.append("Curve") }
        if !hslHue.isEmpty || !hslSaturation.isEmpty || !hslLuminance.isEmpty { parts.append("Colour mixer") }
        if hasGrading { parts.append("Grading") }
        if let lutName { parts.append("LUT \(lutName)") }
        if hasLocalAdjustments { parts.append("Masks") }
        parts += advanced.activeTools
        let liveSpots = spots.filter { !$0.isNeutral }.count
        if liveSpots > 0 { parts.append(liveSpots == 1 ? "1 spot" : "\(liveSpots) spots") }
        if abs(straighten) >= 0.2 { parts.append(String(format: "Level %.1f°", straighten)) }
        if quarterTurns % 4 != 0 { parts.append("Rotate \(quarterTurns % 4 * 90)°") }
        if flipHorizontal || flipVertical { parts.append("Flip") }
        if crop != nil { parts.append("Crop") }
        return parts.joined(separator: " · ")
    }

    /// Stable fingerprint, used to skip re-exporting identical edits.
    public var fingerprint: String {
        let enc = JSONEncoder(); enc.outputFormatting = .sortedKeys
        var copy = self; copy.source = ""; copy.scene = ""
        let data = (try? enc.encode(copy)) ?? Data()
        var hash: UInt64 = 1469598103934665603
        for b in data { hash = (hash ^ UInt64(b)) &* 1099511628211 }
        return String(hash, radix: 16)
    }
}
