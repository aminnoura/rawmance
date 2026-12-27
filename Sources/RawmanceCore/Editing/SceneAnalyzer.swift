import Foundation
import CoreGraphics
import ImageIO
import Vision

public enum SceneCategory: String, Codable, Sendable, CaseIterable {
    case sports, portrait, people, landscape, sunset, night, indoor, food, architecture, wildlife, macro, general

    public var title: String {
        switch self {
        case .sports: "Sports"
        case .portrait: "Portrait"
        case .people: "People / Event"
        case .landscape: "Landscape"
        case .sunset: "Sunset"
        case .night: "Night"
        case .indoor: "Indoor"
        case .food: "Food"
        case .architecture: "Architecture"
        case .wildlife: "Wildlife"
        case .macro: "Nature / Macro"
        case .general: "General"
        }
    }
}

/// Everything the app learns about a photo on-device (no AI): Vision scene labels, faces, horizon,
/// subject position, Apple's aesthetics score, sharpness, brightness statistics and EXIF.
public struct SceneAnalysis: Codable, Sendable {
    public struct Label: Codable, Sendable { public var name: String; public var confidence: Double }

    public var labels: [Label] = []
    public var category: SceneCategory = .general
    public var faceCount = 0
    /// Best face capture quality (sharp, eyes open, good pose), 0…1.
    public var faceQuality: Double?
    /// Largest face area as a fraction of the frame.
    public var faceArea: Double = 0
    /// Largest face bounding box, normalised with top-left origin.
    public var faceBox: CGRect?
    /// Horizon tilt in degrees (positive = rotate clockwise to level), if detected.
    public var horizonAngle: Double?
    /// Main subject box, normalised with top-left origin.
    public var subject: CGRect?
    /// Apple's aesthetics score, −1…1.
    public var aesthetics: Double?
    public var isUtility = false
    public var sharpness: Double = 0
    /// Sharpness measured specifically inside the salient subject box (if detected).
    public var subjectSharpness: Double?
    /// Sharpness measured specifically inside the largest face box (if detected).
    public var faceSharpness: Double?
    /// Directional gradient anisotropy (≥ 1.0; high values ≥ 1.42 indicate motion blur / camera shake).
    public var motionAnisotropy: Double = 1.0
    /// Estimated lateral chromatic aberration (red/blue high-contrast edge fringing, 0…1).
    public var chromaticAberration: Double = 0
    /// `BlurDetector.version` that produced `sharpness` (nil = before versioning). A stale score is
    /// recomputed on its own, without redoing the rest of the analysis.
    public var sharpnessVersion: Int?

    // Brightness / colour statistics of the camera rendering (0…1, gamma encoded).
    public var meanLuma: Double = 0.5
    public var p01: Double = 0
    public var p99: Double = 1
    public var clipHigh: Double = 0
    public var clipLow: Double = 0
    public var meanRGB: [Double] = [0.5, 0.5, 0.5]
    public var meanSaturation: Double = 0.3
    /// Dominant 5 perceptual RGB colours (each [r, g, b] in 0…1).
    public var dominantColors: [[Double]] = []

    // EXIF
    public var iso: Double?
    public var exposureTime: Double?
    public var fNumber: Double?
    public var focalLength: Double?
    public var focalLength35mm: Double?
    public var exposureBias: Double?
    public var flashFired: Bool?
    public var whiteBalanceMode: String?
    public var meteringMode: String?
    /// Capture time, seconds since 1970.
    public var captureDate: Double?
    public var camera: String?
    public var lensModel: String?
    public var pixelWidth = 0
    public var pixelHeight = 0

    /// Faces that matter (eyes, smile, pose, …) and people seen from behind.
    public var people: PeopleAnalysis?
    /// `PeopleAnalyzer.version` that produced `people`; a stale one is redone on its own.
    public var peopleVersion: Int?

