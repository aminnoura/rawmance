import Foundation
import CoreGraphics
import CoreImage
import Vision

/// One face that matters in the picture (not a tiny face in the background), as measured on-device.
/// Raw measurements are stored; what counts as "eyes closed" etc. is decided in `issues`, so the
/// thresholds can be tuned without re-analysing photos.
public struct FaceInfo: Codable, Sendable, Hashable {
    /// Normalised box, top-left origin.
    public var box: CGRect
    /// Apple's face capture quality, 0…1.
    public var captureQuality: Double?
    /// Eye openness per eye (height ÷ width of the eye outline), nil when it can't be measured.
    public var leftEyeOpenness: Double?
    public var rightEyeOpenness: Double?
    /// Core Image's blink detector.
    public var leftEyeClosed: Bool?
    public var rightEyeClosed: Bool?
    /// Core Image's smile detector, and how far the mouth corners rise (+) relative to the mouth width.
    public var smileDetected: Bool?
    public var mouthCurve: Double?
    /// Inner-lip opening ÷ mouth width (talking, shouting, laughing).
    public var mouthOpen: Double?
    /// Head pose in degrees.
    public var yaw: Double?
    public var pitch: Double?
    public var roll: Double?
    /// Sideways gaze: pupils' offset from the eye centres, as a fraction of the eye width.
    public var gazeOffset: Double?
    /// Sharpness inside the face box (same scale as `SceneAnalysis.sharpness`).
    public var sharpness: Double?
    /// The face runs off the edge of the frame.
    public var cutOff = false
    /// Brightness of the eye areas ÷ brightness of the face: low = sunglasses (eyes can't be judged).
    public var eyeDarkness: Double?

    public init(box: CGRect) { self.box = box }

    public var area: Double { Double(box.width * box.height) }

    // MARK: Judgements

    public enum Issue: String, Codable, Sendable, CaseIterable {
        case eyesClosed, eyesHalfClosed, lookingAway, lookingDown, midSpeech, blurred, cutOff, poorCapture
        public var title: String {
            switch self {
            case .eyesClosed: "eyes closed"
            case .eyesHalfClosed: "eyes half closed"
            case .lookingAway: "looking away"
            case .lookingDown: "looking down"
            case .midSpeech: "caught mid-word"
            case .blurred: "face blurred"
            case .cutOff: "face cut off"
            case .poorCapture: "unflattering capture"
            }
        }
        /// How much this hurts a photo of this face (0…1).
        var severity: Double {
            switch self {
            case .eyesClosed: 0.85
            case .blurred: 0.7
            case .eyesHalfClosed: 0.3
            case .midSpeech: 0.35
            case .cutOff: 0.35
            case .lookingDown: 0.3
            case .poorCapture: 0.3
            case .lookingAway: 0.25
            }
        }
    }

    /// Thresholds, tuned on real wedding, party and event photos (Sony ARW previews).
    public enum Tuning {
        /// Eye height ÷ width: open eyes measure 0.15–0.45; a blink, or eyes cast down, below 0.075.
        public static let closedOpenness = 0.075
        /// With Core Image's blink detector agreeing, up to this counts as closed.
        public static let blinkOpenness = 0.14
        public static let halfOpenness = 0.10
        /// Inner-lip opening ÷ mouth width: talking without smiling.
        public static let mouthOpenTalking = 0.22
        /// A laugh (smile with the mouth open) narrows the eyes; they are not "closed".
        public static let laughMouthOpen = 0.15
        public static let awayYaw = 50.0
        public static let facingYaw = 22.0
        public static let awayGaze = 0.15
        public static let downPitch = 25.0
        /// Eye areas darker than this share of the face = sunglasses.
        public static let sunglasses = 0.3
    }

    /// Eyes hidden by sunglasses or a strong side view can't be judged.
    public var eyesJudgeable: Bool {
        if let d = eyeDarkness, d < Tuning.sunglasses { return false }
        if let yaw, abs(yaw) > 50 { return false }
        return eyesOpenness != nil
    }

