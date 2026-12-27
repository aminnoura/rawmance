import Foundation

/// The per-pixel colour tools of a recipe (whites/blacks, tone curves, colour mixer, colour grading),
/// baked into one 3D lookup table in gamma-encoded sRGB. Cached by their values.
enum AdjustTable {
    static let dimension = 33

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: Data] = [:]

    /// Cube data for `CIColorCubeWithColorSpace`, or nil when the tools are all neutral.
    static func cube(for r: EditRecipe) -> Data? {
        let neutral = r.whites == 0 && r.blacks == 0 && r.highlightRollOff == 0 && r.midtoneContrast == 0
            && r.curve == nil && r.curveRed == nil && r.curveGreen == nil
            && r.curveBlue == nil && r.hslHue.isEmpty && r.hslSaturation.isEmpty && r.hslLuminance.isEmpty && !r.hasGrading
            && r.advanced.pastelTones == 0 && r.advanced.saturatedTones == 0
        guard !neutral else { return nil }
        let key = [r.whites, r.blacks, r.highlightRollOff, r.midtoneContrast,
                   r.gradeShadowHue, r.gradeShadowSat, r.gradeMidHue, r.gradeMidSat,
                   r.gradeHighlightHue, r.gradeHighlightSat, r.gradeBalance].map { String(format: "%.2f", $0) }.joined(separator: ",")
            + "|" + [r.curve, r.curveRed, r.curveGreen, r.curveBlue].map { $0?.map { String(format: "%.3f", $0) }.joined(separator: ",") ?? "-" }.joined(separator: "/")
            + "|" + [r.hslHue, r.hslSaturation, r.hslLuminance].map { $0.map { String(format: "%.1f", $0) }.joined(separator: ",") }.joined(separator: "/")
            + String(format: "|%d|%.1f|%.1f|%d", r.advanced.curveMode.rawValue, r.advanced.pastelTones,
                     r.advanced.saturatedTones, r.advanced.protectSkin ? 1 : 0)
        if let d = lock.withLock({ cache[key] }) { return d }
        let data = build(r)
        lock.withLock {
            if cache.count > 24 { cache.removeAll() }
            cache[key] = data
        }
        return data
    }

    // Band centres (degrees) of the colour mixer: red, orange, yellow, green, aqua, blue, purple, magenta.
    static let bandCentres: [Double] = [0, 30, 60, 120, 180, 240, 270, 300]

    /// Weights of the 8 bands for a hue (smooth, sum to 1).
    static func bandWeights(_ hue: Double) -> [Double] {
        var w = [Double](repeating: 0, count: 8)
        let h = (hue.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        for k in 0..<8 {
            let a = bandCentres[k], b = k == 7 ? 360 : bandCentres[k + 1]
            if h >= a && h < b {
                var t = (h - a) / (b - a)
                t = t * t * (3 - 2 * t)
                w[k] = 1 - t
                w[(k + 1) % 8] += t
                break
            }
        }
        return w
    }

    private static func build(_ r: EditRecipe) -> Data {
        let n = dimension
        let master = r.curve.map(Curve.init)
        let cr = r.curveRed.map(Curve.init), cg = r.curveGreen.map(Curve.init), cb = r.curveBlue.map(Curve.init)
        // Levels: blacks − crushes (raises the black point), + lifts; whites + brightens, − dims.
        let bp = -r.blacks / 100 * 0.1, wp = 1 - r.whites / 100 * 0.12
        let hue = r.hslHue, sat = r.hslSaturation, lum = r.hslLuminance
        let hasHSL = !hue.isEmpty || !sat.isEmpty || !lum.isEmpty
        // Grading tints (luminance-neutral offsets).
        func tint(_ h: Double, _ s: Double) -> (Double, Double, Double) {
            guard s > 0 else { return (0, 0, 0) }
            let (tr, tg, tb) = hslToRGB(h, 1, 0.5)
            var o = (tr - 0.5, tg - 0.5, tb - 0.5)
            let l = 0.2126 * o.0 + 0.7152 * o.1 + 0.0722 * o.2
            o = (o.0 - l, o.1 - l, o.2 - l)
            let k = s / 100 * 0.3
            return (o.0 * k, o.1 * k, o.2 * k)
        }
        let ts = tint(r.gradeShadowHue, r.gradeShadowSat)
        let tm = tint(r.gradeMidHue, r.gradeMidSat)
        let th = tint(r.gradeHighlightHue, r.gradeHighlightSat)
        let pivot = 0.5 + r.gradeBalance / 100 * 0.25
        let curveMode = r.advanced.curveMode
        let pastel = r.advanced.pastelTones / 100, saturated = r.advanced.saturatedTones / 100
        let hasVibrance = pastel != 0 || saturated != 0, protectSkin = r.advanced.protectSkin

        var values = [Float](repeating: 0, count: n * n * n * 4)
        var i = 0
        for bi in 0..<n {
            for gi in 0..<n {
                for ri in 0..<n {
                    var red = Double(ri) / Double(n - 1), green = Double(gi) / Double(n - 1), blue = Double(bi) / Double(n - 1)
                    if bp != 0 || wp != 1 {
                        red = (red - bp) / (wp - bp); green = (green - bp) / (wp - bp); blue = (blue - bp) / (wp - bp)
                        red = min(max(red, 0), 1); green = min(max(green, 0), 1); blue = min(max(blue, 0), 1)
                    }
                    if r.midtoneContrast != 0 {
                        let mc = r.midtoneContrast / 100 * 0.85
                        func mid(_ x: Double) -> Double {
                            let s = x - 0.5
                            return min(max(x + mc * s * (1 - 4 * s * s), 0), 1)
                        }
                        red = mid(red); green = mid(green); blue = mid(blue)
                    }
                    if r.highlightRollOff > 0 {
                        let ro = r.highlightRollOff / 100 * 0.22
                        func roll(_ x: Double) -> Double {
                            guard x > 0.55 else { return x }
                            let t = (x - 0.55) / 0.45
                            return x - ro * t * t * (1 - 0.35 * t)
                        }
                        red = roll(red); green = roll(green); blue = roll(blue)
                    }
                    if let master {
                        switch curveMode {
                        case .standard:
                            red = master(red); green = master(green); blue = master(blue)
                        case .luminance:
                            // Curve on brightness only: hue and saturation stay put.
                            let l = 0.2126 * red + 0.7152 * green + 0.0722 * blue
                            let k = l > 1e-4 ? master(l) / l : 1
                            red = min(max(red * k, 0), 1); green = min(max(green * k, 0), 1); blue = min(max(blue * k, 0), 1)
                        case .filmLike:
                            // Curve on the largest and smallest channel, middle one in proportion: keeps the hue.
                            let mx = max(red, green, blue), mn = min(red, green, blue)
                            let nmx = master(mx), nmn = master(mn)
                            func mid(_ x: Double) -> Double { mx - mn > 1e-6 ? nmn + (nmx - nmn) * (x - mn) / (mx - mn) : nmx }
                            red = mid(red); green = mid(green); blue = mid(blue)
                        }
                    }
                    if let cr { red = cr(red) }
                    if let cg { green = cg(green) }
                    if let cb { blue = cb(blue) }
                    if hasVibrance {
                        // RawTherapee vibrance: pastel (low-saturation) and saturated tones separately.
                        let (h, s, l) = rgbToHSL(red, green, blue)
                        if s > 0.001 {
                            var k = pastel * pow(1 - s, 2) + saturated * s * s
                            if protectSkin && k > 0 {
                                let skin = h >= 0 && h <= 60 ? 1 - abs(h - 28) / 32 : 0
                                k *= 1 - 0.8 * max(0, skin)
                            }
                            (red, green, blue) = hslToRGB(h, min(max(s * (1 + k), 0), 1), l)
                        }
                    }
                    if hasHSL {
                        var (h, s, l) = rgbToHSL(red, green, blue)
                        if s > 0.001 {
                            let w = bandWeights(h)
                            var dh = 0.0, ds = 0.0, dl = 0.0
                            for k in 0..<8 where w[k] > 0 {
                                if k < hue.count { dh += w[k] * hue[k] }
                                if k < sat.count { ds += w[k] * sat[k] }
                                if k < lum.count { dl += w[k] * lum[k] }
                            }
                            h += dh / 100 * 30
                            s = min(max(s * (1 + ds / 100), 0), 1)
                            // Luminance moves only coloured pixels; greys stay put.
                            l = min(max(l + dl / 100 * 0.25 * min(1, s * 2) * (1 - abs(2 * l - 1)), 0), 1)
                            (red, green, blue) = hslToRGB(h, s, l)
                        }
                    }
                    if r.hasGrading {
                        let l = min(max(0.2126 * red + 0.7152 * green + 0.0722 * blue, 0), 1)
                        let ws = l < pivot ? pow(1 - l / pivot, 1.5) : 0
                        let wh = l > pivot ? pow((l - pivot) / (1 - pivot), 1.5) : 0
                        let wm = max(0, 1 - abs(l - pivot) / max(pivot, 1 - pivot))
                        red += ts.0 * ws + tm.0 * wm + th.0 * wh
                        green += ts.1 * ws + tm.1 * wm + th.1 * wh
                        blue += ts.2 * ws + tm.2 * wm + th.2 * wh
                    }
                    values[i] = Float(min(max(red, 0), 1))
                    values[i + 1] = Float(min(max(green, 0), 1))
                    values[i + 2] = Float(min(max(blue, 0), 1))
                    values[i + 3] = 1
                    i += 4
                }
            }
        }
        return values.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    static func rgbToHSL(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        let mx = max(r, g, b), mn = min(r, g, b)
        let l = (mx + mn) / 2
        let d = mx - mn
        guard d > 1e-6 else { return (0, 0, l) }
        let s = l > 0.5 ? d / (2 - mx - mn) : d / (mx + mn)
        var h: Double
        if mx == r { h = (g - b) / d + (g < b ? 6 : 0) } else if mx == g { h = (b - r) / d + 2 } else { h = (r - g) / d + 4 }
        h *= 60
        return (h, s, l)
    }

    static func hslToRGB(_ h: Double, _ s: Double, _ l: Double) -> (Double, Double, Double) {
        guard s > 1e-6 else { return (l, l, l) }
        let hh = ((h.truncatingRemainder(dividingBy: 360)) + 360).truncatingRemainder(dividingBy: 360) / 360
        let q = l < 0.5 ? l * (1 + s) : l + s - l * s
        let p = 2 * l - q
        func f(_ t0: Double) -> Double {
            var t = t0
            if t < 0 { t += 1 }
            if t > 1 { t -= 1 }
            if t < 1.0 / 6 { return p + (q - p) * 6 * t }
            if t < 0.5 { return q }
            if t < 2.0 / 3 { return p + (q - p) * (2.0 / 3 - t) * 6 }
            return p
        }
        return (f(hh + 1.0 / 3), f(hh), f(hh - 1.0 / 3))
    }
}