    /// Scene shows a performance (concert, stage): singing faces and closed eyes are part of it.
    public var isPerformance: Bool {
        let words = ["concert", "stage", "music", "musician", "singer", "singing", "guitar", "microphone", "performance", "dance", "theater"]
        return labels.contains { l in l.confidence > 0.2 && words.contains { l.name.lowercased().contains($0) } }
    }

    /// Worth looking for people in: faces were found, or it is a people / portrait / sports scene.
    public var mayHavePeople: Bool {
        faceCount > 0 || [.people, .portrait, .sports].contains(category)
    }

    /// Archived VNFeaturePrintObservation, used to group similar shots.
    public var featurePrint: Data?

    /// Classifies the type of blur relative to `threshold`.
    public func blurKind(threshold: Double) -> BlurKind {
        if sharpness < threshold {
            let slowShutter = (exposureTime ?? 0) >= (1.0 / 80.0)
            if motionAnisotropy >= 1.42 || (slowShutter && motionAnisotropy >= 1.28) {
                return .motion
            }
            return .defocus
        }
        if let fs = faceSharpness, faceArea > 0.025, fs < threshold * 0.45 {
            return .softSubject
        }
        if let ss = subjectSharpness, let s = subject, s.width * s.height > 0.04, ss < threshold * 0.42 {
            return .softSubject
        }
        return .sharp
    }

    /// Scene brightness from EXIF (EV at ISO 100): ~15 sunny, ~12 overcast, ~8 indoor, <5 night.
    public var lightEV: Double? {
        guard let t = exposureTime, t > 0, let n = fNumber, n > 0 else { return nil }
        return log2(n * n / t) - log2((iso ?? 100) / 100)
    }

    public var lightDescription: String {
        guard let ev = lightEV else { return "unknown light" }
        switch ev {
        case 14...: return "bright daylight"
        case 11..<14: return "daylight / overcast"
        case 8..<11: return "dim / indoor light"
        case 5..<8: return "low light"
        default: return "very low light / night"
        }
    }

    public var hour: Int? {
        guard let d = captureDate else { return nil }
        return Calendar.current.component(.hour, from: Date(timeIntervalSince1970: d))
    }

    public var topLabels: [String] { labels.prefix(6).map(\.name) }

    /// Compact text description for AI prompts (and for text-only providers instead of the image).
    public var promptDescription: String {
        var lines: [String] = []
        lines.append("Detected content (on-device classifier): \(topLabels.joined(separator: ", "))")
        lines.append("Scene category guess: \(category.title)")
        lines.append("Light: \(lightDescription)" + (hour.map { ", captured around \($0):00" } ?? ""))
        var exif: [String] = []
        if let iso { exif.append("ISO \(Int(iso))") }
        if let t = exposureTime { exif.append(t < 1 ? "1/\(Int((1 / t).rounded()))s" : String(format: "%.1fs", t)) }
        if let n = fNumber { exif.append(String(format: "f/%.1f", n)) }
        if let f = focalLength { exif.append("\(Int(f))mm") }
        if !exif.isEmpty { lines.append("Camera settings: " + exif.joined(separator: ", ")) }
        lines.append(String(format: "Brightness: mean %.2f, clipped highlights %.1f%%, clipped shadows %.1f%%",
                            meanLuma, clipHigh * 100, clipLow * 100))
        let cast = meanRGB[0] - meanRGB[2]
        lines.append(abs(cast) < 0.03 ? "Colour cast: neutral" : "Colour cast: \(cast > 0 ? "warm" : "cool") (\(String(format: "%.2f", cast)))")
        if faceCount > 0 {
            lines.append("Faces: \(faceCount), largest covers \(Int(faceArea * 100))% of frame")
        }
        return lines.joined(separator: "\n")
    }
}

public enum SceneAnalyzer {
    /// Bump when the analysis changes so cached analyses are recomputed.
    public static let version = 1

