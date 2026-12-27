import Foundation

/// Colour/tone treatment of each `EditStyle`, baked into a 3D lookup table (applied in gamma-encoded
/// sRGB, like Lightroom curves). The look's strength is baked into the table too, so 0…150% costs
/// nothing extra at render time. Tables are cached.
enum LookTable {
    static let dimension = 32

    /// A look: optional curves (5 output values at inputs 0, .25, .5, .75, 1), saturation,
    /// an optional monochrome mix, and split-toning offsets for shadows / highlights.
    struct Spec {
        var curve: [Double]?
        var red: [Double]?, green: [Double]?, blue: [Double]?
        var saturation = 1.0
        var mono: (Double, Double, Double)?
        var shadowTint = (0.0, 0.0, 0.0)
        var highlightTint = (0.0, 0.0, 0.0)
        /// Pulls warm hues towards orange and cool hues towards teal (0…1).
        var tealOrange = 0.0
        /// Targeted colour changes: hue band centre/width (°), hue shift (°), saturation ×, luminance ±.
        var hues: [HueShift] = []
    }

    struct HueShift: Sendable {
        var centre, width, shift, sat, lum: Double
        init(_ centre: Double, _ width: Double, _ shift: Double, _ sat: Double, _ lum: Double) {
            self.centre = centre; self.width = width; self.shift = shift; self.sat = sat; self.lum = lum
        }
    }

    static func spec(_ style: EditStyle) -> Spec? {
        switch style {
        case .natural, .soft:
            return nil
        case .vivid:
            return Spec(curve: [0, 0.23, 0.5, 0.78, 1])
        case .dramatic:
            return Spec(curve: [0, 0.2, 0.5, 0.81, 1], saturation: 0.95)
        case .cinematic:
            return Spec(curve: [0.02, 0.22, 0.5, 0.79, 0.98], saturation: 0.95,
                        shadowTint: (-0.035, 0.015, 0.06), highlightTint: (0.06, 0.02, -0.045))
        case .golden:
            return Spec(curve: [0.02, 0.25, 0.52, 0.77, 0.99], saturation: 1.05,
                        shadowTint: (0.03, 0.012, -0.02), highlightTint: (0.06, 0.03, -0.045))
        case .nordic:
            return Spec(curve: [0.04, 0.27, 0.51, 0.76, 0.98], saturation: 0.82,
                        shadowTint: (-0.02, 0.0, 0.035), highlightTint: (-0.02, 0.01, 0.035))
        case .portra:
            return Spec(curve: [0.04, 0.27, 0.52, 0.76, 0.97], saturation: 0.9,
                        shadowTint: (0.0, 0.012, 0.02), highlightTint: (0.03, 0.015, -0.01))
        case .moody:
            return Spec(curve: [0.04, 0.2, 0.45, 0.72, 0.94], saturation: 0.78,
                        shadowTint: (-0.02, 0.012, 0.03), highlightTint: (0.015, 0.005, -0.01))
        case .pastel:
            return Spec(curve: [0.14, 0.36, 0.58, 0.8, 0.97], saturation: 0.7,
                        shadowTint: (0.01, 0.0, 0.03), highlightTint: (0.025, 0.0, 0.02))
        case .crossProcess:
            return Spec(curve: nil,
                        red: [0, 0.18, 0.52, 0.84, 1], green: [0.02, 0.22, 0.52, 0.8, 0.98], blue: [0.12, 0.3, 0.48, 0.66, 0.84],
                        saturation: 1.1)
        case .film:
            return Spec(curve: [0.06, 0.25, 0.51, 0.76, 0.95], saturation: 0.95)
        case .matte:
            return Spec(curve: [0.1, 0.28, 0.5, 0.74, 0.93], saturation: 0.9)
        case .fade:
            return Spec(curve: [0.16, 0.32, 0.52, 0.72, 0.9], saturation: 0.75,
                        highlightTint: (0.015, 0.01, 0.0))
        case .bleachBypass:
            return Spec(curve: [0, 0.16, 0.5, 0.85, 1], saturation: 0.5)
        case .highKey:
            return Spec(curve: [0.05, 0.38, 0.64, 0.85, 1], saturation: 0.9)
        case .lowKey:
            return Spec(curve: [0, 0.12, 0.34, 0.62, 0.92], saturation: 0.95)
        case .bw:
            return Spec(curve: [0, 0.2, 0.5, 0.81, 1], mono: (0.30, 0.59, 0.11))
        case .sepia:
            return Spec(curve: [0.03, 0.24, 0.5, 0.77, 0.97], mono: (0.30, 0.59, 0.11),
                        shadowTint: (0.06, 0.02, -0.05), highlightTint: (0.06, 0.035, -0.03))
        case .selenium:
            return Spec(curve: [0, 0.2, 0.5, 0.8, 1], mono: (0.30, 0.59, 0.11),
                        shadowTint: (0.02, -0.012, 0.045))
        case .infrared:
            return Spec(curve: [0, 0.16, 0.5, 0.86, 1], mono: (0.25, 1.05, -0.30))
        default:
            return LookCatalog.def(style)?.spec
        }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: Data] = [:]
    /// Smaller tables for the look strip's thumbnails (123 looks × 17³ stays cheap).
    static let previewDimension = 17

