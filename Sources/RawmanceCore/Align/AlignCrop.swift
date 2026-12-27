import Foundation
import CoreGraphics

/// Shape of the aligned slides.
public enum AlignAspect: String, Codable, Sendable, CaseIterable, Identifiable {
    case wide16x9, classic4x3, photo3x2, square, portrait4x5, story9x16, original
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .wide16x9: "16:9"
        case .classic4x3: "4:3"
        case .photo3x2: "3:2"
        case .square: "1:1"
        case .portrait4x5: "4:5"
        case .story9x16: "9:16"
        case .original: "As shot"
        }
    }
    /// Width / height. `original` uses `photoAspect` (the reference photo's).
    public func ratio(photoAspect: Double) -> Double {
        switch self {
        case .wide16x9: 16.0 / 9
        case .classic4x3: 4.0 / 3
        case .photo3x2: 3.0 / 2
        case .square: 1
        case .portrait4x5: 4.0 / 5
        case .story9x16: 9.0 / 16
        case .original: photoAspect > 0 ? photoAspect : 3.0 / 2
        }
    }
}

/// How big the crop is.
public enum AlignSizeMode: Codable, Sendable, Hashable {
    /// Share (0…1) of the largest crop of the chosen shape that fits in the photo: 1 = as big as possible.
    case frameFraction(Double)
    /// The crop's width is this many times the object's size, so the object looks the same size in
    /// every slide even when the zoom changes between shots.
    case objectMultiple(Double)

    public var isObjectMultiple: Bool { if case .objectMultiple = self { return true } else { return false } }
}

/// Everything that decides how a photo is cropped around the object.
public struct AlignSettings: Codable, Sendable, Hashable {
    public var aspect: AlignAspect = .wide16x9
    /// Where the object's centre goes, as a point inside the crop (0…1, top-left origin).
    public var anchor: CGPoint = CGPoint(x: 0.5, y: 0.5)
    /// Default: the object keeps the same size in every slide (`objectMultiple`).
    public var sizeMode: AlignSizeMode = .objectMultiple(8)
    /// Long edge of the exported slides in pixels.
    public var outputLongEdge: Int = 1920
    /// Photos whose crop would have to be enlarged more than this to fill a slide are skipped
    /// (they'd look soft): the object was too far away. 0 = no limit.
    public var maxUpscale: Double = 2
    public init() {}

    enum CodingKeys: String, CodingKey { case aspect, anchor, sizeMode, outputLongEdge, maxUpscale }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        aspect = try c.decodeIfPresent(AlignAspect.self, forKey: .aspect) ?? .wide16x9
        anchor = try c.decodeIfPresent(CGPoint.self, forKey: .anchor) ?? CGPoint(x: 0.5, y: 0.5)
        sizeMode = try c.decodeIfPresent(AlignSizeMode.self, forKey: .sizeMode) ?? .objectMultiple(8)
        outputLongEdge = try c.decodeIfPresent(Int.self, forKey: .outputLongEdge) ?? 1920
        maxUpscale = try c.decodeIfPresent(Double.self, forKey: .maxUpscale) ?? 2
    }

    /// Pixel size of the exported slides (even numbers, for video).
    public func outputSize(photoAspect: Double) -> (width: Int, height: Int) {
        let r = aspect.ratio(photoAspect: photoAspect)
        let long = Double(max(64, outputLongEdge))
        let w = r >= 1 ? long : long * r, h = r >= 1 ? long / r : long
        func even(_ v: Double) -> Int { max(2, Int((v / 2).rounded()) * 2) }
        return (even(w), even(h))
    }
}