    public static func analyze(url: URL) -> SceneAnalysis? {
        guard let image = ImageLoader.thumbnail(url: url, maxPixel: 1024, applyOrientation: true) else { return nil }
        var a = SceneAnalysis()
        readEXIF(url: url, into: &a)
        a.sharpness = BlurDetector.sharpness(of: image) ?? 0
        a.motionAnisotropy = BlurDetector.motionAnisotropy(of: image)
        a.sharpnessVersion = BlurDetector.version
        measure(image, into: &a)
        runVision(image, into: &a)
        if let subject = a.subject {
            a.subjectSharpness = BlurDetector.sharpness(of: image, in: subject)
        }
        if let face = a.faceBox {
            a.faceSharpness = BlurDetector.sharpness(of: image, in: face)
        }
        a.category = categorize(a)
        a.people = a.mayHavePeople ? PeopleAnalyzer.analyze(url: url, image: image) : PeopleAnalysis()
        a.peopleVersion = PeopleAnalyzer.version
        return a
    }

    // MARK: - EXIF

    /// Thread-safe parser for EXIF timestamps ("yyyy:MM:dd HH:mm:ss" or ISO-like variants).
    public static func parseEXIFDate(_ raw: String, subsec: String? = nil) -> Double? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(whereSeparator: { $0 == ":" || $0 == "-" || $0 == " " || $0 == "T" })
        guard parts.count >= 6,
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]),
              let hh = Int(parts[3]), let mm = Int(parts[4]) else { return nil }
        let secPart = String(parts[5].prefix { $0.isNumber || $0 == "." })
        guard let ss = Double(secPart) else { return nil }
        var comps = DateComponents()
        comps.year = y; comps.month = m; comps.day = d
        comps.hour = hh; comps.minute = mm; comps.second = Int(ss)
        guard var t = Calendar(identifier: .gregorian).date(from: comps)?.timeIntervalSince1970 else { return nil }
        t += ss - floor(ss)
        if let sub = subsec?.trimmingCharacters(in: .whitespacesAndNewlines), !sub.isEmpty,
           let v = Double("0." + sub.filter(\.isNumber)) {
            t += v
        }
        return t
    }

    static func readEXIF(url: URL, into a: inout SceneAnalysis) {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return }
        a.pixelWidth = props[kCGImagePropertyPixelWidth] as? Int ?? 0
        a.pixelHeight = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        if let o = props[kCGImagePropertyOrientation] as? Int, (5...8).contains(o) {
            swap(&a.pixelWidth, &a.pixelHeight)
        }
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let aux = props[kCGImagePropertyExifAuxDictionary] as? [CFString: Any]
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any]

        if let exif {
            a.iso = (exif[kCGImagePropertyExifISOSpeedRatings] as? [Double])?.first
                ?? (exif[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first.map(Double.init)
            a.exposureTime = exif[kCGImagePropertyExifExposureTime] as? Double
            a.fNumber = exif[kCGImagePropertyExifFNumber] as? Double
            a.focalLength = exif[kCGImagePropertyExifFocalLength] as? Double
            a.focalLength35mm = (exif[kCGImagePropertyExifFocalLenIn35mmFilm] as? Double)
                ?? (exif[kCGImagePropertyExifFocalLenIn35mmFilm] as? Int).map(Double.init)
            a.exposureBias = exif[kCGImagePropertyExifExposureBiasValue] as? Double
            if let flash = exif[kCGImagePropertyExifFlash] as? Int {
                a.flashFired = (flash & 1) != 0
            }
            if let wb = exif[kCGImagePropertyExifWhiteBalance] as? Int {
                a.whiteBalanceMode = wb == 0 ? "Auto" : "Manual"
            }
            if let mm = exif[kCGImagePropertyExifMeteringMode] as? Int {
                a.meteringMode = switch mm {
                case 1: "Average"
                case 2: "Center-weighted"
                case 3: "Spot"
                case 4: "Multi-spot"
                case 5: "Pattern / Matrix"
                case 6: "Partial"
                default: nil
                }
            }
            a.lensModel = exif[kCGImagePropertyExifLensModel] as? String
            let subsec = exif[kCGImagePropertyExifSubsecTimeOriginal] as? String
                ?? exif[kCGImagePropertyExifSubsecTimeDigitized] as? String
            if let s = (exif[kCGImagePropertyExifDateTimeOriginal] as? String)
                ?? (exif[kCGImagePropertyExifDateTimeDigitized] as? String) {
                a.captureDate = parseEXIFDate(s, subsec: subsec)
            }
        }
        if a.lensModel == nil, let aux {
            a.lensModel = aux[kCGImagePropertyExifAuxLensModel] as? String
        }
        if let tiff {
            let make = (tiff[kCGImagePropertyTIFFMake] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let model = (tiff[kCGImagePropertyTIFFModel] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let model, !model.isEmpty {
                if let make, !make.isEmpty, !model.lowercased().hasPrefix(make.lowercased()) {
                    a.camera = "\(make) \(model)"
                } else {
                    a.camera = model
                }
            }
            if a.captureDate == nil, let s = tiff[kCGImagePropertyTIFFDateTime] as? String {
                a.captureDate = parseEXIFDate(s)
            }
        }
        if a.captureDate == nil,
           let vals = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey]) {
            a.captureDate = (vals.creationDate ?? vals.contentModificationDate)?.timeIntervalSince1970
        }
    }

    // MARK: - Histogram

    /// Luma/colour statistics of an image (gamma-encoded 0…1).
    public struct Stats {
        public var mean, p01, p50, p99, clipHigh, clipLow: Double
        public var rgb: [Double]
        public var saturation: Double
        public var dominantColors: [[Double]] = []
        public var chromaticAberration: Double = 0
    }

    public static func stats(of image: CGImage, size: Int = 256) -> Stats? {
        let scale = Double(size) / Double(max(image.width, image.height))
        let w = max(1, Int(Double(image.width) * scale)), h = max(1, Int(Double(image.height) * scale))
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ok: Bool = px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        var hist = [Int](repeating: 0, count: 256)
        var sr = 0.0, sg = 0.0, sb = 0.0, ssat = 0.0, sl = 0.0
        // 4×4×4 quantized RGB buckets for fast dominant colour palette extraction.
        var buckets = [(count: Int, r: Double, g: Double, b: Double)](repeating: (0, 0, 0, 0), count: 64)
        let n = w * h
        for i in 0..<n {
            let r = Double(px[i * 4]), g = Double(px[i * 4 + 1]), b = Double(px[i * 4 + 2])
            let l = 0.2126 * r + 0.7152 * g + 0.0722 * b
            hist[min(255, Int(l))] += 1
            sl += l; sr += r; sg += g; sb += b
            let mx = max(r, g, b), mn = min(r, g, b)
            ssat += mx > 0 ? (mx - mn) / mx : 0
            if l > 12 && l < 248 {
                let bi = (min(3, Int(r) / 64) << 4) | (min(3, Int(g) / 64) << 2) | min(3, Int(b) / 64)
                buckets[bi].count += 1
                buckets[bi].r += r / 255
                buckets[bi].g += g / 255
                buckets[bi].b += b / 255
            }
        }
        // Estimate lateral chromatic aberration on high-contrast edges (red/blue gradient mismatch vs green).
        var caSum = 0.0, caCount = 0
        if w > 4, h > 4 {
            for y in 1..<(h - 1) {
                let row = y * w
                for x in 1..<(w - 1) {
                    let i = (row + x) * 4
                    let gl = Int(px[i - 4 + 1]), gr = Int(px[i + 4 + 1])
                    let dg = abs(gr - gl)
                    guard dg > 45 else { continue }
                    let dr = abs(Int(px[i + 4]) - Int(px[i - 4]))
                    let db = abs(Int(px[i + 4 + 2]) - Int(px[i - 4 + 2]))
                    let fringe = Double(abs(dr - dg) + abs(db - dg)) / Double(dg * 2)
                    caSum += min(1.0, fringe)
                    caCount += 1
                }
            }
        }
        let ca = caCount > 16 ? min(1.0, caSum / Double(caCount)) : 0.0

        let sortedBuckets = buckets.filter { $0.count > 0 }.sorted { $0.count > $1.count }
        var palette: [[Double]] = []
        for b in sortedBuckets {
            let c = [b.r / Double(b.count), b.g / Double(b.count), b.b / Double(b.count)]
            let distinct = palette.allSatisfy { p in
                hypot(hypot(p[0] - c[0], p[1] - c[1]), p[2] - c[2]) > 0.14
            }
            if distinct {
                palette.append(c)
                if palette.count == 5 { break }
            }
        }

        func percentile(_ p: Double) -> Double {
            let target = Int(Double(n) * p)
            var acc = 0
            for (v, c) in hist.enumerated() { acc += c; if acc > target { return Double(v) / 255 } }
            return 1
        }
        let high = hist[250...].reduce(0, +), low = hist[...4].reduce(0, +)
        let dn = Double(n)
        return Stats(mean: sl / dn / 255, p01: percentile(0.01), p50: percentile(0.5), p99: percentile(0.99),
                     clipHigh: Double(high) / dn, clipLow: Double(low) / dn,
                     rgb: [sr / dn / 255, sg / dn / 255, sb / dn / 255], saturation: ssat / dn,
                     dominantColors: palette, chromaticAberration: ca)
    }

    static func measure(_ image: CGImage, into a: inout SceneAnalysis) {
        guard let s = stats(of: image) else { return }
        a.meanLuma = s.mean; a.p01 = s.p01; a.p99 = s.p99
        a.clipHigh = s.clipHigh; a.clipLow = s.clipLow
        a.meanRGB = s.rgb; a.meanSaturation = s.saturation
        a.dominantColors = s.dominantColors
        a.chromaticAberration = s.chromaticAberration
    }

    // MARK: - Vision

    static func runVision(_ image: CGImage, into a: inout SceneAnalysis) {
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        let classify = VNClassifyImageRequest()
        let faces = VNDetectFaceCaptureQualityRequest()
        let horizon = VNDetectHorizonRequest()
        let saliency = VNGenerateAttentionBasedSaliencyImageRequest()
        let feature = VNGenerateImageFeaturePrintRequest()
        let aesthetics = VNCalculateImageAestheticsScoresRequest()
        try? handler.perform([classify, faces, horizon, saliency, feature, aesthetics])

        if let results = classify.results {
            a.labels = results.filter { $0.confidence > 0.15 }
                .sorted { $0.confidence > $1.confidence }
                .prefix(12)
                .map { .init(name: $0.identifier.replacingOccurrences(of: "_", with: " "), confidence: Double($0.confidence)) }
        }
        if let fs = faces.results, !fs.isEmpty {
            a.faceCount = fs.count
            a.faceQuality = fs.compactMap { $0.faceCaptureQuality.map(Double.init) }.max()
            if let biggest = fs.max(by: { $0.boundingBox.width * $0.boundingBox.height < $1.boundingBox.width * $1.boundingBox.height }) {
                let b = biggest.boundingBox
                a.faceArea = Double(b.width * b.height)
                a.faceBox = CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height)
            }
        }
        if let h = horizon.results?.first {
            // Vision's angle is the horizon's tilt; rotating by −angle levels it.
            a.horizonAngle = -Double(h.angle) * 180 / .pi
        }
        if let s = saliency.results?.first, let objs = s.salientObjects, !objs.isEmpty {
            let box = objs.max { $0.boundingBox.width * $0.boundingBox.height < $1.boundingBox.width * $1.boundingBox.height }!.boundingBox
            a.subject = CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
        }
        if let fp = feature.results?.first {
            a.featurePrint = try? NSKeyedArchiver.archivedData(withRootObject: fp, requiringSecureCoding: true)
        }
        if let s = aesthetics.results?.first {
            a.aesthetics = Double(s.overallScore)
            a.isUtility = s.isUtility
        }
    }

    // MARK: - Category

    /// Very common labels that say little about the kind of photo; they count far less.
    static let genericLabels: Set<String> = [
        "outdoor", "sky", "blue sky", "cloudy", "land", "grass", "clothing", "jacket", "structure",
        "plant", "branch", "material", "textile", "teen", "footwear", "shoes", "sneaker", "headgear", "hat", "beanie",
        "conveyance", "portal", "window", "art", "decoration", "liquid", "water", "machine", "wood processed", "furniture",
        "table", "jeans", "frame", "sign", "light", "recreation", "road",
    ]

    static let keywords: [(SceneCategory, [String])] = [
        (.sports, ["sport", "soccer", "football", "basketball", "tennis", "stadium", "athlet", "rugby", "baseball",
                   "hockey", "racing", "cycling", "skateboard", "volleyball", "golf", "marathon", "running", "gymnastics",
                   "martial", "boxing", "ski", "surfing", "ballgames"]),
        (.people, ["wedding", "ceremony", "celebration", "party", "concert", "crowd", "child", "baby", "group",
                   "audience", "people", "adult", "person"]),
        (.food, ["food", "meal", "dish", "dessert", "cake", "pizza", "salad", "bread", "drink", "coffee", "fruit",
                 "vegetable", "baked", "sushi", "breakfast"]),
        (.sunset, ["sunset", "sunrise", "dusk", "twilight", "sundown"]),
        (.night, ["night", "fireworks", "illumination", "neon", "night sky", "star"]),
        (.wildlife, ["animal", "bird", "mammal", "wildlife", "dog", "cat", "horse", "insect", "reptile", "fish"]),
        (.macro, ["flower", "plant", "blossom", "leaf", "petal", "macro", "mushroom"]),
        (.architecture, ["building", "architecture", "cityscape", "skyscraper", "bridge", "tower", "church",
                         "cathedral", "monument", "structure", "street", "city", "facade", "interior room"]),
        (.landscape, ["landscape", "mountain", "sky", "beach", "sea", "ocean", "lake", "forest", "field", "waterfall",
                      "desert", "valley", "hill", "shore", "river", "snow", "cloud", "nature", "grass", "outdoor"]),
        (.indoor, ["indoor", "interior", "room", "restaurant", "office", "stage", "kitchen"]),
    ]

    static func categorize(_ a: SceneAnalysis) -> SceneCategory {
        // Portrait: a clearly visible face is the strongest signal.
        if a.faceArea > 0.025 && a.faceCount <= 3 { return .portrait }
        var scores: [SceneCategory: Double] = [:]
        for label in a.labels {
            let name = label.name.lowercased()
            let weight = genericLabels.contains(name) ? 0.25 : 1.0
            for (cat, words) in keywords where words.contains(where: { name.contains($0) }) {
                // People labels come in pairs (people + adult), so they count a bit less each.
                scores[cat, default: 0] += label.confidence * weight * (cat == .people ? 0.7 : 1)
                break
            }
        }
        // Sport is decisive even when the field/crowd produce many other labels.
        if scores[.sports, default: 0] >= 0.5 { return .sports }
        var best = scores.max { $0.value < $1.value }?.key ?? .general
        if scores[best, default: 0] < 0.2 { best = .general }
        // Dark, low-light frames are "night" unless something more specific matched strongly.
        if let ev = a.lightEV, ev < 6, a.meanLuma < 0.3, best == .general || best == .landscape || best == .architecture {
            best = .night
        }
        if best == .landscape, let h = a.hour, (h < 8 || h >= 18), a.meanRGB[0] - a.meanRGB[2] > 0.08 { best = .sunset }
        if best == .general, a.faceCount > 0 { best = .people }
        return best
    }
}
