import Foundation
import CoreGraphics
import Accelerate
import Vision

/// Upright image as float planes (0…1), row-major, top row first.
struct Planes {
    let width: Int, height: Int
    var r: [Float], g: [Float], b: [Float]
    var luma: [Float]

    init?(_ image: CGImage, width: Int, height: Int) {
        guard width > 0, height > 0 else { return nil }
        self.width = width; self.height = height
        var px = [UInt8](repeating: 0, count: width * height * 4)
        let ok = px.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard ok else { return nil }
        let n = width * height
        r = [Float](repeating: 0, count: n); g = r; b = r; luma = r
        for i in 0..<n {
            let rr = Float(px[i * 4]) / 255, gg = Float(px[i * 4 + 1]) / 255, bb = Float(px[i * 4 + 2]) / 255
            r[i] = rr; g[i] = gg; b[i] = bb
            luma[i] = 0.299 * rr + 0.587 * gg + 0.114 * bb
        }
    }
}

/// Summed-area table (doubles, so big sums stay exact enough) with one row/column of zero padding.
struct Integral {
    let w: Int, h: Int
    private var s: [Double]
    init(_ v: [Float], width: Int, height: Int, squared: Bool = false) {
        w = width; h = height
        s = [Double](repeating: 0, count: (width + 1) * (height + 1))
        for y in 0..<height {
            var row = 0.0
            for x in 0..<width {
                let a = Double(v[y * width + x])
                row += squared ? a * a : a
                s[(y + 1) * (width + 1) + x + 1] = s[y * (width + 1) + x + 1] + row
            }
        }
    }
    /// Sum over x0..<x1, y0..<y1 (clamped).
    func sum(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) -> Double {
        let a = max(0, min(x0, w)), b = max(0, min(y0, h)), c = max(0, min(x1, w)), d = max(0, min(y1, h))
        let W = w + 1
        return s[d * W + c] - s[b * W + c] - s[d * W + a] + s[b * W + a]
    }
}

/// What to look for: the object the user boxed in one photo (or a later fix).
public final class ObjectReference: @unchecked Sendable {
    public let url: URL
    /// Normalised box (0…1, top-left origin) in the upright photo.
    public let box: CGRect
    /// Width / height of the upright photo.
    public let aspect: Double
    /// Object size as a share of the photo's long edge (geometric mean of its sides).
    let relSize: Double
    /// Box width / height in pixels.
    let boxAspect: Double
    /// Mean chromaticity (r, g, b sum to 1) and luma of the object's middle.
    let chroma: (Float, Float, Float)
    let lumaMean: Float
    /// Luma template, `templateLong` px on its long side, at full detail (resized per search scale).
    let patch: CGImage
    let feature: VNFeaturePrintObservation
    /// Feature-print distances: typical for the object seen again (`pos`) and for background (`neg`).
    let distPos: Float, distNeg: Float
    /// How clearly the object has a round outline (`RoundFit` score of its box): found boxes of a
    /// round object are measured by fitting a circle, so sizes are exact.
    public let roundness: Double

    /// Builds a reference from `url` and a normalised `box`. nil if the photo can't be read.
    public convenience init?(url: URL, box: CGRect) {
        guard let image = ImageLoader.thumbnail(url: url, maxPixel: ObjectFinder.workPixel) else { return nil }
        self.init(url: url, box: box, image: image)
    }