    /// Cube data for `CIColorCubeWithColorSpace`, or nil when the look changes nothing.
    static func cube(for style: EditStyle, strength: Double, dimension n: Int = dimension) -> Data? {
        let s = (min(max(strength, 0), 1.5) * 20).rounded() / 20 // 5 % steps keep the cache small
        guard s > 0, let spec = spec(style) else { return nil }
        let key = "\(style.rawValue)#\(s)#\(n)"
        if let d = lock.withLock({ cache[key] }) { return d }
        let data = build(spec, strength: s, n: n)
        lock.withLock {
            if cache.count > 200 { cache.removeAll() }
            cache[key] = data
        }
        return data
    }

    /// Teal & orange split and targeted hue/saturation/luminance changes, weighted by how coloured
    /// a pixel is (greys and near-greys stay neutral).
    static func shiftHues(_ r: Double, _ g: Double, _ b: Double, _ spec: Spec) -> (Double, Double, Double) {
        var (h, s, l) = AdjustTable.rgbToHSL(r, g, b)
        guard s > 0.02 else { return (r, g, b) }
        let colourWeight = min(1, s * 2.5)
        func dist(_ a: Double, _ b: Double) -> Double { let d = abs(a - b).truncatingRemainder(dividingBy: 360); return min(d, 360 - d) }
        if spec.tealOrange > 0 {
            let k = spec.tealOrange * colourWeight
            if dist(h, 30) < 45 {                       // reds/oranges/yellows → orange
                let w = 1 - dist(h, 30) / 45
                h += (30 - h) * 0.5 * k * w; s *= 1 + 0.15 * k * w
            } else if dist(h, 195) < 75 {               // greens/aquas/blues → teal
                let w = 1 - dist(h, 195) / 75
                var d = 195 - h; if d > 180 { d -= 360 }; if d < -180 { d += 360 }
                h += d * 0.45 * k * w; s *= 1 + 0.1 * k * w
            }
        }
        for hs in spec.hues {
            let d = dist(h, hs.centre)
            guard d < hs.width else { continue }
            var w = 1 - d / hs.width
            w = w * w * (3 - 2 * w) * colourWeight
            h += hs.shift * w
            s *= 1 + (hs.sat - 1) * w
            l += hs.lum * w * (1 - abs(2 * l - 1))
        }
        return AdjustTable.hslToRGB(h, min(max(s, 0), 1), min(max(l, 0), 1))
    }