public enum AlignCrop {
    /// How much a crop of `crop` (normalised) has to be enlarged to fill a slide of `settings`,
    /// for a photo `nativeLong` pixels on its long side with shape `photoAspect`.
    public static func upscale(crop: CGRect, photoAspect A: Double, nativeLong: Int, settings: AlignSettings,
                               referenceAspect: Double) -> Double {
        guard nativeLong > 0, A > 0 else { return 1 }
        let W = A >= 1 ? Double(nativeLong) : Double(nativeLong) * A
        let out = settings.outputSize(photoAspect: referenceAspect)
        return Double(out.width) / max(1, Double(crop.width) * W)
    }

    /// The slide-shape `.objectMultiple` factor that frames the reference photo exactly like
    /// `.frameFraction(f)` does: switching modes keeps the object's own slide as it is.
    public static func objectMultiple(matching f: Double, objectBox: CGRect, photoAspect A: Double, aspectRatio R: Double) -> Double {
        let s = size(objectBox: objectBox, photoAspect: A, aspectRatio: R, mode: .frameFraction(f))
        let obj = (Double(objectBox.width) * A * Double(objectBox.height)).squareRoot()
        return obj > 0 ? Double(s.width) * A / obj : 8
    }

    public enum SkipReason: String, Codable, Sendable {
        /// The object is so close to the photo's border that no crop can put it on the spot.
        case tooCloseToEdge
        /// The crop would be bigger than the photo (object-size mode with a large object).
        case cropLargerThanPhoto
    }

    public enum Result: Sendable, Hashable {
        case crop(CGRect)
        case skip(SkipReason)
        public var rect: CGRect? { if case .crop(let r) = self { return r } else { return nil } }
    }

    /// Normalised crop size (width, height as shares of the photo) before it is placed.
    /// `objectBox` is normalised (top-left origin); `photoAspect` is the photo's width / height;
    /// `aspectRatio` the crop's width / height.
    public static func size(objectBox: CGRect, photoAspect A: Double, aspectRatio R: Double,
                            mode: AlignSizeMode) -> CGSize {
        switch mode {
        case .frameFraction(let f):
            // Largest crop of shape R that fits, scaled by f.
            let f = min(max(f, 0.02), 1)
            let full: (Double, Double) = R >= A ? (1, A / R) : (R / A, 1)
            return CGSize(width: full.0 * f, height: full.1 * f)
        case .objectMultiple(let k):
            // Object size in "photo-height units": geometric mean of its sides, which is stable for a
            // ball however loosely it was boxed.
            let objW = Double(objectBox.width) * A, objH = Double(objectBox.height)
            let s = (objW * objH).squareRoot()
            let cwH = max(k, 1) * s        // crop width, in photo-height units
            return CGSize(width: cwH / A, height: cwH / R)
        }
    }

    /// The crop that puts the object's centre exactly on `settings.anchor`, or why there is none.
    /// `allowShift` instead moves the crop inside the photo (the object then sits off the spot):
    /// used only for photos the user chose to include anyway.
    public static func rect(objectBox: CGRect, photoAspect: Double, referenceAspect: Double,
                            settings: AlignSettings, allowShift: Bool = false) -> Result {
        let R = settings.aspect.ratio(photoAspect: referenceAspect)
        let s = size(objectBox: objectBox, photoAspect: photoAspect, aspectRatio: R, mode: settings.sizeMode)
        let eps = 1e-6
        guard s.width <= 1 + eps, s.height <= 1 + eps else { return .skip(.cropLargerThanPhoto) }
        let w = min(s.width, 1), h = min(s.height, 1)
        let ax = min(max(settings.anchor.x, 0), 1), ay = min(max(settings.anchor.y, 0), 1)
        var x = objectBox.midX - ax * w, y = objectBox.midY - ay * h
        let fits = x >= -eps && y >= -eps && x + w <= 1 + eps && y + h <= 1 + eps
        if !fits && !allowShift { return .skip(.tooCloseToEdge) }
        x = min(max(x, 0), 1 - w); y = min(max(y, 0), 1 - h)
        return .crop(CGRect(x: x, y: y, width: w, height: h))
    }
}