    init?(url: URL, box: CGRect, image: CGImage) {
        let W = Double(image.width), H = Double(image.height)
        let b = box.standardized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !b.isNull, b.width * W >= 3, b.height * H >= 3 else { return nil }
        self.url = url; self.box = b; aspect = W / max(H, 1)
        relSize = (Double(b.width) * W * Double(b.height) * H).squareRoot() / max(W, H)
        boxAspect = (Double(b.width) * W) / (Double(b.height) * H)
        let px = CGRect(x: b.minX * W, y: b.minY * H, width: b.width * W, height: b.height * H)
        guard let patch = image.cropping(to: px.integral) else { return nil }
        self.patch = patch
        // Colour of the middle of the box (the corners are mostly background for a round object).
        guard let p = Planes(patch, width: 16, height: 16) else { return nil }
        var sr: Float = 0, sg: Float = 0, sb: Float = 0, sl: Float = 0, n: Float = 0
        for y in 4..<12 { for x in 4..<12 { let i = y * 16 + x; sr += p.r[i]; sg += p.g[i]; sb += p.b[i]; sl += p.luma[i]; n += 1 } }
        let tot = max(sr + sg + sb, 1e-4)
        chroma = (sr / tot, sg / tot, sb / tot); lumaMean = sl / n

        // Feature prints of the object, of slightly shifted / resized copies (what a match looks
        // like) and of random background patches (what a non-match looks like), to calibrate.
        let shifted: [CGRect] = [(0.12, 0, 1.0), (-0.12, 0.08, 1.0), (0, -0.1, 0.85), (0.05, 0.05, 1.18)].map { dx, dy, s in
            let w = b.width * s, h = b.height * s
            return CGRect(x: b.midX + dx * b.width - w / 2, y: b.midY + dy * b.height - h / 2, width: w, height: h)
        }
        var negatives: [CGRect] = []
        var rng = SplitMix(seed: 7)
        var tries = 0
        while negatives.count < 10 && tries < 200 {
            tries += 1
            let s = 0.7 + rng.next() * 0.8
            let w = b.width * s, h = b.height * s
            guard w < 1, h < 1 else { break }
            let r = CGRect(x: rng.next() * (1 - w), y: rng.next() * (1 - h), width: w, height: h)
            if !r.intersects(b.insetBy(dx: -b.width * 0.5, dy: -b.height * 0.5)) { negatives.append(r) }
        }
        let prints = ObjectFinder.featurePrints(image, boxes: [b] + shifted + negatives)
        guard let f = prints.first ?? nil else { return nil }
        feature = f
        func dist(_ o: VNFeaturePrintObservation?) -> Float? {
            guard let o else { return nil }
            var d: Float = 0
            return (try? f.computeDistance(&d, to: o)) != nil ? d : nil
        }
        let pos = prints[1..<(1 + shifted.count)].compactMap(dist)
        let neg = prints.dropFirst(1 + shifted.count).compactMap(dist).sorted()
        let dp = pos.isEmpty ? 0.3 : pos.reduce(0, +) / Float(pos.count)
        // The closest backgrounds matter most: a match must beat those.
        let k = max(1, neg.count / 2)
        let dn = neg.isEmpty ? dp * 2.5 : neg.prefix(k).reduce(0, +) / Float(min(k, neg.count))
        distPos = dp
        distNeg = max(dn, dp * 1.25 + 1e-3)
        roundness = RoundFit.fit(image, near: b, sizeRange: 0.85...1.18, shift: 0.15, preferLarger: false)?.score ?? 0
    }
}

/// Finds a reference object in other photos, on this Mac.
///
/// 1. Proposals: the luma template is matched by normalised cross-correlation at several sizes
///    (0.12×–2.5× the reference: a ball far away is much smaller), together with the object's colour, on a downscaled copy of the photo.
/// 2. Re-ranking: the best proposals are compared with every reference by Vision feature prints,
///    calibrated per reference, and a proposal near the object's spot in the previous burst shot
///    gets a small bonus.
public enum ObjectFinder {
    public struct Detection: Sendable, Hashable, Codable {
        /// Normalised box (0…1, top-left origin) in the upright photo.
        public var box: CGRect
        /// 0…1. Below `unsureBelow` the photo is flagged for checking.
        public var confidence: Double
        public init(box: CGRect, confidence: Double) { self.box = box; self.confidence = confidence }
    }

    public struct Result: Sendable {
        /// Width / height of the upright photo.
        public var aspect: Double
        /// nil when nothing looked enough like the object.
        public var detection: Detection?
        /// Long side of the full photo in pixels, when known.
        public var nativeLong: Int?
        public init(aspect: Double, detection: Detection?, nativeLong: Int? = nil) {
            self.aspect = aspect; self.detection = detection; self.nativeLong = nativeLong
        }
    }