    /// Average openness of both eyes (the near eye only in a 3/4 view).
    public var eyesOpenness: Double? {
        let v = [leftEyeOpenness, rightEyeOpenness].compactMap { $0 }
        guard !v.isEmpty else { return nil }
        if let yaw, abs(yaw) > 30 { return v.max() }
        return v.reduce(0, +) / Double(v.count)
    }

    public var isSmiling: Bool {
        if let s = smileDetected { return s }
        return (mouthCurve ?? 0) > 0.08
    }

    /// Smiling with the mouth open: eyes narrow naturally.
    public var isLaughing: Bool { isSmiling && (mouthOpen ?? 0) > Tuning.laughMouthOpen }

    public var eyesClosed: Bool {
        guard eyesJudgeable, let o = eyesOpenness else { return false }
        if o < Tuning.closedOpenness { return true }
        let blink = leftEyeClosed == true && rightEyeClosed == true
        let lowest = [leftEyeOpenness, rightEyeOpenness].compactMap { $0 }.min() ?? o
        return blink && !isLaughing && lowest < Tuning.blinkOpenness
    }

    /// `othersFacingCamera`: someone else in the photo looks at the camera (so looking away stands out).
    public func issues(blurThreshold: Double, othersFacingCamera: Bool = false) -> [Issue] {
        var out: [Issue] = []
        let frontal = abs(yaw ?? 0) < 40
        if eyesClosed { out.append(.eyesClosed) }
        else if eyesJudgeable, let o = eyesOpenness, o < Tuning.halfOpenness, !isSmiling { out.append(.eyesHalfClosed) }
        if othersFacingCamera {
            if let yaw, abs(yaw) > Tuning.awayYaw { out.append(.lookingAway) }
            else if let g = gazeOffset, abs(g) > Tuning.awayGaze, frontal { out.append(.lookingAway) }
        }
        if let pitch, pitch > Tuning.downPitch, !eyesClosed, (eyesOpenness ?? 0) < 0.16 { out.append(.lookingDown) }
        if frontal, smileDetected != true, let m = mouthOpen, m > Tuning.mouthOpenTalking { out.append(.midSpeech) }
        if let s = sharpness, s < blurThreshold * 0.4 { out.append(.blurred) }
        if cutOff { out.append(.cutOff) }
        if let q = captureQuality, q < 0.2, out.isEmpty { out.append(.poorCapture) }
        return out
    }

    /// Faces roughly facing the camera.
    public var facesCamera: Bool { abs(yaw ?? 0) < Tuning.facingYaw }

    /// 0…1: how good this face looks in the photo.
    public func quality(blurThreshold: Double, othersFacingCamera: Bool = false) -> Double {
        var q = 0.55 + 0.45 * min(max(captureQuality ?? 0.5, 0), 1)
        for i in issues(blurThreshold: blurThreshold, othersFacingCamera: othersFacingCamera) { q *= 1 - i.severity }
        if isSmiling { q = min(1, q + 0.1) }
        return q
    }
}

/// The people in a photo: every face that matters, and people seen from behind.
public struct PeopleAnalysis: Codable, Sendable, Hashable {
    /// Significant faces, largest first.
    public var faces: [FaceInfo] = []
    /// People detected (body), including those whose face isn't visible.
    public var personCount = 0
    /// People facing away from the camera (a body without a visible face).
    public var turnedAway = 0

    public init() {}

    /// Compact summary for lists and filters.
    public struct Summary: Sendable, Hashable {
        public var faces = 0
        public var eyesClosed = 0
        public var smiling = 0
        public var notReady = 0
        public var issues: [String] = []
    }

    /// Issues of face `k`, judged in the context of the others in the photo.
    public func issues(of k: Int, blurThreshold: Double) -> [FaceInfo.Issue] {
        faces[k].issues(blurThreshold: blurThreshold, othersFacingCamera: othersFacingCamera(k))
    }

    public func quality(of k: Int, blurThreshold: Double) -> Double {
        faces[k].quality(blurThreshold: blurThreshold, othersFacingCamera: othersFacingCamera(k))
    }

    /// Someone other than face `k` looks at the camera.
    func othersFacingCamera(_ k: Int) -> Bool {
        faces.indices.contains { $0 != k && faces[$0].facesCamera }
    }

