import Foundation
import CoreGraphics

/// Fits a circle to the outline of a round object (a ball) near a rough box: makes a hand-drawn
/// selection tight, and measures found balls exactly so they can be shown at the same size.
public enum RoundFit {
    public struct Fit: Sendable, Hashable {
        /// Normalised box (top-left origin) around the circle: square in pixels.
        public var box: CGRect
        /// How well the circle follows an edge all the way round: 0 (nothing) … 1 (sharp everywhere).
        public var score: Double
    }

    /// Below this the fit isn't trusted for a selection.
    public static let acceptScore = 0.32

    /// Best circle near `box` (normalised, top-left origin) in `image`. Its diameter is within
    /// `sizeRange` times the box's size (geometric mean of its sides) and its centre moves at most
    /// `shift` times that size. nil if the area can't be read.
    /// `preferLarger` favours the outline over smaller curves inside the object (panel seams,
    /// a hand): right for a loose hand-drawn box, not for measuring a found ball.
    public static func fit(_ image: CGImage, near box: CGRect, sizeRange: ClosedRange<Double> = 0.6...1.8,
                           shift: Double = 0.6, preferLarger: Bool = true) -> Fit? {
        let W = Double(image.width), H = Double(image.height)
        let b = box.standardized
        let d0 = (Double(b.width) * W * Double(b.height) * H).squareRoot()
        guard d0 >= 3, W > 8, H > 8 else { return nil }
        let cx0 = Double(b.midX) * W, cy0 = Double(b.midY) * H
        // Region holding every candidate circle, with a margin for the gradients.
        let reach = shift * d0 + sizeRange.upperBound * d0 / 2 + 3
        let region = CGRect(x: cx0 - reach, y: cy0 - reach, width: 2 * reach, height: 2 * reach)
            .intersection(CGRect(x: 0, y: 0, width: W, height: H)).integral
        guard region.width >= 6, region.height >= 6, let crop = image.cropping(to: region) else { return nil }
        // Work so the largest circle is about 140 px across: small balls are enlarged (smooth
        // sub-pixel edges), big ones reduced (speed).
        let sc = min(4, max(0.25, 140 / (sizeRange.upperBound * d0)))
        let rw = max(6, Int((Double(region.width) * sc).rounded())), rh = max(6, Int((Double(region.height) * sc).rounded()))
        guard let p = Planes(crop, width: rw, height: rh) else { return nil }
        let sx = Double(rw) / Double(region.width), sy = Double(rh) / Double(region.height)

        // Colour gradients (central differences), lightly smoothed.
        let blur = d0 * sc > 40 ? 1 : 0
        let chans = [p.r, p.g, p.b].map { blur > 0 ? boxBlur($0, rw, rh, blur) : $0 }
        var gx = [[Float]](repeating: [Float](repeating: 0, count: rw * rh), count: 3), gy = gx
        var mags: [Float] = []
        mags.reserveCapacity(rw * rh)
        for c in 0..<3 {
            let v = chans[c]
            for y in 1..<(rh - 1) {
                for x in 1..<(rw - 1) {
                    let i = y * rw + x
                    gx[c][i] = (v[i + 1] - v[i - 1]) / 2
                    gy[c][i] = (v[i + rw] - v[i - rw]) / 2
                }
            }
        }
        for i in 0..<(rw * rh) {
            var m: Float = 0
            for c in 0..<3 { m += (gx[c][i] * gx[c][i] + gy[c][i] * gy[c][i]).squareRoot() }
            mags.append(m)
        }
        // Strong-edge level of this area, so the score doesn't depend on contrast.
        let sorted = mags.sorted()
        let gScale = max(sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.92))], 0.02)

        let n = 64
        let dirs = (0..<n).map { k -> (Double, Double) in
            let a = Double(k) / Double(n) * 2 * .pi
            return (cos(a), sin(a))
        }
        func sample(_ a: [Float], _ x: Double, _ y: Double) -> Float {
            let x0 = Int(floor(x)), y0 = Int(floor(y))
            guard x0 >= 0, y0 >= 0, x0 < rw - 1, y0 < rh - 1 else { return 0 }
            let fx = Float(x - Double(x0)), fy = Float(y - Double(y0))
            let i = y0 * rw + x0
            return (a[i] * (1 - fx) + a[i + 1] * fx) * (1 - fy) + (a[i + rw] * (1 - fx) + a[i + rw + 1] * fx) * fy
        }
        // Mean over the circle of the edge strength across it (each colour's gradient along the
        // radius), capped so a few very sharp spots can't carry a circle that misses the rest.
        // `peak` also rewards the strongest part of the edge, so among circles that all touch a
        // (blurred, wide) edge the one through its middle wins, not the largest.
        func score(_ cx: Double, _ cy: Double, _ r: Double) -> (s: Double, peak: Double) {
            var s = 0.0, peak = 0.0
            for (dx, dy) in dirs {
                let x = cx + r * dx, y = cy + r * dy
                var e: Float = 0
                for c in 0..<3 { e += abs(sample(gx[c], x, y) * Float(dx) + sample(gy[c], x, y) * Float(dy)) }
                let v = Double(e / gScale)
                s += min(v, 1); peak += min(v, 4) / 4
            }
            return (s / Double(n), peak / Double(n))
        }

        // Coarse search, then finer steps around the best circle.
        let ccx = (cx0 - Double(region.minX)) * sx, ccy = (cy0 - Double(region.minY)) * sy
        let ds = d0 * sc
        let rMin = max(1.5, sizeRange.lowerBound * ds / 2), rMax = sizeRange.upperBound * ds / 2
        let reachC = shift * ds
        // The circle must hold the point the box was drawn around near its middle: it is the object,
        // not some curve beside it.
        func allowed(_ x: Double, _ y: Double, _ r: Double) -> Bool {
            let d = hypot(x - ccx, y - ccy)
            return d <= reachC + 1e-9 && d <= max(0.4 * r, 0.12 * ds)
        }
        func rank(_ s: (s: Double, peak: Double), _ r: Double) -> Double {
            let v = s.s + 0.25 * s.peak
            return preferLarger ? v * pow(r / rMax, 0.15) : v
        }
        var best = (x: ccx, y: ccy, r: (rMin + rMax) / 2, s: -1.0, k: -1.0)
        var step = max(1, ds * 0.06)
        var y = ccy - reachC
        while y <= ccy + reachC {
            var x = ccx - reachC
            while x <= ccx + reachC {
                var r = rMin
                while r <= rMax {
                    if allowed(x, y, r) {
                        let s = score(x, y, r), k = rank(s, r)
                        if k > best.k { best = (x, y, r, s.s, k) }
                    }
                    r += step
                }
                x += step
            }
            y += step
        }
        for _ in 0..<4 {
            step /= 2.5
            let c = best
            for oy in -2...2 { for ox in -2...2 { for orr in -2...2 {
                let x = c.x + Double(ox) * step, y = c.y + Double(oy) * step
                let r = min(max(c.r + Double(orr) * step, rMin), rMax)
                guard allowed(x, y, r) else { continue }
                let s = score(x, y, r), k = rank(s, r)
                if k > best.k { best = (x, y, r, s.s, k) }
            } } }
        }
        guard best.s > 0 else { return nil }

        // The best circle can follow sharp seams inside a ball instead of its softer outline. The
        // outline is the outermost clear edge in every direction: find it along rays from the
        // centre and fit a circle through those points, ignoring the rays that hit something else
        // (a leg, a line) beyond the ball.
        func radial(_ x: Double, _ y: Double, _ dx: Double, _ dy: Double) -> Double {
            var e: Float = 0
            for c in 0..<3 { e += abs(sample(gx[c], x, y) * Float(dx) + sample(gy[c], x, y) * Float(dy)) }
            return Double(e)
        }
        func outline(_ cx: Double, _ cy: Double, _ r0: Double) -> (x: Double, y: Double, r: Double, inliers: Double)? {
            let lo = max(1.5, 0.55 * r0), hi = min(rMax * 1.08, 1.6 * r0)
            guard hi > lo + 2 else { return nil }
            var pts: [(x: Double, y: Double)] = []
            for (dx, dy) in dirs {
                var prof: [(t: Double, e: Double)] = []
                var t = lo
                while t <= hi { prof.append((t, radial(cx + t * dx, cy + t * dy, dx, dy))); t += 0.5 }
                guard prof.count >= 3, let mx = prof.map(\.e).max(), mx > Double(gScale) * 0.3 else { continue }
                for i in stride(from: prof.count - 2, through: 1, by: -1)
                where prof[i].e >= 0.4 * mx && prof[i].e >= prof[i - 1].e && prof[i].e >= prof[i + 1].e {
                    let a = prof[i - 1].e, m = prof[i].e, b = prof[i + 1].e, d = a - 2 * m + b
                    let off = d < -1e-12 ? min(max(0.5 * (a - b) / d, -0.5), 0.5) : 0
                    let tt = prof[i].t + off * 0.5
                    pts.append((cx + tt * dx, cy + tt * dy))
                    break
                }
            }
            guard pts.count >= n / 3 else { return nil }
            let tol = max(1.0, 0.045 * r0)
            func inliers(_ c: (x: Double, y: Double, r: Double)) -> [(x: Double, y: Double)] {
                pts.filter { abs(hypot($0.x - c.x, $0.y - c.y) - c.r) < tol }
            }
            var rng = SplitMix(seed: 11)
            var bestC: (x: Double, y: Double, r: Double)?
            var bestN = 0
            for _ in 0..<400 {
                let i = Int(rng.next() * Double(pts.count)), j = Int(rng.next() * Double(pts.count)), k = Int(rng.next() * Double(pts.count))
                guard i != j, j != k, i != k, let c = circleThrough(pts[i], pts[j], pts[k]),
                      c.r >= rMin, c.r <= rMax * 1.08 else { continue }
                let m = inliers(c).count
                if m > bestN { bestN = m; bestC = c }
            }
            guard var c = bestC, bestN >= max(8, n * 2 / 5) else { return nil }
            for _ in 0..<2 {
                let ins = inliers(c)
                guard ins.count >= 8, let f = leastSquaresCircle(ins) else { break }
                c = f
            }
            return (c.x, c.y, c.r, Double(inliers(c).count) / Double(n))
        }
        if let o = outline(best.x, best.y, best.r), o.r >= rMin, o.r <= rMax * 1.08, allowed(o.x, o.y, o.r) {
            let s = score(o.x, o.y, o.r).s
            best = (o.x, o.y, o.r, max(s, o.inliers), 0)
        }

        // Back to the photo (normalised).
        let px = Double(region.minX) + best.x / sx, py = Double(region.minY) + best.y / sy
        let rx = best.r / sx, ry = best.r / sy
        let out = CGRect(x: (px - rx) / W, y: (py - ry) / H, width: 2 * rx / W, height: 2 * ry / H)
        return Fit(box: out, score: best.s)
    }

    /// Circle through three points, nil if they are (nearly) on a line.
    static func circleThrough(_ a: (x: Double, y: Double), _ b: (x: Double, y: Double), _ c: (x: Double, y: Double))
        -> (x: Double, y: Double, r: Double)? {
        let d = 2 * (a.x * (b.y - c.y) + b.x * (c.y - a.y) + c.x * (a.y - b.y))
        guard abs(d) > 1e-9 else { return nil }
        let a2 = a.x * a.x + a.y * a.y, b2 = b.x * b.x + b.y * b.y, c2 = c.x * c.x + c.y * c.y
        let x = (a2 * (b.y - c.y) + b2 * (c.y - a.y) + c2 * (a.y - b.y)) / d
        let y = (a2 * (c.x - b.x) + b2 * (a.x - c.x) + c2 * (b.x - a.x)) / d
        return (x, y, hypot(a.x - x, a.y - y))
    }

    /// Least-squares circle (Kåsa) through `pts`.
    static func leastSquaresCircle(_ pts: [(x: Double, y: Double)]) -> (x: Double, y: Double, r: Double)? {
        // x² + y² + D x + E y + F = 0, solved by the normal equations.
        var m = [[Double]](repeating: [Double](repeating: 0, count: 3), count: 3)
        var v = [Double](repeating: 0, count: 3)
        for p in pts {
            let row = [p.x, p.y, 1.0], z = -(p.x * p.x + p.y * p.y)
            for i in 0..<3 { for j in 0..<3 { m[i][j] += row[i] * row[j] }; v[i] += row[i] * z }
        }
        // Gaussian elimination.
        for c in 0..<3 {
            guard let piv = (c..<3).max(by: { abs(m[$0][c]) < abs(m[$1][c]) }), abs(m[piv][c]) > 1e-12 else { return nil }
            m.swapAt(c, piv); v.swapAt(c, piv)
            for r in 0..<3 where r != c {
                let f = m[r][c] / m[c][c]
                for k in 0..<3 { m[r][k] -= f * m[c][k] }
                v[r] -= f * v[c]
            }
        }
        let D = v[0] / m[0][0], E = v[1] / m[1][1], F = v[2] / m[2][2]
        let x = -D / 2, y = -E / 2, rr = x * x + y * y - F
        guard rr > 0 else { return nil }
        return (x, y, rr.squareRoot())
    }
}