    /// Long edge the photos are searched at.
    public static let workPixel = 1600
    /// Template long side in pixels for the correlation pass (odd).
    static let templateLong = 15
    public static let unsureBelow = 0.5
    static let notFoundBelow = 0.22
    /// Sizes searched, relative to each reference: the ball is often chosen close up (held by the
    /// referee) and then appears far smaller in play.
    static let scales: [Double] = [0.12, 0.155, 0.2, 0.26, 0.33, 0.42, 0.53, 0.66, 0.82, 1.0, 1.25, 1.55, 2.0, 2.5]
    /// A round object's found box is replaced by a fitted circle when it scores at least this.
    public static let roundAccept = 0.3

    /// Finds the object of `references` in `url`. `prior` is the object's box in a burst shot just
    /// before this one (normalised), if known.
    public static func find(in url: URL, references: [ObjectReference], prior: CGRect? = nil) -> Result? {
        guard let image = ImageLoader.thumbnail(url: url, maxPixel: workPixel) else { return nil }
        var r = find(in: image, references: references, prior: prior)
        r.nativeLong = ImageLoader.nativeLongEdge(url)
        return r
    }

    public static func find(in image: CGImage, references: [ObjectReference], prior: CGRect? = nil) -> Result {
        let aspect = Double(image.width) / Double(max(image.height, 1))
        guard !references.isEmpty else { return Result(aspect: aspect, detection: nil) }
        let long = Double(max(image.width, image.height))

        // Correlation uses the first reference (the user's own box) and the latest few fixes.
        let corrRefs = references.count <= 3 ? references : [references[0]] + references.suffix(2)
        var props: [Proposal] = []
        for ref in corrRefs {
            for s in scales {
                props += proposals(image, ref: ref, expectedPx: ref.relSize * s * long, perScale: 8)
            }
        }
        if let prior {
            // Always consider the spot of the previous shot as well, at the size it had there.
            props.append(Proposal(box: prior, corr: 0))
        }
        props = nonMaxSuppressed(props, limit: 24)
        guard !props.isEmpty else { return Result(aspect: aspect, detection: nil) }

        // Re-rank with feature prints against every reference.
        let fp = featurePrints(image, boxes: props.map(\.box))
        var scored: [(box: CGRect, score: Double)] = []
        for (p, f) in zip(props, fp) {
            var sim = 0.0
            if let f {
                for ref in references {
                    var d: Float = 0
                    guard (try? ref.feature.computeDistance(&d, to: f)) != nil else { continue }
                    let s = Double((ref.distNeg - d) / (ref.distNeg - ref.distPos))
                    sim = max(sim, min(max(s, 0), 1.2))
                }
            }
            var score = 0.45 * p.corr + 0.55 * min(sim, 1)
            if let prior {
                let dx = Double(p.box.midX - prior.midX) * aspect, dy = Double(p.box.midY - prior.midY)
                score += 0.12 * max(0, 1 - (dx * dx + dy * dy).squareRoot() / 0.15)
            }
            scored.append((p.box, score))
        }
        scored.sort { $0.score > $1.score }
        // A round object (a ball): the best few must also have a round outline, which knees,
        // heads and roof tiles of the same colours mostly don't.
        let roundness = references.map(\.roundness).max() ?? 0
        if roundness >= roundAccept {
            for i in 0..<min(10, scored.count) {
                let fit = RoundFit.fit(image, near: scored[i].box, sizeRange: 0.7...1.4, shift: 0.35, preferLarger: false)
                let rel = min(1, (fit?.score ?? 0) / roundness)
                scored[i].score *= 0.45 + 0.55 * rel
            }
            scored.sort { $0.score > $1.score }
        }
        guard let best = scored.first, best.score >= notFoundBelow else { return Result(aspect: aspect, detection: nil) }
        // Runner-up somewhere else (not the same object at another scale).
        let runner = scored.dropFirst().first { !$0.box.intersects(best.box) }?.score ?? 0
        let margin = best.score - runner
        var conf = min(1, best.score / 0.75)
        if margin < 0.1 { conf *= 0.55 + 4.5 * max(margin, 0) }
        var box = refine(image, box: best.box, ref: references[0]).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        if box.isNull { box = best.box }
        // A ball: measure it by its outline, so it can be shown at exactly the same size everywhere.
        if references[0].roundness >= roundAccept,
           let fit = RoundFit.fit(image, near: box, sizeRange: 0.75...1.4, shift: 0.3, preferLarger: false),
           fit.score >= max(roundAccept, 0.6 * references[0].roundness) {
            box = fit.box
        } else if references[0].roundness >= roundAccept {
            // No clear round outline where the ball should be: let the user check it.
            conf = min(conf, unsureBelow * 0.9)
        }
        return Result(aspect: aspect, detection: Detection(box: box, confidence: min(max(conf, 0), 1)))
    }