    public func summary(blurThreshold: Double) -> Summary {
        var s = Summary()
        s.faces = faces.count
        var titles: [String] = []
        for (k, f) in faces.enumerated() {
            let iss = issues(of: k, blurThreshold: blurThreshold)
            if iss.contains(.eyesClosed) { s.eyesClosed += 1 }
            if f.isSmiling { s.smiling += 1 }
            if !iss.isEmpty { s.notReady += 1 }
            for i in iss where !titles.contains(i.title) { titles.append(i.title) }
        }
        s.issues = titles
        return s
    }
}

public enum PeopleAnalyzer {
    /// Bump when the measurements change: cached analyses then get their people part redone.
    public static let version = 1

    /// Faces smaller than this (fraction of the frame), or than this share of the largest face,
    /// are background faces and don't count.
    static let minFaceArea = 0.0018
    static let minShareOfLargest = 0.18
    static let maxFaces = 12

    /// Analyses the people in the photo at `url`. `image` = the analysis image if already loaded.
    public static func analyze(url: URL, image: CGImage? = nil) -> PeopleAnalysis? {
        guard let small = image ?? ImageLoader.thumbnail(url: url, maxPixel: 1024) else { return nil }
        // The embedded preview (usually 1600 px or more) holds enough detail for eyes and mouths.
        let detail = ImageLoader.thumbnail(url: url, maxPixel: 2400)
        return analyze(image: small, detail: detail)
    }

    private static let ciContext = CIContext(options: [.cacheIntermediates: false, .name: "Rawmance.people"])

    /// Analyses the people in a photo. `image` is the analysis image (for sharpness, on the same scale
    /// as the rest of the analysis); `detail` a larger version of the same photo for the face details
    /// (eyes and mouths of small faces need the pixels).
    public static func analyze(image: CGImage, detail: CGImage?) -> PeopleAnalysis {
        var result = PeopleAnalysis()
        let big = detail ?? image
        let handler = VNImageRequestHandler(cgImage: big, options: [:])
        let rects = VNDetectFaceRectanglesRequest()
        rects.revision = VNDetectFaceRectanglesRequestRevision3
        let humans = VNDetectHumanRectanglesRequest()
        humans.upperBodyOnly = false
        try? handler.perform([rects, humans])

        let all = (rects.results ?? []).sorted { $0.boundingBox.width * $0.boundingBox.height > $1.boundingBox.width * $1.boundingBox.height }
        let largest = all.first.map { Double($0.boundingBox.width * $0.boundingBox.height) } ?? 0
        let significant = Array(all.filter {
            let a = Double($0.boundingBox.width * $0.boundingBox.height)
            return a >= minFaceArea && a >= largest * minShareOfLargest
        }.prefix(maxFaces))

        if !significant.isEmpty {
            let landmarks = VNDetectFaceLandmarksRequest()
            landmarks.inputFaceObservations = significant
            let quality = VNDetectFaceCaptureQualityRequest()
            quality.inputFaceObservations = significant
            try? handler.perform([landmarks, quality])
            let marks = landmarks.results ?? []
            let qualities = quality.results ?? []
            let blinks = coreImageFaces(big)
            let size = CGSize(width: big.width, height: big.height)

            for obs in significant {
                let b = obs.boundingBox
                var f = FaceInfo(box: CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height))
                f.cutOff = b.minX < 0.003 || b.maxX > 0.997 || b.minY < 0.003 || b.maxY > 0.997
                f.yaw = obs.yaw.map { $0.doubleValue * 180 / .pi }
                f.roll = obs.roll.map { $0.doubleValue * 180 / .pi }
                f.pitch = obs.pitch.map { $0.doubleValue * 180 / .pi }
                f.captureQuality = qualities.first { overlap($0.boundingBox, b) > 0.5 }?.faceCaptureQuality.map(Double.init)
                if let lm = marks.first(where: { overlap($0.boundingBox, b) > 0.5 })?.landmarks {
                    measure(lm, imageSize: size, into: &f)
                    f.eyeDarkness = eyeDarkness(lm, face: b, image: big)
                }
                // Core Image's blink/smile detector, matched by position (its boxes are bottom-left origin, pixels).
                if let ci = blinks.max(by: { overlap(normalised($0.bounds, size), b) < overlap(normalised($1.bounds, size), b) }),
                   overlap(normalised(ci.bounds, size), b) > 0.35 {
                    f.smileDetected = ci.hasSmile
                    // Core Image's left/right are the person's; Vision's are the viewer's: closed only counts per face.
                    f.leftEyeClosed = ci.leftEyeClosed
                    f.rightEyeClosed = ci.rightEyeClosed
                }
                f.sharpness = BlurDetector.sharpness(of: image, in: f.box)
                result.faces.append(f)
            }
        }