    private static func build(_ spec: Spec, strength: Double, n: Int) -> Data {
        let master = spec.curve.map(Curve.init)
        let cr = spec.red.map(Curve.init), cg = spec.green.map(Curve.init), cb = spec.blue.map(Curve.init)
        var values = [Float](repeating: 0, count: n * n * n * 4)
        var i = 0
        for bi in 0..<n {
            for gi in 0..<n {
                for ri in 0..<n {
                    let r0 = Double(ri) / Double(n - 1), g0 = Double(gi) / Double(n - 1), b0 = Double(bi) / Double(n - 1)
                    var r = r0, g = g0, b = b0
                    if spec.tealOrange > 0 || !spec.hues.isEmpty {
                        (r, g, b) = shiftHues(r, g, b, spec)
                    }
                    if let m = spec.mono {
                        let l = min(max(m.0 * r + m.1 * g + m.2 * b, 0), 1)
                        r = l; g = l; b = l
                    }
                    if spec.saturation != 1 {
                        let l = 0.2126 * r + 0.7152 * g + 0.0722 * b
                        r = l + (r - l) * spec.saturation
                        g = l + (g - l) * spec.saturation
                        b = l + (b - l) * spec.saturation
                    }
                    if let master { r = master(r); g = master(g); b = master(b) }
                    if let cr { r = cr(r) }
                    if let cg { g = cg(g) }
                    if let cb { b = cb(b) }
                    let l = min(max(0.2126 * r + 0.7152 * g + 0.0722 * b, 0), 1)
                    let ws = (1 - l) * (1 - l), wh = l * l
                    r += spec.shadowTint.0 * ws + spec.highlightTint.0 * wh
                    g += spec.shadowTint.1 * ws + spec.highlightTint.1 * wh
                    b += spec.shadowTint.2 * ws + spec.highlightTint.2 * wh
                    // Strength: blend from identity (and extrapolate above 100 %).
                    r = r0 + (r - r0) * strength
                    g = g0 + (g - g0) * strength
                    b = b0 + (b - b0) * strength
                    values[i] = Float(min(max(r, 0), 1))
                    values[i + 1] = Float(min(max(g, 0), 1))
                    values[i + 2] = Float(min(max(b, 0), 1))
                    values[i + 3] = 1
                    i += 4
                }
            }
        }
        return values.withUnsafeBufferPointer { Data(buffer: $0) }
    }
}

/// Smooth monotone curve through 5 points at x = 0, .25, .5, .75, 1 (Fritsch–Carlson).
public struct Curve {
    let xs: [Double] = [0, 0.25, 0.5, 0.75, 1]
    let ys: [Double]
    let ms: [Double]

    public init(_ rawYs: [Double]) {
        let padded: [Double] = (0..<5).map { i in
            let v = i < rawYs.count ? rawYs[i] : Double(i) * 0.25
            return v.isFinite ? min(max(v, 0), 1) : Double(i) * 0.25
        }
        self.ys = padded
        let n = padded.count
        var d = [Double](repeating: 0, count: n - 1)
        for k in 0..<(n - 1) { d[k] = (padded[k + 1] - padded[k]) / 0.25 }
        var m = [Double](repeating: 0, count: n)
        m[0] = d[0]; m[n - 1] = d[n - 2]
        for k in 1..<(n - 1) { m[k] = d[k - 1] * d[k] <= 0 ? 0 : (d[k - 1] + d[k]) / 2 }
        for k in 0..<(n - 1) where d[k] == 0 { m[k] = 0; m[k + 1] = 0 }
        for k in 0..<(n - 1) where d[k] != 0 {
            let a = m[k] / d[k], b = m[k + 1] / d[k], s = a * a + b * b
            if s > 9 { let t = 3 / s.squareRoot(); m[k] = t * a * d[k]; m[k + 1] = t * b * d[k] }
        }
        ms = m
    }

    public func callAsFunction(_ x: Double) -> Double {
        let x = min(max(x, 0), 1)
        let k = min(Int(x / 0.25), 3)
        let h = 0.25, t = (x - xs[k]) / h
        let t2 = t * t, t3 = t2 * t
        let y = (2 * t3 - 3 * t2 + 1) * ys[k] + (t3 - 2 * t2 + t) * h * ms[k]
            + (-2 * t3 + 3 * t2) * ys[k + 1] + (t3 - t2) * h * ms[k + 1]
        return min(max(y, 0), 1)
    }
}