    /// Measures a round object (a ball) roughly at `box` in `url` by its outline: the exact box,
    /// or nil when no clear round outline is there.
    public static func measureRound(in url: URL, near box: CGRect) -> CGRect? {
        guard let image = ImageLoader.thumbnail(url: url, maxPixel: workPixel),
              let fit = RoundFit.fit(image, near: box, sizeRange: 0.6...1.7, shift: 0.5, preferLarger: false),
              fit.score >= 0.5 else { return nil }
        let b = fit.box.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        return b.isNull ? nil : b
    }

    // MARK: - Correlation proposals

    struct Proposal { var box: CGRect; var corr: Double }

    /// Positions in `image` that look like `ref` when it is `expectedPx` (geometric-mean side) big.
    static func proposals(_ image: CGImage, ref: ObjectReference, expectedPx: Double, perScale: Int,
                          templateLong: Int = ObjectFinder.templateLong, blurRadius: Int = 0) -> [Proposal] {
        guard expectedPx >= 4 else { return [] }
        // Template side T; the photo is scaled so the object is about T pixels.
        // Small objects: a slightly smaller template in the search pass, so the photo is still
        // reduced (speed). The refining pass (blurred) keeps every pixel.
        var T = min(Double(templateLong), max(7, expectedPx * (blurRadius > 0 ? 1 : 0.7)))
        T = max(T, 7)
        let f = min(1, T / expectedPx)
        let iw = Int((Double(image.width) * f).rounded()), ih = Int((Double(image.height) * f).rounded())
        let sa = ref.boxAspect.squareRoot()
        var tw = Int((T * sa).rounded()) | 1, th = Int((T / sa).rounded()) | 1
        tw = max(3, min(tw, 61)); th = max(3, min(th, 61))
        guard iw > tw + 2, ih > th + 2, let img = Planes(image, width: iw, height: ih),
              let tpl = Planes(ref.patch, width: tw, height: th) else { return [] }

        // Only an oval a little larger than the object is compared: the box's corners are background
        // (often a player right next to the ball), which would pull the match off centre. The thin
        // ring of surroundings that is kept holds the object's outline.
        let mask: [Float] = (0..<(tw * th)).map { i in
            let dx = (Double(i % tw) + 0.5 - Double(tw) / 2) / (Double(tw) / 2 * 1.15)
            let dy = (Double(i / tw) + 0.5 - Double(th) / 2) / (Double(th) / 2 * 1.15)
            return dx * dx + dy * dy <= 1 ? 1 : 0
        }
        let n = Double(mask.reduce(0, +))
        // Blurring hides surface pattern (a ball's panels turn as it spins), leaving its outline.
        let luma = blurRadius > 0 ? boxBlur(img.luma, iw, ih, blurRadius) : img.luma
        let tLuma = blurRadius > 0 ? boxBlur(tpl.luma, tw, th, blurRadius) : tpl.luma
        let tMean = zip(tLuma, mask).reduce(Float(0)) { $0 + $1.0 * $1.1 } / Float(n)
        let t0 = zip(tLuma, mask).map { ($0 - tMean) * $1 }
        let tNorm = Double(t0.reduce(0) { $0 + $1 * $1 }).squareRoot()
        // Contrast of the object (its luma spread): blank sky or a white wall that only matches its
        // colour has far less.
        let tStd = tNorm / n.squareRoot()

        // Σ I·T', Σ I and Σ I² over the oval at every position (vDSP_imgfir: same-size output,
        // centred kernel).
        func filter(_ a: [Float], _ k: [Float]) -> [Float] {
            var c = [Float](repeating: 0, count: iw * ih)
            a.withUnsafeBufferPointer { a in k.withUnsafeBufferPointer { k in c.withUnsafeMutableBufferPointer { c in
                vDSP_imgfir(a.baseAddress!, vDSP_Length(ih), vDSP_Length(iw), k.baseAddress!, c.baseAddress!,
                            vDSP_Length(th), vDSP_Length(tw))
            } } }
            return c
        }
        let corr = filter(luma, t0)
        let sumM = filter(luma, mask)
        let sumM2 = filter(luma.map { $0 * $0 }, mask)
        let sR = Integral(img.r, width: iw, height: ih), sG = Integral(img.g, width: iw, height: ih)
        let sB = Integral(img.b, width: iw, height: ih)
        let hx = tw / 2, hy = th / 2
        // Middle of the window for colour (as for the reference).
        let mx = max(1, tw / 4), my = max(1, th / 4)
        let (cr, cg, cb) = ref.chroma

        // Best per cell (cells of about half the object) as local maxima.
        let cell = max(2, min(tw, th) / 2)
        let cols = (iw + cell - 1) / cell, rows = (ih + cell - 1) / cell
        var best = [(score: Double, x: Int, y: Int)](repeating: (-1, 0, 0), count: cols * rows)
        var map = [Double](repeating: 0, count: iw * ih)
        for y in hy..<(ih - hy) {
            for x in hx..<(iw - hx) {
                let s = Double(sumM[y * iw + x])
                let v = Double(sumM2[y * iw + x]) - s * s / n
                let ncc = v > 1e-6 && tNorm > 1e-6 ? Double(corr[y * iw + x]) / (v.squareRoot() * tNorm) : 0
                let ix0 = x - hx + mx, iy0 = y - hy + my, ix1 = x + hx + 1 - mx, iy1 = y + hy + 1 - my
                let r = sR.sum(ix0, iy0, ix1, iy1), g = sG.sum(ix0, iy0, ix1, iy1), b = sB.sum(ix0, iy0, ix1, iy1)
                let tot = max(r + g + b, 1e-4)
                let dc = pow(r / tot - Double(cr), 2) + pow(g / tot - Double(cg), 2) + pow(b / tot - Double(cb), 2)
                let area = Double(max(1, (ix1 - ix0) * (iy1 - iy0)))
                let dl = (r + g + b) / (3 * area) - Double(ref.lumaMean)
                let color = 0.75 * exp(-dc / (2 * 0.035 * 0.035)) + 0.25 * exp(-dl * dl / (2 * 0.25 * 0.25))
                let texture = min(1, (max(v, 0) / n).squareRoot() / max(0.35 * tStd, 0.02))
                let score = (0.6 * max(ncc, 0) + 0.4 * color) * texture
                let ci = (y / cell) * cols + x / cell
                map[y * iw + x] = score
                if score > best[ci].score { best[ci] = (score, x, y) }
            }
        }
        // Keep cells that beat their neighbours.
        var out: [Proposal] = []
        for cy in 0..<rows {
            for cx in 0..<cols {
                let c = best[cy * cols + cx]
                guard c.score > 0 else { continue }
                var isMax = true
                for dy in -1...1 where isMax { for dx in -1...1 where !(dx == 0 && dy == 0) {
                    let nx = cx + dx, ny = cy + dy
                    if nx >= 0, ny >= 0, nx < cols, ny < rows, best[ny * cols + nx].score > c.score { isMax = false; break }
                } }
                if isMax {
                    // Sub-pixel peak: a parabola through the scores either side.
                    func offset(_ a: Double, _ m: Double, _ b: Double) -> Double {
                        let d = a - 2 * m + b
                        return d < -1e-9 ? min(max(0.5 * (a - b) / d, -0.5), 0.5) : 0
                    }
                    let ox = c.x > hx && c.x < iw - hx - 1
                        ? offset(map[c.y * iw + c.x - 1], c.score, map[c.y * iw + c.x + 1]) : 0
                    let oy = c.y > hy && c.y < ih - hy - 1
                        ? offset(map[(c.y - 1) * iw + c.x], c.score, map[(c.y + 1) * iw + c.x]) : 0
                    let box = CGRect(x: (Double(c.x - hx) + ox) / Double(iw), y: (Double(c.y - hy) + oy) / Double(ih),
                                     width: Double(tw) / Double(iw), height: Double(th) / Double(ih))
                    out.append(Proposal(box: box, corr: c.score))
                }
            }
        }
        out.sort { $0.corr > $1.corr }
        return Array(out.prefix(perScale))
    }