        // People: bodies big enough to matter; those without a face in them face away.
        let bodies = (humans.results ?? []).filter { $0.boundingBox.height > 0.18 && $0.confidence > 0.5 }
        result.personCount = max(bodies.count, result.faces.count)
        result.turnedAway = bodies.filter { body in
            !all.contains { body.boundingBox.insetBy(dx: -0.02, dy: -0.02).contains(CGPoint(x: $0.boundingBox.midX, y: $0.boundingBox.midY)) }
        }.count
        return result
    }

    // MARK: Measurements

    static func measure(_ lm: VNFaceLandmarks2D, imageSize: CGSize, into f: inout FaceInfo) {
        func pts(_ r: VNFaceLandmarkRegion2D?) -> [CGPoint]? {
            guard let r, r.pointCount >= 3 else { return nil }
            return r.pointsInImage(imageSize: imageSize)
        }
        let left = pts(lm.leftEye), right = pts(lm.rightEye)
        f.leftEyeOpenness = left.flatMap(openness)
        f.rightEyeOpenness = right.flatMap(openness)

        // Gaze: pupils relative to the eye centres (average of both eyes).
        var offsets: [Double] = []
        func pupil(_ r: VNFaceLandmarkRegion2D?) -> CGPoint? {
            guard let r, r.pointCount >= 1 else { return nil }
            return r.pointsInImage(imageSize: imageSize).first
        }
        for (eye, p) in [(left, pupil(lm.leftPupil)), (right, pupil(lm.rightPupil))] {
            guard let eye, let p else { continue }
            let xs = eye.map(\.x)
            let w = (xs.max() ?? 0) - (xs.min() ?? 0)
            guard w > 2 else { continue }
            offsets.append(Double((p.x - ((xs.max() ?? 0) + (xs.min() ?? 0)) / 2) / w))
        }
        if !offsets.isEmpty { f.gazeOffset = offsets.reduce(0, +) / Double(offsets.count) }

        if let outer = pts(lm.outerLips) {
            // Corners = leftmost / rightmost points; centre line = average height of the lip outline.
            guard let l = outer.min(by: { $0.x < $1.x }), let r = outer.max(by: { $0.x < $1.x }) else { return }
            let width = Double(hypot(r.x - l.x, r.y - l.y))
            guard width > 3 else { return }
            // Rotate into the mouth's own frame so head roll doesn't count as a smile.
            let angle = atan2(Double(r.y - l.y), Double(r.x - l.x))
            func local(_ p: CGPoint) -> Double {
                let dx = Double(p.x - l.x), dy = Double(p.y - l.y)
                return -dx * sin(angle) + dy * cos(angle) // height above the corner line (y up)
            }
            let heights = outer.map(local)
            let mid = heights.reduce(0, +) / Double(heights.count)
            // Corners above the lip centre = upturned mouth. (Image coordinates are y-up here.)
            f.mouthCurve = -mid / width
            if let inner = pts(lm.innerLips) {
                f.mouthOpen = Double(area(inner)) / (width * width) * 4
            }
        }
    }

    /// Mean brightness of both eye areas ÷ mean brightness of the face (sunglasses ≈ 0.2, eyes ≈ 0.7–1).
    static func eyeDarkness(_ lm: VNFaceLandmarks2D, face: CGRect, image: CGImage) -> Double? {
        let W = CGFloat(image.width), H = CGFloat(image.height)
        // Face box in pixels, top-left origin.
        let fr = CGRect(x: face.minX * W, y: (1 - face.maxY) * H, width: face.width * W, height: face.height * H).integral
            .intersection(CGRect(x: 0, y: 0, width: W, height: H))
        guard fr.width >= 16, fr.height >= 16, let crop = image.cropping(to: fr) else { return nil }
        let n = 48
        guard let px = MaskMaker.pixels(crop, n, n) else { return nil }
        func luma(_ x: Int, _ y: Int) -> Double {
            let i = (y * n + x) * 4
            return 0.2126 * Double(px[i]) + 0.7152 * Double(px[i + 1]) + 0.0722 * Double(px[i + 2])
        }
        var faceSum = 0.0
        for y in 0..<n { for x in 0..<n { faceSum += luma(x, y) } }
        let faceMean = faceSum / Double(n * n)
        guard faceMean > 8 else { return nil }
        var eyeSum = 0.0, eyeCount = 0.0
        for region in [lm.leftEye, lm.rightEye] {
            guard let r = region, r.pointCount >= 3 else { continue }
            // Normalised points are relative to the face box, bottom-left origin; rows here run top-down.
            let pts = r.normalizedPoints
            let xs = pts.map(\.x), ys = pts.map(\.y)
            guard let x0 = xs.min(), let x1 = xs.max(), let y0 = ys.min(), let y1 = ys.max() else { continue }
            let cx = (x0 + x1) / 2, cy = (y0 + y1) / 2, hw = max((x1 - x0) / 2, 0.06), hh = max((y1 - y0) / 2, 0.05)
            let rx0 = Int(((cx - hw) * CGFloat(n)).rounded()), rx1 = Int(((cx + hw) * CGFloat(n)).rounded())
            let ry0 = Int(((1 - (cy + hh * 1.6)) * CGFloat(n)).rounded()), ry1 = Int(((1 - (cy - hh * 1.6)) * CGFloat(n)).rounded())
            for y in max(0, ry0)..<min(n, max(ry1, ry0 + 1)) {
                for x in max(0, rx0)..<min(n, max(rx1, rx0 + 1)) { eyeSum += luma(x, y); eyeCount += 1 }
            }
        }
        guard eyeCount > 4 else { return nil }
        return eyeSum / eyeCount / faceMean
    }

    /// Eye height ÷ width from its outline (area-based, so it's robust to point placement).
    static func openness(_ p: [CGPoint]) -> Double? {
        let xs = p.map(\.x), ys = p.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(), maxX - minX > 3 else { return nil }
        let w = Double(hypot(maxX - minX, (ys[xs.firstIndex(of: maxX)!] - ys[xs.firstIndex(of: minX)!])))
        // An ellipse of width w and height h has area π/4·w·h.
        return Double(area(p)) / (Double.pi / 4 * w * w)
    }

    static func area(_ p: [CGPoint]) -> CGFloat {
        var s: CGFloat = 0
        for i in 0..<p.count {
            let a = p[i], b = p[(i + 1) % p.count]
            s += a.x * b.y - b.x * a.y
        }
        return abs(s) / 2
    }

    static func coreImageFaces(_ image: CGImage) -> [CIFaceFeature] {
        let detector = CIDetector(ofType: CIDetectorTypeFace, context: ciContext,
                                  options: [CIDetectorAccuracy: CIDetectorAccuracyHigh, CIDetectorMinFeatureSize: 0.02])
        let feats = detector?.features(in: CIImage(cgImage: image),
                                       options: [CIDetectorSmile: true, CIDetectorEyeBlink: true]) ?? []
        return feats.compactMap { $0 as? CIFaceFeature }
    }

    static func normalised(_ r: CGRect, _ size: CGSize) -> CGRect {
        CGRect(x: r.minX / size.width, y: r.minY / size.height, width: r.width / size.width, height: r.height / size.height)
    }

    /// Intersection over the smaller box.
    static func overlap(_ a: CGRect, _ b: CGRect) -> Double {
        let i = a.intersection(b)
        guard !i.isNull, i.width > 0, i.height > 0 else { return 0 }
        return Double(i.width * i.height) / Double(max(min(a.width * a.height, b.width * b.height), 1e-9))
    }
}
