import Foundation
import CoreGraphics

public enum BlurKind: String, Codable, Sendable, CaseIterable {
    case sharp, motion, defocus, softSubject
    public var title: String {
        switch self {
        case .sharp: "Sharp"
        case .motion: "Motion blur / camera shake"
        case .defocus: "Out of focus"
        case .softSubject: "Missed focus on subject"
        }
    }
}

public enum BlurDetector {
    /// Every image is normalised to this long-side size before scoring so scores are comparable
    /// across cameras and preview sizes.
    public static let analysisSize = 1024
    /// The image is split into grid×grid tiles; the score is the sharpest tile. That way a photo
    /// with a sharp subject and a soft (bokeh) background is not flagged as blurry.
    public static let grid = 4
    /// Bump when the score changes; cached scores from older versions are recomputed.
    public static let version = 2

    /// Sharpness score (variance of the Laplacian of the sharpest tile). Lower = blurrier.
    /// Returns nil if the image can't be decoded.
    public static func sharpness(of url: URL) -> Double? {
        guard let image = ImageLoader.thumbnail(url: url, maxPixel: analysisSize, applyOrientation: true) else {
            return nil
        }
        return sharpness(of: image)
    }

    public static func sharpness(of image: CGImage) -> Double? {
        guard let (pixels, w, h) = grayscalePixels(of: image, maxSide: analysisSize) else { return nil }
        return score(pixels, w, h)
    }

    /// Sharpness inside a normalised region (0…1, top-left origin) of `image`.
    /// Used to verify that the main subject or face is actually in focus (not just the background).
    public static func sharpness(of image: CGImage, in normalizedRect: CGRect) -> Double? {
        let iw = Double(image.width), ih = Double(image.height)
        guard iw > 8, ih > 8 else { return nil }
        let rx = min(max(normalizedRect.minX, 0), 0.95)
        let ry = min(max(normalizedRect.minY, 0), 0.95)
        let rw = min(max(normalizedRect.width, 0.05), 1 - rx)
        let rh = min(max(normalizedRect.height, 0.05), 1 - ry)
        let cropRect = CGRect(x: rx * iw, y: ry * ih, width: rw * iw, height: rh * ih).integral
        guard cropRect.width >= 12, cropRect.height >= 12,
              let cropped = image.cropping(to: cropRect) else { return nil }
        let scale = Double(analysisSize) / Double(max(image.width, image.height))
        let targetLong = max(32, Int((Double(max(cropped.width, cropped.height)) * scale).rounded()))
        guard let (pixels, w, h) = grayscalePixels(of: cropped, maxSide: targetLong) else { return nil }
        return score(pixels, w, h, gridCount: max(1, min(3, targetLong / 96)))
    }

    /// Ratio of directional gradient energy along the dominant axis vs. the orthogonal axis (≥ 1.0).
    /// Camera shake / motion smear blurs edges in one direction while leaving perpendicular gradients
    /// stronger, yielding anisotropy ≥ 1.42; uniform defocus blurs all directions equally (~1.0–1.25).
    public static func motionAnisotropy(of image: CGImage) -> Double {
        guard let (px, w, h) = grayscalePixels(of: image, maxSide: 512), w > 4, h > 4 else { return 1.0 }
        var gxSum = 0.0, gySum = 0.0, gd1Sum = 0.0, gd2Sum = 0.0
        for y in 1..<(h - 1) {
            let r = y * w
            for x in 1..<(w - 1) {
                let i = r + x
                let c = Int(px[i])
                if c >= 250 || c <= 3 { continue }
                let gx = Double(abs(Int(px[i + 1]) - Int(px[i - 1])))
                let gy = Double(abs(Int(px[i + w]) - Int(px[i - w])))
                let gd1 = Double(abs(Int(px[i + w + 1]) - Int(px[i - w - 1]))) * 0.7071
                let gd2 = Double(abs(Int(px[i + w - 1]) - Int(px[i - w + 1]))) * 0.7071
                gxSum += gx * gx
                gySum += gy * gy
                gd1Sum += gd1 * gd1
                gd2Sum += gd2 * gd2
            }
        }
        let rHV = max(gxSum, gySum) / max(min(gxSum, gySum), 1)
        let rDiag = max(gd1Sum, gd2Sum) / max(min(gd1Sum, gd2Sum), 1)
        return max(rHV, rDiag).squareRoot()
    }

    /// Generates a focus-peaking RGBA overlay (cyan/green on sharp edges, transparent elsewhere).
    public static func focusPeakingOverlay(for image: CGImage, maxPixel: Int = 900) -> CGImage? {
        guard let (px, w, h) = grayscalePixels(of: image, maxSide: maxPixel), w > 4, h > 4 else { return nil }
        var out = [UInt8](repeating: 0, count: w * h * 4)
        for y in 1..<(h - 1) {
            let r = y * w
            for x in 1..<(w - 1) {
                let i = r + x
                let c = Int(px[i])
                if c >= 250 || c <= 4 { continue }
                let lap = abs(Int(px[i - 1]) + Int(px[i + 1]) + Int(px[i - w]) + Int(px[i + w]) - 4 * c)
                guard lap >= 18 else { continue }
                let strength = min(1.0, Double(lap - 18) / 45.0)
                let a = UInt8((strength * 235).rounded())
                let o = i * 4
                out[o] = 0
                out[o + 1] = a
                out[o + 2] = UInt8((Double(a) * 0.85).rounded())
                out[o + 3] = a
            }
        }
        guard let provider = CGDataProvider(data: Data(out) as CFData) else { return nil }
        return CGImage(
            width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )
    }