    /// Sharpens the position and size of a found box: a finer correlation search (bigger template,
    /// small steps in size) in the area around it. The slides depend on the centre being exact.
    static func refine(_ image: CGImage, box: CGRect, ref: ObjectReference) -> CGRect {
        let W = Double(image.width), H = Double(image.height)
        let area = box.insetBy(dx: -box.width, dy: -box.height).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        let px = CGRect(x: area.minX * W, y: area.minY * H, width: area.width * W, height: area.height * H).integral
        guard !area.isNull, let crop = image.cropping(to: px) else { return box }
        let size = (Double(box.width) * W * Double(box.height) * H).squareRoot()
        var best: (CGRect, Double)?
        for s in [0.82, 0.9, 1.0, 1.1, 1.22] {
            for p in proposals(crop, ref: ref, expectedPx: size * s, perScale: 1, templateLong: 31, blurRadius: 5) where p.corr > (best?.1 ?? -1) {
                let b = CGRect(x: (px.minX + p.box.minX * px.width) / W, y: (px.minY + p.box.minY * px.height) / H,
                               width: p.box.width * px.width / W, height: p.box.height * px.height / H)
                best = (b, p.corr)
            }
        }
        // Only a small correction: never jump to something else.
        guard let (b, _) = best, abs(b.midX - box.midX) < box.width * 0.6, abs(b.midY - box.midY) < box.height * 0.6
        else { return box }
        return b
    }

    /// Best proposals, dropping ones that overlap a better one a lot.
    static func nonMaxSuppressed(_ props: [Proposal], limit: Int) -> [Proposal] {
        var kept: [Proposal] = []
        for p in props.sorted(by: { $0.corr > $1.corr }) {
            let dup = kept.contains { k in
                let i = k.box.intersection(p.box)
                guard !i.isNull else { return false }
                let inter = i.width * i.height
                return inter / (k.box.width * k.box.height + p.box.width * p.box.height - inter) > 0.35
            }
            if !dup { kept.append(p) }
            if kept.count >= limit { break }
        }
        return kept
    }

    // MARK: - Feature prints

    /// Vision feature print of each normalised box (top-left origin) in `image`; nil where it failed.
    static func featurePrints(_ image: CGImage, boxes: [CGRect]) -> [VNFeaturePrintObservation?] {
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        let requests: [VNGenerateImageFeaturePrintRequest?] = boxes.map { b in
            let r = b.intersection(unit)
            guard !r.isNull, r.width * Double(image.width) >= 2, r.height * Double(image.height) >= 2 else { return nil }
            let req = VNGenerateImageFeaturePrintRequest()
            req.imageCropAndScaleOption = .scaleFill
            // Vision's region of interest has a bottom-left origin.
            req.regionOfInterest = CGRect(x: r.minX, y: 1 - r.maxY, width: r.width, height: r.height)
            return req
        }
        let valid = requests.compactMap { $0 }
        guard !valid.isEmpty else { return requests.map { _ in nil } }
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try? handler.perform(valid)
        return requests.map { $0?.results?.first as? VNFeaturePrintObservation }
    }
}

/// Two passes of a (2r+1)² box blur, clamped at the borders.
func boxBlur(_ v: [Float], _ w: Int, _ h: Int, _ r: Int) -> [Float] {
    var a = v, b = v
    for _ in 0..<2 {
        for y in 0..<h {
            for x in 0..<w {
                var s: Float = 0
                for k in -r...r { s += a[y * w + min(max(x + k, 0), w - 1)] }
                b[y * w + x] = s / Float(2 * r + 1)
            }
        }
        for y in 0..<h {
            for x in 0..<w {
                var s: Float = 0
                for k in -r...r { s += b[min(max(y + k, 0), h - 1) * w + x] }
                a[y * w + x] = s / Float(2 * r + 1)
            }
        }
    }
    return a
}

/// Small deterministic random numbers (0..<1).
struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> Double {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        z ^= z >> 31
        return Double(z >> 11) / Double(1 << 53)
    }
}