    static func grayscalePixels(of image: CGImage, maxSide: Int) -> ([UInt8], Int, Int)? {
        let longSide = Double(max(image.width, image.height))
        guard longSide > 0 else { return nil }
        let scale = min(1.0, Double(maxSide) / longSide)
        let w = max(3, Int((Double(image.width) * scale).rounded()))
        let h = max(3, Int((Double(image.height) * scale).rounded()))

        var pixels = [UInt8](repeating: 0, count: w * h)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let ctx = CGContext(
                data: buffer.baseAddress, width: w, height: h,
                bitsPerComponent: 8, bytesPerRow: w,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return drawn ? (pixels, w, h) : nil
    }

    /// Variance of the Laplacian of the sharpest tile, made fair to dark photos:
    /// - exposure-normalised: a dark frame is scaled to normal brightness (up to 4×) before
    ///   measuring, because the raw variance falls with the square of brightness;
    /// - the noise that scaling amplifies is estimated (Immerkær) and subtracted, so grain in a dark
    ///   shot doesn't pass for detail;
    /// - clipped light sources (lamps, stage lights, sun glints — hard-edged at any focus) and the
    ///   pixels around them are ignored, and so are near-black pixels, which carry no detail but
    ///   used to dilute the score;
    /// - a tile needs enough real content to count.
    /// For normally exposed photos the gain is 1 and the score is the same as before.
    static func score(_ px: [UInt8], _ w: Int, _ h: Int, gridCount: Int = grid) -> Double {
        let n = w * h
        let g = max(1, gridCount)
        // Exposure: 97th percentile of brightness.
        var hist = [Int](repeating: 0, count: 256)
        for v in px { hist[Int(v)] += 1 }
        var acc = 0, p97 = 255
        for (v, c) in hist.enumerated() { acc += c; if acc >= n * 97 / 100 { p97 = v; break } }
        let gain = min(4, max(1, 170 / Double(max(p97, 1))))

        // Pixels to ignore: clipped (≥ 250), dilated by 2 px.
        var clipped = [Bool](repeating: false, count: n)
        var row = [Bool](repeating: false, count: n)
        for y in 0..<h {
            for x in 0..<w where px[y * w + x] >= 250 {
                for dx in -2...2 { let xx = x + dx; if xx >= 0 && xx < w { row[y * w + xx] = true } }
            }
        }
        for y in 0..<h {
            for x in 0..<w where row[y * w + x] {
                for dy in -2...2 { let yy = y + dy; if yy >= 0 && yy < h { clipped[yy * w + x] = true } }
            }
        }

        // Noise (Immerkær 1996): σ = √(π/2) / (6 (W−2)(H−2)) · Σ |I ∗ N|, N = [1 −2 1; −2 4 −2; 1 −2 1].
        var noiseLapVar = 0.0
        if gain > 1.01, w > 2, h > 2 {
            var total = 0.0
            for y in 1..<(h - 1) {
                for x in 1..<(w - 1) {
                    let i = y * w + x
                    let a = Int(px[i - w - 1]) + Int(px[i - w + 1]) + Int(px[i + w - 1]) + Int(px[i + w + 1])
                    let b = Int(px[i - w]) + Int(px[i + w]) + Int(px[i - 1]) + Int(px[i + 1])
                    total += Double(abs(a - 2 * b + 4 * Int(px[i])))
                }
            }
            let sigma = (Double.pi / 2).squareRoot() * total / (6 * Double((w - 2) * (h - 2)))
            // A 4-neighbour Laplacian turns white noise of variance σ² into 20σ².
            noiseLapVar = 20 * sigma * sigma
        }

        var best = 0.0
        for ty in 0..<g {
            let y0 = max(1, ty * h / g), y1 = min(h - 1, (ty + 1) * h / g)
            for tx in 0..<g {
                let x0 = max(1, tx * w / g), x1 = min(w - 1, (tx + 1) * w / g)
                guard y1 > y0, x1 > x0 else { continue }
                var sum: Int64 = 0, sumSq: Int64 = 0, count = 0
                for y in y0..<y1 {
                    let r = y * w
                    for x in x0..<x1 {
                        let i = r + x
                        if clipped[i] { continue }
                        let c = px[i], l = px[i - 1], rr = px[i + 1], u = px[i - w], d = px[i + w]
                        if max(c, l, rr, u, d) <= 3 { continue } // black: no information
                        let lap = Int64(l) + Int64(rr) + Int64(u) + Int64(d) - 4 * Int64(c)
                        sum += lap; sumSq += lap * lap; count += 1
                    }
                }
                let area = (y1 - y0) * (x1 - x0)
                guard count >= max(16, min(64, area / 4)) else { continue }
                let m = Double(sum) / Double(count)
                let variance = Double(sumSq) / Double(count) - m * m
                // Scale to normal exposure; remove only the noise the scaling added.
                let v = variance * gain * gain - noiseLapVar * (gain * gain - 1)
                best = max(best, v)
            }
        }
        return max(0, best)
    }
}
