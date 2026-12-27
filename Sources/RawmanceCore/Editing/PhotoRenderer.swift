import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import UniformTypeIdentifiers
import CoreText

public struct ExportOptions: Sendable, Hashable {
    public enum ColorSpace: String, Sendable, CaseIterable, Codable { case sRGB, displayP3 }
    public enum Format: String, Sendable, CaseIterable, Codable, Identifiable {
        case jpeg, heic, tiff, png
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .jpeg: "JPEG"
            case .heic: "HEIC (smaller files)"
            case .tiff: "TIFF 16-bit (for printing / further editing)"
            case .png: "PNG (lossless)"
            }
        }
        public var fileExtension: String {
            switch self { case .jpeg: "jpg"; case .heic: "heic"; case .tiff: "tif"; case .png: "png" }
        }
        var utType: UTType {
            switch self { case .jpeg: .jpeg; case .heic: .heic; case .tiff: .tiff; case .png: .png }
        }
        public var isLossy: Bool { self == .jpeg || self == .heic }
    }
    public var format: Format = .jpeg
    /// Quality 0…1 (JPEG / HEIC).
    public var quality: Double = 0.9
    /// Long edge in pixels; 0 = full resolution.
    public var longEdge: Int = 0
    public var colorSpace: ColorSpace = .sRGB
    public var keepMetadata = true
    /// Watermark: text and/or a logo image (PNG with transparency works best).
    public var watermarkText = ""
    public var watermarkImagePath = ""
    public var watermarkPosition: WatermarkPosition = .bottomRight
    /// 0…1
    public var watermarkOpacity = 0.7
    /// Text height (logo: a fifth of its width) as % of the long edge. 1…10
    public var watermarkSize = 2.5
    public init() {}

    public enum WatermarkPosition: String, Sendable, CaseIterable, Codable, Identifiable {
        case bottomRight, bottomLeft, bottomCenter, topRight, topLeft, center
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .bottomRight: "Bottom right"
            case .bottomLeft: "Bottom left"
            case .bottomCenter: "Bottom centre"
            case .topRight: "Top right"
            case .topLeft: "Top left"
            case .center: "Centre"
            }
        }
    }

    public var hasWatermark: Bool { !watermarkText.isEmpty || !watermarkImagePath.isEmpty }

    /// Stable description of everything that changes the output file.
    public var signature: String {
        var s = "\(format.rawValue)-\(Int((quality * 100).rounded()))-\(longEdge)-\(colorSpace.rawValue)-\(keepMetadata ? 1 : 0)"
        if hasWatermark {
            s += "-wm:\(watermarkText)|\(watermarkImagePath)|\(watermarkPosition.rawValue)|\(watermarkOpacity)|\(watermarkSize)"
        }
        return s
    }
}

/// Ready-made export settings for common destinations.
public enum ExportPreset: String, Sendable, CaseIterable, Identifiable {
    case custom, instagram, web, email, print, archive
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .custom: "Custom (Settings)"
        case .instagram: "Instagram · 1350 px JPEG"
        case .web: "Web · 2048 px JPEG"
        case .email: "Email · 1600 px JPEG"
        case .print: "Print · full-size TIFF 16-bit"
        case .archive: "Archive · full-size HEIC P3"
        }
    }
    /// The preset's options; `custom` returns `base` unchanged. Metadata follows `base`.
    public func options(base: ExportOptions) -> ExportOptions {
        var o = base
        switch self {
        case .custom: return base
        case .instagram: o.format = .jpeg; o.quality = 0.9; o.longEdge = 1350; o.colorSpace = .sRGB
        case .web: o.format = .jpeg; o.quality = 0.85; o.longEdge = 2048; o.colorSpace = .sRGB
        case .email: o.format = .jpeg; o.quality = 0.8; o.longEdge = 1600; o.colorSpace = .sRGB
        case .print: o.format = .tiff; o.longEdge = 0; o.colorSpace = .displayP3
        case .archive: o.format = .heic; o.quality = 0.9; o.longEdge = 0; o.colorSpace = .displayP3
        }
        return o
    }
}

/// Renders a photo with an `EditRecipe`: RAW files are developed with Core Image's RAW engine
/// (the one Photos/Preview use), other formats are loaded directly. Originals are never modified.
/// Tints the chosen region in previews so the user can see what a mask selects (never exported).
public enum MaskOverlay: Sendable, Equatable {
    case subject, background, radial
    /// A selective-editing spot, by id.
    case spot(UUID)
    var isSpot: Bool { if case .spot = self { true } else { false } }
}

public final class PhotoRenderer: @unchecked Sendable {
    public static let shared = PhotoRenderer()
    let context = CIContext(options: [.cacheIntermediates: false, .name: "Rawmance.render"])

    public static func isRAW(_ url: URL) -> Bool { FileScanner.rawExtensions.contains(url.pathExtension.lowercased()) }

    // MARK: - Public API

    /// Renders the edit. `maxPixel` limits the long edge (nil = full size). When `targetBrightness`
    /// is given (and the recipe has auto exposure on), exposure is first normalised on a tiny draft
    /// render so every photo — and every photo of a group sharing one recipe — lands at a consistent
    /// brightness. The recipe's own exposure bias and look are applied on top of that, so they are
    /// not cancelled out by the normalisation.
    /// Returns the image and the automatic exposure correction that was applied.
    public func render(url: URL, recipe: EditRecipe, maxPixel: Int?, targetBrightness: Double?,
                       overlay: MaskOverlay? = nil) -> (CIImage, Double)? {
        var r = recipe.clamped()
        let wantEV = targetBrightness != nil && r.autoExposure
        let wb = r.style.isMonochrome ? 0 : r.autoWhiteBalance / 100
        let tone = r.autoTone / 100
        var autoEV = 0.0, autoTemp = 0.0, autoTint = 0.0
        // Faces to light individually (spotlit or in shadow). Tiny background faces don't count;
        // rotated or flipped frames are skipped (the boxes are in the unrotated frame).
        let faceBoxes: [CGRect] = (r.advanced.exposeForFaces && r.quarterTurns % 4 == 0
                                   && !r.flipHorizontal && !r.flipVertical)
            ? (MaskMaker.masks(for: url)?.faceRects ?? []).filter { $0.width * $0.height > 0.0015 } : []
        if wantEV || wb > 0 || tone > 0 || !faceBoxes.isEmpty {
            // Measure on a tiny draft render (no look, vignette or crop) and correct in a closed loop:
            // brightness → exposure, near-grey pixels → white balance, percentiles → levels.
            var probe = r
            probe.exposure = 0; probe.lookStrength = 0; probe.vignette = 0; probe.crop = nil
            var toneDone = tone == 0
            /// Measured brightness of the faces on the last probe.
            var faceLevel: Double?
            var wbTrust = 0.0
            let maxPasses = toneDone ? 4 : 5
            for _ in 0..<maxPasses {
                if wb > 0 { probe.temperature = autoTemp; probe.tint = autoTint }
                guard let small = build(url: url, recipe: probe, extraEV: autoEV, maxPixel: 384, draft: true),
                      let cg = context.createCGImage(small, from: small.extent.integral),
                      let s = SceneAnalyzer.stats(of: cg, size: 192) else { break }
                if !toneDone {
                    // Levels and shadows first, so exposure (next rounds) compensates for them.
                    // Black point to ~1.5 % (less in dark scenes, where crushing loses the mood and
                    // detail), white point to ~97 % (never into clipping), deep shadows opened.
                    toneDone = true
                    let before = (r.blacks, r.whites, r.shadows)
                    let darkScale = min(1, max(0.2, s.p50 / 0.25))
                    if s.p01 > 0.03 { r.blacks -= min(45, (s.p01 - 0.015) / 0.1 * 100) * tone * darkScale }
                    if s.p99 < 0.94, s.clipHigh < 0.01 { r.whites += min(45, (1 - s.p99 / 0.97) / 0.12 * 100) * tone }
                    if s.clipLow > 0.015 { r.shadows = max(r.shadows, min(45, 12 + s.clipLow * 300) * tone) }
                    if s.p50 < 0.28 { r.shadows = max(r.shadows, min(40, (0.28 - s.p50) * 120) * tone) }
                    r = r.clamped()
                    probe.blacks = r.blacks; probe.whites = r.whites; probe.shadows = r.shadows
                    if (r.blacks, r.whites, r.shadows) != before { continue }
                }
                if !faceBoxes.isEmpty { faceLevel = Self.faceLuma(cg, faceBoxes) }
                var settled = true
                if wantEV, let target = targetBrightness {
                    let current = max(0.02, 0.5 * s.mean + 0.5 * s.p50)
                    var delta = log2(pow(target, 2.2) / pow(current, 2.2))
                    delta = min(max(delta, -1), 1)
                    if delta > 0, s.clipHigh > 0.03 { delta = min(delta, 0.15) }
                    autoEV = min(max(autoEV + delta, -1.5), 1.5)
                    if abs(delta) >= 0.05 { settled = false }
                }
                if wb > 0, let cast = Self.neutralCast(cg) {
                    wbTrust = cast.trust
                    // log(R/B) of greys → Kelvin (≈0.2 per 1000 K in daylight); green excess → magenta.
                    let dT = min(max(-cast.rb * 4000, -800), 800)
                    let dTint = min(max(cast.g * 110, -12), 12)
                    // Warming is capped lower: blue in shade and under open sky is usually real.
                    autoTemp = min(max(autoTemp + dT, -1500), 800)
                    autoTint = min(max(autoTint + dTint, -30), 30)
                    if abs(dT) > 60 || abs(dTint) > 1.5 { settled = false }
                }
                if settled { break }
            }
            if !wantEV { autoEV = 0 }
            // Faces to a natural brightness on their own (dodge / burn through soft face ovals), so a
            // spotlit face calms down and a face in shadow opens up while the room and the artwork
            // keep their exposure. (The probe has the same exposure as the final render.)
            if let f = faceLevel {
                let d = log2(pow(Self.faceTarget, 2.2) / pow(max(f, 0.02), 2.2))
                r.advanced.faceExposure += min(max(d * 0.8, -0.2), 0.5)
            }
            if wb > 0 { r.temperature += autoTemp * wb * wbTrust; r.tint += autoTint * wb * wbTrust }
            r = r.clamped()
        }
        guard let image = build(url: url, recipe: r, extraEV: autoEV, maxPixel: maxPixel, draft: false,
                                overlay: overlay) else { return nil }
        return (image, autoEV)
    }

    /// Gamma-encoded brightness skin is exposed to with "Expose for faces".
    static let faceTarget = 0.5

    /// Median brightness (gamma encoded) of the faces' centres (cheeks, nose, forehead), weighted by
    /// face size. Boxes are normalised with a top-left origin. nil if no face could be measured.
    static func faceLuma(_ image: CGImage, _ boxes: [CGRect]) -> Double? {
        let w = 256, h = max(1, Int(Double(256) * Double(image.height) / Double(max(image.width, 1))))
        guard let px = MaskMaker.pixels(image, w, h) else { return nil }
        var sum = 0.0, weight = 0.0
        for b in boxes {
            let x0 = Int((b.minX + b.width * 0.25) * Double(w)), x1 = Int((b.minX + b.width * 0.75) * Double(w))
            let y0 = Int((b.minY + b.height * 0.3) * Double(h)), y1 = Int((b.minY + b.height * 0.85) * Double(h))
            var lumas: [Double] = []
            for y in max(0, y0)..<min(h, max(y0 + 1, y1)) {
                for x in max(0, x0)..<min(w, max(x0 + 1, x1)) {
                    let i = (y * w + x) * 4
                    lumas.append((0.299 * Double(px[i]) + 0.587 * Double(px[i + 1]) + 0.114 * Double(px[i + 2])) / 255)
                }
            }
            guard lumas.count >= 4 else { continue }
            lumas.sort()
            let area = b.width * b.height
            sum += lumas[lumas.count / 2] * area; weight += area
        }
        return weight > 0 ? sum / weight : nil
    }

    /// Colour cast of the near-grey pixels (log R/B and log G/√RB, linear light). Falls back to the
    /// whole image at half weight when there are too few greys. nil if nothing usable.
    static func neutralCast(_ image: CGImage) -> (rb: Double, g: Double, trust: Double)? {
        let w = 96, h = max(1, Int(Double(96) * Double(image.height) / Double(max(image.width, 1))))
        guard let px = MaskMaker.pixels(image, w, h) else { return nil }
        var nr = 0.0, ng = 0.0, nb = 0.0, nw = 0.0
        var ar = 0.0, ag = 0.0, ab = 0.0, aw = 0.0, satSum = 0.0
        for k in 0..<(w * h) {
            let i = k * 4
            let r = Double(px[i]) / 255, g = Double(px[i + 1]) / 255, b = Double(px[i + 2]) / 255
            let l = 0.2126 * r + 0.7152 * g + 0.0722 * b
            let mx = max(r, g, b), mn = min(r, g, b)
            guard l > 0.08, mx < 0.985 else { continue }
            let sat = (mx - mn) / max(mx, 0.001)
            let lr = pow(r, 2.2), lg = pow(g, 2.2), lb = pow(b, 2.2)
            ar += lr; ag += lg; ab += lb; aw += 1; satSum += sat
            // Pale sky is not grey: skip bright bluish pixels in the upper part of the frame
            // (pixel rows run top to bottom here).
            let upper = k / w < h * 45 / 100
            if upper, b > r, l > 0.45 { continue }
            if l > 0.15, l < 0.93, sat < 0.14 {
                let wt = 1 - sat / 0.14
                nr += lr * wt; ng += lg * wt; nb += lb * wt; nw += wt
            }
        }
        func cast(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double)? {
            guard r > 1e-4, g > 1e-4, b > 1e-4 else { return nil }
            return (log(r / b), log(g / (r * b).squareRoot()))
        }
        // Trust grows with how much of the photo is near-grey; a colourful scene with no greys
        // (a painting, a sunset, a red wall) gets little or no correction.
        let fraction = nw / Double(w * h)
        if fraction > 0.02, let c = cast(nr, ng, nb) {
            return (c.0, c.1, min(1, fraction / 0.12))
        }
        // Few greys: only a muted, low-saturation scene's overall average is a usable hint.
        if aw > 0, satSum / aw < 0.2, let c = cast(ar, ag, ab) { return (c.0, c.1, 0.25) }
        return nil
    }

    /// Computes a relative (temperature, tint) shift to neutralise a 5×5 patch around `point`
    /// (normalised 0…1, top-left origin) on `image` (for the White Balance Eyedropper tool).
    public static func eyedropperWhiteBalance(in image: CGImage, point: CGPoint) -> (dTemperature: Double, dTint: Double)? {
        let w = min(image.width, 512), h = max(1, Int(Double(w) * Double(image.height) / Double(max(image.width, 1))))
        guard let px = MaskMaker.pixels(image, w, h) else { return nil }
        let cx = min(max(Int((point.x * Double(w)).rounded()), 0), w - 1)
        let cy = min(max(Int((point.y * Double(h)).rounded()), 0), h - 1)
        var sr = 0.0, sg = 0.0, sb = 0.0, count = 0.0
        for dy in -2...2 {
            let y = cy + dy
            guard y >= 0, y < h else { continue }
            for dx in -2...2 {
                let x = cx + dx
                guard x >= 0, x < w else { continue }
                let i = (y * w + x) * 4
                let r = Double(px[i]) / 255, g = Double(px[i + 1]) / 255, b = Double(px[i + 2]) / 255
                guard max(r, g, b) > 0.03, min(r, g, b) < 0.99 else { continue }
                sr += pow(r, 2.2); sg += pow(g, 2.2); sb += pow(b, 2.2); count += 1
            }
        }
        guard count > 0, sr > 1e-4, sg > 1e-4, sb > 1e-4 else { return nil }
        let rb = log(sr / sb)
        let g = log(sg / (sr * sb).squareRoot())
        let dTemp = min(max(-rb * 3600, -1800), 1800)
        let dTint = min(max(g * 105, -45), 45)
        return (dTemp.rounded(), dTint.rounded())
    }

    /// Rendered edit as a CGImage (for on-screen previews).
    public func previewImage(url: URL, recipe: EditRecipe, maxPixel: Int, targetBrightness: Double?,
                             overlay: MaskOverlay? = nil) -> CGImage? {
        guard let (img, _) = render(url: url, recipe: recipe, maxPixel: maxPixel, targetBrightness: targetBrightness,
                                    overlay: overlay) else { return nil }
        let scaled = Self.fit(img, longEdge: maxPixel)
        return context.createCGImage(scaled, from: scaled.extent.integral, format: .RGBA8,
                                     colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }

    /// Small previews of the photo in every look (the rest of the edit applied), for a look strip.
    public func lookPreviews(url: URL, recipe: EditRecipe, maxPixel: Int, targetBrightness: Double?) -> [(EditStyle, CGImage)] {
        var base = recipe.clamped()
        base.lookStrength = 0; base.grain = 0; base.crop = nil
        guard let (img, _) = render(url: url, recipe: base, maxPixel: maxPixel, targetBrightness: targetBrightness) else { return [] }
        let space = CGColorSpace(name: CGColorSpace.sRGB)
        // Render the edit to pixels once. A CIImage is only a recipe: without this, every look's
        // thumbnail re-ran the whole pipeline (RAW decode, probes, masks), 123 times over.
        let fitted = Self.fit(img, longEdge: maxPixel)
        guard let baked = context.createCGImage(fitted, from: fitted.extent.integral, format: .RGBA8, colorSpace: space)
        else { return [] }
        let small = CIImage(cgImage: baked)
        return EditStyle.allCases.compactMap { style in
            var out = small
            if let cube = LookTable.cube(for: style, strength: 1, dimension: LookTable.previewDimension) {
                let f = CIFilter.colorCubeWithColorSpace()
                f.inputImage = small; f.cubeDimension = Float(LookTable.previewDimension); f.cubeData = cube; f.colorSpace = space
                out = f.outputImage ?? small
            }
            return context.createCGImage(out, from: small.extent.integral, format: .RGBA8, colorSpace: space).map { (style, $0) }
        }
    }

    /// Renders and writes the image to `output` in `options.format` (folders are created; written atomically).
    @discardableResult
    public func export(url: URL, recipe: EditRecipe, to output: URL, options: ExportOptions,
                       targetBrightness: Double?) throws -> Double {
        guard let (img, ev) = render(url: url, recipe: recipe, maxPixel: options.longEdge > 0 ? options.longEdge : nil,
                                     targetBrightness: targetBrightness) else {
            throw RenderError.cannotDecode(url.lastPathComponent)
        }
        var image = options.longEdge > 0 ? Self.fit(img, longEdge: options.longEdge) : img
        if options.hasWatermark { image = Self.watermark(image, options: options) }
        let space = CGColorSpace(name: options.colorSpace == .displayP3 ? CGColorSpace.displayP3 : CGColorSpace.sRGB)!
        let pixelFormat: CIFormat = options.format == .tiff ? .RGBA16 : .RGBA8
        guard let cg = context.createCGImage(image, from: image.extent.integral, format: pixelFormat, colorSpace: space) else {
            throw RenderError.cannotRender(url.lastPathComponent)
        }

        var props: [CFString: Any] = [kCGImagePropertyOrientation: 1]
        if options.format.isLossy { props[kCGImageDestinationLossyCompressionQuality] = options.quality }
        if options.keepMetadata,
           let src = CGImageSourceCreateWithURL(url as CFURL, nil),
           let meta = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            for key in [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary,
                        kCGImagePropertyExifAuxDictionary] {
                if var d = meta[key] as? [CFString: Any] {
                    if key == kCGImagePropertyExifDictionary {
                        d[kCGImagePropertyExifPixelXDimension] = cg.width
                        d[kCGImagePropertyExifPixelYDimension] = cg.height
                    }
                    props[key] = d
                }
            }
            if var tiff = meta[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                tiff[kCGImagePropertyTIFFOrientation] = 1
                tiff[kCGImagePropertyTIFFSoftware] = "Rawmance Auto Edit"
                props[kCGImagePropertyTIFFDictionary] = tiff
            }
        }
        if options.format == .tiff {
            var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
            tiff[kCGImagePropertyTIFFCompression] = 5 // LZW
            props[kCGImagePropertyTIFFDictionary] = tiff
        }

        let fm = FileManager.default
        try fm.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = output.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).\(options.format.fileExtension)")
        guard let dest = CGImageDestinationCreateWithURL(tmp as CFURL, options.format.utType.identifier as CFString, 1, nil) else {
            throw RenderError.cannotWrite(output.path)
        }
        CGImageDestinationAddImage(dest, cg, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            try? fm.removeItem(at: tmp)
            throw RenderError.cannotWrite(output.path)
        }
        if fm.fileExists(atPath: output.path) { try fm.removeItem(at: output) }
        try fm.moveItem(at: tmp, to: output)
        return ev
    }

    public enum RenderError: LocalizedError {
        case cannotDecode(String), cannotRender(String), cannotWrite(String)
        public var errorDescription: String? {
            switch self {
            case .cannotDecode(let f): "Couldn't read \(f)"
            case .cannotRender(let f): "Couldn't render \(f)"
            case .cannotWrite(let f): "Couldn't write \(f)"
            }
        }
    }

    /// Small JPEG of a CGImage (used for AI requests).
    public static func jpegData(_ image: CGImage, quality: Double = 0.8) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    // MARK: - Pipeline

    static func fit(_ image: CIImage, longEdge: Int) -> CIImage {
        let long = max(image.extent.width, image.extent.height)
        guard long > CGFloat(longEdge) else { return image }
        let f = CIFilter.lanczosScaleTransform()
        f.inputImage = image
        f.scale = Float(CGFloat(longEdge) / long)
        f.aspectRatio = 1
        return f.outputImage ?? image
    }

    /// Develops a RAW file with the recipe's exposure, white balance and noise settings.
    func developRAW(url: URL, recipe r: EditRecipe, ev: Double, maxPixel: Int?, draft: Bool) -> CIImage? {
        guard let raw = CIRAWFilter(imageURL: url) else { return nil }
        if let maxPixel {
            let long = max(raw.nativeSize.width, raw.nativeSize.height)
            if long > 0 { raw.scaleFactor = Float(min(1, CGFloat(maxPixel) / long)) }
        }
        raw.isDraftModeEnabled = draft
        raw.exposure = Float(ev)
        raw.neutralTemperature += Float(r.temperature)
        raw.neutralTint += Float(r.tint)
        if raw.isLuminanceNoiseReductionSupported {
            raw.luminanceNoiseReductionAmount = max(raw.luminanceNoiseReductionAmount, Float(r.noiseReduction / 100))
        }
        if raw.isColorNoiseReductionSupported {
            raw.colorNoiseReductionAmount = max(raw.colorNoiseReductionAmount, Float(r.noiseReduction / 100))
        }
        if raw.isLocalToneMapSupported, r.clarity > 0 {
            raw.localToneMapAmount = max(raw.localToneMapAmount, Float(min(1, r.clarity / 100 * 0.8)))
        }
        if #available(macOS 26.0, *), raw.isHighlightRecoverySupported, r.highlights < -10 || r.skyRecovery > 0 {
            raw.isHighlightRecoveryEnabled = true
        }
        Self.applyAdvancedRAW(raw, r.advanced)
        return raw.outputImage
    }

    func build(url: URL, recipe r: EditRecipe, extraEV: Double, maxPixel: Int?, draft: Bool,
               overlay: MaskOverlay? = nil) -> CIImage? {
        var img: CIImage
        /// For RAW sky recovery: a second, darker development whose highlights still hold detail.
        var darker: CIImage?
        if Self.isRAW(url), let out = developRAW(url: url, recipe: r, ev: r.exposure + extraEV, maxPixel: maxPixel, draft: draft) {
            img = out
            if r.skyRecovery > 0 && !draft {
                darker = developRAW(url: url, recipe: r, ev: r.exposure + extraEV - (0.8 + 1.4 * r.skyRecovery / 100),
                                    maxPixel: maxPixel, draft: false)
            }
        } else {
            guard let base = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else { return nil }
            img = maxPixel.map { Self.fit(base, longEdge: $0) } ?? base
            let ev = r.exposure + extraEV
            if abs(ev) > 0.01 {
                let f = CIFilter.exposureAdjust(); f.inputImage = img; f.ev = Float(ev)
                img = f.outputImage ?? img
            }
            if abs(r.temperature) > 1 || abs(r.tint) > 0.5 {
                let f = CIFilter.temperatureAndTint()
                f.inputImage = img
                f.neutral = CIVector(x: 6500, y: 0)
                f.targetNeutral = CIVector(x: 6500 - r.temperature, y: -r.tint)
                img = f.outputImage ?? img
            }
            if r.noiseReduction > 0 {
                let f = CIFilter.noiseReduction()
                f.inputImage = img; f.noiseLevel = Float(r.noiseReduction / 100 * 0.04); f.sharpness = 0.4
                img = f.outputImage ?? img
            }
        }
        img = img.transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY))
        img = Self.orient(img, quarterTurns: r.quarterTurns, flipH: r.flipHorizontal, flipV: r.flipVertical)
        darker = darker.map {
            Self.orient($0.transformed(by: CGAffineTransform(translationX: -$0.extent.minX, y: -$0.extent.minY)),
                        quarterTurns: r.quarterTurns, flipH: r.flipHorizontal, flipV: r.flipVertical)
        }
        let extent = img.extent
        let long = Double(max(extent.width, extent.height))
        let visionOverlay = overlay.map { !$0.isSpot } ?? false
        let cachedMasks: PhotoMasks? = (!draft && (r.skyRecovery > 0 || r.hasLocalAdjustments || visionOverlay))
            ? MaskMaker.masks(for: url) : nil
        let adv = r.advanced

        // Advanced: noise, channel mixer, black-and-white (before any tone work).
        img = Self.advancedPre(img, adv, long: long, draft: draft)

        // Highlights (and darkening shadows).
        if r.highlights < 0 || r.shadows < 0 {
            let f = CIFilter.highlightShadowAdjust()
            f.inputImage = img
            f.highlightAmount = Float(1 + min(0, r.highlights) / 100 * 0.75)
            f.shadowAmount = Float(max(min(0, r.shadows) / 100 * 0.9, -1))
            f.radius = Float(long * 0.004)
            img = f.outputImage ?? img
        }
        // Opening shadows: an exposure lift through an edge-aware mask of the dark areas, so local
        // contrast survives (no flat, grey shadows) and bright edges get no halos.
        if r.shadows > 0 {
            let mask = Self.lumaMask(img, long: long, lo: 0.0, hi: 0.2, invert: true)
            let lifted = img.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: r.shadows / 100 * 1.5])
            img = Self.blend(lifted, over: img, mask: mask)
        }

        // Advanced tone: shadows/highlights with tonal width, tone equalizer, dynamic range compression.
        img = Self.advancedTone(img, adv, long: long)

        // Sky & highlight recovery (not on the exposure probe, so the ground's brightness is set
        // without the sky pulling it up).
        if r.skyRecovery > 0 && !draft {
            img = Self.recoverSky(img, darker: darker, amount: r.skyRecovery / 100, long: long,
                                  subject: cachedMasks, recipe: r)
        }

        // Dehaze: + strong large-radius local contrast and colour; − veils the image.
        if r.dehaze > 0 {
            let f = CIFilter.unsharpMask()
            f.inputImage = img; f.radius = Float(long * 0.03); f.intensity = Float(r.dehaze / 100 * 0.6)
            img = f.outputImage ?? img
            let c = CIFilter.colorControls()
            c.inputImage = img; c.saturation = Float(1 + r.dehaze / 100 * 0.25); c.contrast = Float(1 + r.dehaze / 100 * 0.08)
            img = c.outputImage ?? img
        } else if r.dehaze < 0 {
            let haze = CIImage(color: CIColor(red: 0.72, green: 0.74, blue: 0.76)).cropped(to: img.extent)
            let f = CIFilter.dissolveTransition()
            f.inputImage = img; f.targetImage = haze; f.time = Float(-r.dehaze / 100 * 0.3)
            img = f.outputImage ?? img
        }

        // Texture: fine detail (small radius); negative smooths.
        if r.texture > 0 {
            let f = CIFilter.unsharpMask()
            f.inputImage = img; f.radius = Float(max(1, long * 0.0025)); f.intensity = Float(r.texture / 100 * 0.9)
            img = f.outputImage ?? img
        } else if r.texture < 0 {
            let soft = img.clampedToExtent().applyingGaussianBlur(sigma: max(0.8, long * 0.0012)).cropped(to: img.extent)
            let f = CIFilter.dissolveTransition()
            f.inputImage = img; f.targetImage = soft; f.time = Float(-r.texture / 100 * 0.7)
            img = f.outputImage ?? img
        }

        // Clarity: large-radius unsharp mask = local contrast.
        if r.clarity > 0 {
            let f = CIFilter.unsharpMask()
            f.inputImage = img
            f.radius = Float(long * 0.012)
            f.intensity = Float(r.clarity / 100 * 0.45)
            img = f.outputImage ?? img
        }

        // Advanced: local contrast and wavelet levels.
        if !draft { img = Self.advancedDetail(img, adv, long: long) }

        // Vibrance before saturation (protects skin / already-saturated colours).
        if abs(r.vibrance) > 0.5 && !r.style.isMonochrome {
            let f = CIFilter.vibrance(); f.inputImage = img; f.amount = Float(r.vibrance / 100)
            img = f.outputImage ?? img
        }
        do {
            let f = CIFilter.colorControls()
            f.inputImage = img
            f.saturation = Float(1 + r.saturation / 100)
            f.contrast = Float(1 + r.contrast / 100 * 0.3)
            f.brightness = 0
            img = f.outputImage ?? img
        }
        img = Self.advancedSoftLight(img, adv)

        // Whites/blacks, tone curves, colour mixer and colour grading — one 3D LUT.
        if let cube = AdjustTable.cube(for: r) {
            let f = CIFilter.colorCubeWithColorSpace()
            f.inputImage = img
            f.cubeDimension = Float(AdjustTable.dimension)
            f.cubeData = cube
            f.colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
            img = f.outputImage ?? img
        }

        // The look: tone curve, colour grade, monochrome — one 3D LUT, strength baked in.
        if let cube = LookTable.cube(for: r.style, strength: r.lookStrength) {
            let f = CIFilter.colorCubeWithColorSpace()
            f.inputImage = img
            f.cubeDimension = Float(LookTable.dimension)
            f.cubeData = cube
            f.colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
            img = f.outputImage ?? img
        }

        // Creative LUT imported by the user.
        if let name = r.lutName, let (n, cube) = LUTLibrary.cube(named: name, amount: r.lutAmount) {
            let f = CIFilter.colorCubeWithColorSpace()
            f.inputImage = img
            f.cubeDimension = Float(n)
            f.cubeData = cube
            f.colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
            img = f.outputImage ?? img
        }

        // Local adjustments through on-device masks (skipped for the tiny exposure probe).
        if !draft, r.hasLocalAdjustments || visionOverlay {
            img = Self.applyLocal(img, recipe: r, masks: cachedMasks, long: long, overlay: visionOverlay ? overlay : nil)
        }

        // Selective editing spots.
        if !draft, !r.spots.isEmpty {
            let shown: UUID? = if case .spot(let id) = overlay { id } else { nil }
            img = Self.applySpots(img, spots: r.spots, long: long, showMask: shown)
        }

        // Defringe: desaturate high-contrast purple/magenta/cyan chromatic aberration along strong edges.
        if r.defringe > 0 && !draft {
            img = Self.applyDefringe(img, amount: r.defringe, long: long)
        }

        // Sharpening scaled to resolution, so previews and full-size exports look alike: fine detail
        // plus a little edge definition, optionally restricted to edges (masking).
        if r.sharpen > 0 && !draft {
            let f = CIFilter.sharpenLuminance()
            f.inputImage = img
            f.sharpness = Float(r.sharpen / 100 * 0.6)
            f.radius = Float(max(0.8, long / 6000 * 1.6))
            var sharp = f.outputImage ?? img
            let u = CIFilter.unsharpMask()
            u.inputImage = sharp; u.radius = Float(max(1.5, long / 6000 * 4)); u.intensity = Float(r.sharpen / 100 * 0.25)
            sharp = u.outputImage ?? sharp
            img = r.sharpenMasking > 0
                ? Self.blend(sharp, over: img, mask: Self.edgeMask(img, long: long, masking: r.sharpenMasking))
                : sharp
        }
        // Advanced: deconvolution / unsharp mask with halo control, microcontrast.
        if !draft { img = Self.advancedSharpen(img, adv, long: long) }

        if r.vignette > 0 {
            let f = CIFilter.vignetteEffect()
            f.inputImage = img
            f.center = CGPoint(x: extent.midX, y: extent.midY)
            f.radius = Float(hypot(extent.width, extent.height) / 2 * 0.85)
            f.intensity = Float(r.vignette / 100 * 0.7)
            f.falloff = 0.6
            img = f.outputImage ?? img
        }

        img = Self.advancedPerspective(img.cropped(to: extent), adv)

        if abs(r.lensDistortion) >= 0.5 && !draft {
            img = Self.applyLensDistortion(img, amount: r.lensDistortion, extent: extent)
        }

        img = img.cropped(to: extent)

        if abs(r.straighten) >= 0.1 {
            let f = CIFilter.straighten()
            f.inputImage = img
            f.angle = Float(r.straighten * .pi / 180)
            img = (f.outputImage ?? img).cropped(to: extent)
        }

        if let c = r.crop {
            let rect = CGRect(x: c.minX * extent.width, y: (1 - c.maxY) * extent.height,
                              width: c.width * extent.width, height: c.height * extent.height).integral
            img = img.cropped(to: rect)
            img = img.transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
        }

        // Film grain last, scaled to the output size so previews and exports match.
        if r.grain > 0 && !draft {
            img = Self.addGrain(img, amount: r.grain, size: r.grainSize)
        }
        return img
    }

    /// Draws the watermark text / logo onto the image.
    static func watermark(_ image: CIImage, options o: ExportOptions) -> CIImage {
        let extent = image.extent
        let long = max(extent.width, extent.height)
        let margin = long * 0.025
        var marks: [(image: CGImage, isLogo: Bool)] = []
        if !o.watermarkImagePath.isEmpty,
           let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: o.watermarkImagePath) as CFURL, nil),
           let logo = CGImageSourceCreateImageAtIndex(src, 0, nil) {
            marks.append((logo, true))
        }
        if !o.watermarkText.isEmpty, let text = textImage(o.watermarkText, height: long * o.watermarkSize / 100) {
            marks.append((text, false))
        }
        var out = image
        var stackOffset: CGFloat = 0
        for mark in marks {
            var m = CIImage(cgImage: mark.image)
            // Logos: width = 5 × size; text is already the right size.
            if mark.isLogo {
                let w = long * o.watermarkSize / 100 * 5
                let s = w / max(m.extent.width, 1)
                m = m.transformed(by: CGAffineTransform(scaleX: s, y: s))
            }
            m = m.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: o.watermarkOpacity)])
            let w = m.extent.width, h = m.extent.height
            let x: CGFloat, y: CGFloat
            switch o.watermarkPosition {
            case .bottomRight: x = extent.maxX - margin - w; y = extent.minY + margin + stackOffset
            case .bottomLeft: x = extent.minX + margin; y = extent.minY + margin + stackOffset
            case .bottomCenter: x = extent.midX - w / 2; y = extent.minY + margin + stackOffset
            case .topRight: x = extent.maxX - margin - w; y = extent.maxY - margin - h - stackOffset
            case .topLeft: x = extent.minX + margin; y = extent.maxY - margin - h - stackOffset
            case .center: x = extent.midX - w / 2; y = extent.midY - h / 2 - stackOffset
            }
            stackOffset += h + margin * 0.4
            m = m.transformed(by: CGAffineTransform(translationX: x - m.extent.minX, y: y - m.extent.minY))
            out = m.composited(over: out)
        }
        return out.cropped(to: extent)
    }

    /// White text with a soft shadow, as an image.
    static func textImage(_ text: String, height: CGFloat) -> CGImage? {
        let fontSize = max(8, height)
        let font = CTFontCreateWithName("Helvetica Neue Medium" as CFString, fontSize, nil)
        let attr = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 1, green: 1, blue: 1, alpha: 1)])
        let line = CTLineCreateWithAttributedString(attr)
        let bounds = CTLineGetImageBounds(line, nil)
        let pad = fontSize * 0.3
        let w = Int(ceil(bounds.width + pad * 2)), h = Int(ceil(fontSize * 1.3 + pad * 2))
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setShadow(offset: CGSize(width: 0, height: -fontSize * 0.04), blur: fontSize * 0.15,
                      color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.6))
        ctx.textPosition = CGPoint(x: pad - bounds.minX, y: pad + fontSize * 0.25)
        CTLineDraw(line, ctx)
        return ctx.makeImage()
    }

    /// One region's edit (subject or background), applied to the whole image and then blended in
    /// through the region's mask.
    struct RegionEdit {
        var exposure = 0.0, contrast = 0.0, highlights = 0.0, shadows = 0.0, temperature = 0.0, tint = 0.0
        var saturation = 0.0, vibrance = 0.0, clarity = 0.0, texture = 0.0

        static func subject(_ r: EditRecipe) -> RegionEdit {
            RegionEdit(exposure: r.subjectExposure, contrast: r.subjectContrast, highlights: r.subjectHighlights,
                       shadows: r.subjectShadows, temperature: r.subjectTemperature, tint: r.subjectTint,
                       saturation: r.subjectSaturation, vibrance: r.subjectVibrance, clarity: r.subjectClarity,
                       texture: r.subjectTexture)
        }
        static func background(_ r: EditRecipe) -> RegionEdit {
            RegionEdit(exposure: r.backgroundExposure, contrast: r.backgroundContrast, highlights: r.backgroundHighlights,
                       shadows: r.backgroundShadows, temperature: r.backgroundTemperature, tint: r.backgroundTint,
                       saturation: r.backgroundSaturation, vibrance: r.backgroundVibrance, clarity: r.backgroundClarity,
                       texture: r.backgroundTexture)
        }
        var isNeutral: Bool {
            [exposure, contrast, highlights, shadows, temperature, tint, saturation, vibrance, clarity, texture].allSatisfy { $0 == 0 }
        }

        /// Per-pixel weight from luminance (linear): 0 below `lo`, 1 above `hi` (reversed for `darks`),
        /// with a smooth transition and only a hairline blur.
        static func toneWeight(_ img: CIImage, lo: Double, hi: Double, darks: Bool) -> CIImage {
            let k = 1 / (hi - lo)
            let row = CIVector(x: 0.2126 * k, y: 0.7152 * k, z: 0.0722 * k, w: 0)
            var w = img.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": row, "inputGVector": row, "inputBVector": row,
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                "inputBiasVector": CIVector(x: -lo * k, y: -lo * k, z: -lo * k, w: 0)]).applyingFilter("CIColorClamp")
            if darks { w = w.applyingFilter("CIColorInvert") }
            w = w.applyingFilter("CIToneCurve", parameters: [
                "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: 0.25, y: 0.16),
                "inputPoint2": CIVector(x: 0.5, y: 0.5), "inputPoint3": CIVector(x: 0.75, y: 0.84),
                "inputPoint4": CIVector(x: 1, y: 1)])
            return w.clampedToExtent().applyingGaussianBlur(sigma: 1).cropped(to: img.extent)
        }

        /// `img + amount × (img − regionBlur)`: + adds local contrast/detail, − smooths towards the blur.
        /// The blur is normalised by the mask: blur(img·mask) / blur(mask).
        static func regionDetail(_ img: CIImage, mask: CIImage, sigma: Double, amount: Double) -> CIImage {
            let extent = img.extent
            func blur(_ i: CIImage) -> CIImage { i.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: extent) }
            let weighted = img.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: mask])
            let den = blur(mask).applyingFilter("CIColorClamp", parameters: [
                "inputMinComponents": CIVector(x: 0.002, y: 0.002, z: 0.002, w: 1),
                "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1)])
            // CIDivideBlendMode: background ÷ input.
            let base = den.applyingFilter("CIDivideBlendMode", parameters: [kCIInputBackgroundImageKey: blur(weighted)])
            // Core Image is premultiplied: both terms keep alpha 1 (an alpha-0 term would be zeroed),
            // are doubled, added (alpha 2), and the alpha reset divides the 2 back out.
            func scaled(_ i: CIImage, _ k: Double) -> CIImage {
                i.applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: k, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: k, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: k, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
            }
            let sum = scaled(img, 2 * (1 + amount))
                .applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: scaled(base, -2 * amount)])
            return sum.applyingFilter("CIColorMatrix", parameters: [
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
                .cropped(to: extent)
        }

        func apply(_ input: CIImage, mask: CIImage, long: Double) -> CIImage {
            var img = input
            let extent = input.extent
            if exposure != 0 { img = img.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: exposure]) }
            if temperature != 0 || tint != 0 {
                let f = CIFilter.temperatureAndTint()
                f.inputImage = img; f.neutral = CIVector(x: 6500, y: 0)
                f.targetNeutral = CIVector(x: 6500 - temperature, y: -tint)
                img = f.outputImage ?? img
            }
            // Shadows / highlights per pixel, by each pixel's own brightness: a neighbourhood-based
            // filter would see the bright sky next to dark hair and leave a band along the outline.
            if shadows != 0 {
                let w = Self.toneWeight(img, lo: 0.0, hi: 0.25, darks: true)
                let adj = img.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: shadows / 100 * 1.4])
                img = PhotoRenderer.blend(adj, over: img, mask: w)
            }
            if highlights != 0 {
                let w = Self.toneWeight(img, lo: 0.2, hi: 0.85, darks: false)
                let adj = img.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: highlights / 100 * 0.9])
                img = PhotoRenderer.blend(adj, over: img, mask: w)
            }
            // Local contrast from a blur of this region's own pixels only (mask-weighted), so the
            // other side of the outline — e.g. bright sky behind a dark subject — can't bleed in
            // and draw a light or dark rim along the edge.
            if clarity != 0 {
                img = Self.regionDetail(img, mask: mask, sigma: long * 0.006, amount: clarity / 100 * (clarity > 0 ? 0.4 : 0.6))
            }
            if texture != 0 {
                // Gentler than global texture: on dark, lifted subjects it mostly amplifies noise.
                img = Self.regionDetail(img, mask: mask, sigma: max(1, long * 0.0015), amount: texture / 100 * (texture > 0 ? 0.5 : 0.7))
            }
            if vibrance != 0 {
                let f = CIFilter.vibrance(); f.inputImage = img; f.amount = Float(vibrance / 100)
                img = f.outputImage ?? img
            }
            if contrast != 0 || saturation != 0 {
                let f = CIFilter.colorControls()
                f.inputImage = img; f.saturation = Float(1 + saturation / 100); f.contrast = Float(1 + contrast / 100 * 0.3)
                img = f.outputImage ?? img
            }
            return img.cropped(to: extent)
        }
    }

    static func applyLocal(_ input: CIImage, recipe r: EditRecipe, masks: PhotoMasks?, long: Double,
                           overlay: MaskOverlay? = nil) -> CIImage {
        var img = input
        let extent = img.extent
        let feather = long * 0.004
        func adjusted(_ base: CIImage, ev: Double, sat: Double, contrast: Double = 0) -> CIImage {
            var out = base
            if ev != 0 { out = out.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: ev]) }
            if sat != 0 || contrast != 0 {
                out = out.applyingFilter("CIColorControls", parameters: [
                    kCIInputSaturationKey: 1 + sat / 100,
                    kCIInputContrastKey: 1 + contrast / 100 * 0.3,
                ])
            }
            return out
        }
        func blend(_ top: CIImage, _ mask: CIImage) {
            let f = CIFilter.blendWithMask()
            f.inputImage = top; f.backgroundImage = img; f.maskImage = mask
            img = (f.outputImage ?? img).cropped(to: extent)
        }
        let chosen: CGImage? = switch r.subjectMask {
        case 1: masks?.person
        case 2: masks?.subject
        default: masks?.subject ?? masks?.person
        }
        // Edge-aware: the mask follows the subject's real outline in this photo.
        let subject = chosen.map { MaskMaker.ciMask($0, recipe: r, extent: extent, feather: feather, guide: input) }
        let background = subject?.applyingFilter("CIColorInvert")
        if let subject, let background {
            if r.backgroundBlur > 0 {
                let f = CIFilter.maskedVariableBlur()
                f.inputImage = img.clampedToExtent(); f.mask = background
                f.radius = Float(r.backgroundBlur / 100 * long * 0.012)
                img = (f.outputImage ?? img).cropped(to: extent)
            }
            let bg = RegionEdit.background(r)
            if !bg.isNeutral { blend(bg.apply(img, mask: background, long: long), background) }
            let fg = RegionEdit.subject(r)
            if !fg.isNeutral { blend(fg.apply(img, mask: subject, long: long), subject) }
        }
        if r.skyExposure != 0 || r.skySaturation != 0 {
            // Graduated filter from the top edge, fading out at `skyCoverage` and rotated by `skyAngle`; the subject is protected.
            let cov = r.skyCoverage / 100
            let rad = r.skyAngle * .pi / 180
            let midY = extent.maxY - extent.height * cov * 0.725
            let halfSpan = extent.height * cov * 0.275
            let dx = CGFloat(sin(rad)) * halfSpan
            let dy = CGFloat(cos(rad)) * halfSpan
            let g = CIFilter.linearGradient()
            g.point0 = CGPoint(x: extent.midX - dx, y: midY + dy)
            g.point1 = CGPoint(x: extent.midX + dx, y: midY - dy)
            g.color0 = CIColor(red: 1, green: 1, blue: 1)
            g.color1 = CIColor(red: 0, green: 0, blue: 0)
            var mask = g.outputImage!.cropped(to: extent)
            if let subject {
                mask = mask.applyingFilter("CIMultiplyCompositing", parameters: [
                    kCIInputBackgroundImageKey: subject.applyingFilter("CIColorInvert")]).cropped(to: extent)
            }
            blend(adjusted(img, ev: r.skyExposure, sat: r.skySaturation), mask)
        }
        var radialMask: CIImage?
        if r.hasRadialAdjustments || overlay == .radial {
            let cx = extent.minX + CGFloat(r.radialCenterX) * extent.width
            let cy = extent.minY + CGFloat(1 - r.radialCenterY) * extent.height
            let maxR = hypot(extent.width, extent.height) * 0.65 * CGFloat(r.radialRadius)
            let featherFrac = CGFloat(max(0.05, r.radialFeather / 100 * 0.85))
            let r0 = max(1, maxR * (1 - featherFrac))
            let r1 = max(r0 + 2, maxR)
            let rg = CIFilter.radialGradient()
            rg.center = CGPoint(x: cx, y: cy)
            rg.radius0 = Float(r0)
            rg.radius1 = Float(r1)
            if r.radialInvert {
                rg.color0 = CIColor(red: 1, green: 1, blue: 1)
                rg.color1 = CIColor(red: 0, green: 0, blue: 0)
            } else {
                rg.color0 = CIColor(red: 0, green: 0, blue: 0)
                rg.color1 = CIColor(red: 1, green: 1, blue: 1)
            }
            if let m = rg.outputImage?.cropped(to: extent) {
                radialMask = m
                if r.hasRadialAdjustments {
                    blend(adjusted(img, ev: r.radialExposure, sat: r.radialSaturation, contrast: r.radialContrast), m)
                }
            }
        }
        if r.skinSmoothing > 0, let skin = masks?.skin {
            var mask = MaskMaker.ciMask(skin, recipe: r, extent: extent, feather: feather)
            // Strength: scale the mask.
            let k = r.skinSmoothing / 100 * 0.85
            mask = mask.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: k, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: k, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: k, w: 0)])
            let smooth = img.clampedToExtent().applyingGaussianBlur(sigma: max(1, long * 0.0018)).cropped(to: extent)
            // Keep a little of the fine texture so skin doesn't look plastic.
            let f = CIFilter.dissolveTransition()
            f.inputImage = smooth; f.targetImage = img; f.time = 0.25
            blend(f.outputImage ?? smooth, mask)
        }
        // Face brightness (set by hand and/or by "Expose for faces"), through soft face ovals.
        if r.advanced.faceExposure != 0, let faces = masks?.faces {
            let mask = MaskMaker.ciMask(faces, recipe: r, extent: extent, feather: feather)
            blend(img.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: r.advanced.faceExposure]).cropped(to: extent), mask)
        }
        // Portrait light: open shadows on faces, then brighten the eye sockets (top light leaves them dark).
        if r.advanced.faceLight > 0, let faces = masks?.faces {
            // Fill light on faces: lift only their dark tones (the side away from the spotlight),
            // edge-aware so there are no halos, and leave the lit side alone.
            let k = r.advanced.faceLight / 100
            let face = MaskMaker.ciMask(faces, recipe: r, extent: extent, feather: feather)
            let darks = Self.lumaMask(img, long: long, lo: 0.0, hi: 0.09, invert: true)
            let mask = face.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: darks]).cropped(to: extent)
            // Lifted dark skin turns red and shows its noise: calm both on the lifted part.
            let lit = img.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: 1.6 * k])
                .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1 - 0.3 * k])
                .clampedToExtent().applyingGaussianBlur(sigma: max(0.5, long * 0.0006)).cropped(to: extent)
            blend(lit, mask)
        }
        if r.advanced.eyeLight > 0, let eyes = masks?.eyes {
            let k = r.advanced.eyeLight / 100
            let mask = MaskMaker.ciMask(eyes, recipe: r, extent: extent, feather: feather)
            // Lift mostly the dark tones (sockets, iris), keep the whites of the eyes and skin highlights.
            let lit = img.applyingFilter("CIHighlightShadowAdjust", parameters: [
                "inputShadowAmount": 1.0 * k, "inputHighlightAmount": 1.0, kCIInputRadiusKey: max(1, long * 0.002)])
                .applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: 0.45 * k])
                .applyingFilter("CIToneCurve", parameters: [
                    "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: 0.25, y: 0.25),
                    "inputPoint2": CIVector(x: 0.5, y: 0.5), "inputPoint3": CIVector(x: 0.8, y: 0.76),
                    "inputPoint4": CIVector(x: 1, y: 0.95)])
            blend(lit.cropped(to: extent), mask)
        }
        if let overlay {
            // Preview only: red over the selected region (whole image red-free if nothing was found).
            let region: CIImage? = switch overlay {
            case .subject: subject
            case .background: background
            case .radial: radialMask
            case .spot: nil
            }
            if let region {
                let red = CIImage(color: CIColor(red: 1, green: 0.12, blue: 0.18)).cropped(to: extent)
                let f = CIFilter.dissolveTransition()
                f.inputImage = img; f.targetImage = red; f.time = 0.45
                blend(f.outputImage ?? img, region)
            }
        }
        return img
    }

    /// Suppresses purple/magenta/cyan chromatic aberration fringes along high-contrast edges.
    static func applyDefringe(_ img: CIImage, amount: Double, long: Double) -> CIImage {
        let edges = edgeMask(img, long: long, masking: 55)
        let k = amount / 100 * 0.75
        let desat = img.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: max(0.15, 1 - k)])
        return blend(desat, over: img, mask: edges)
    }

    /// Barrel (−) or pincushion (+) lens distortion correction.
    static func applyLensDistortion(_ img: CIImage, amount: Double, extent: CGRect) -> CIImage {
        let f = CIFilter.bumpDistortion()
        f.inputImage = img.clampedToExtent()
        f.center = CGPoint(x: extent.midX, y: extent.midY)
        f.radius = Float(hypot(extent.width, extent.height) * 0.55)
        f.scale = Float(-amount / 100 * 0.35)
        return (f.outputImage ?? img).cropped(to: extent)
    }

    // MARK: - Masks for tone work

    static func blend(_ top: CIImage, over base: CIImage, mask: CIImage) -> CIImage {
        let f = CIFilter.blendWithMask()
        f.inputImage = top; f.backgroundImage = base; f.maskImage = mask
        return (f.outputImage ?? base).cropped(to: base.extent)
    }

    /// Smooth, edge-aware luminance mask (white = selected): luminance (linear) mapped from `lo`…`hi`
    /// to 0…1 (inverted for shadows), computed small and upsampled guided by the photo so the mask
    /// follows real edges (a horizon, a roofline) instead of bleeding across them.
    static func lumaMask(_ img: CIImage, long: Double, lo: Double, hi: Double, invert: Bool) -> CIImage {
        let extent = img.extent
        let scale = min(1, 400 / max(long, 1))
        var small = img.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let smallExtent = small.extent
        let k = 1 / max(hi - lo, 0.01)
        let row = CIVector(x: 0.2126 * k, y: 0.7152 * k, z: 0.0722 * k, w: 0)
        small = small.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": row, "inputGVector": row, "inputBVector": row,
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: -lo * k, y: -lo * k, z: -lo * k, w: 0)])
            .applyingFilter("CIColorClamp")
        if invert { small = small.applyingFilter("CIColorInvert") }
        // Smoothstep for a soft transition.
        small = small.applyingFilter("CIToneCurve", parameters: [
            "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: 0.25, y: 0.16),
            "inputPoint2": CIVector(x: 0.5, y: 0.5), "inputPoint3": CIVector(x: 0.75, y: 0.84),
            "inputPoint4": CIVector(x: 1, y: 1)])
        small = small.clampedToExtent().applyingGaussianBlur(sigma: 1.5).cropped(to: smallExtent)
        let up = CIFilter.edgePreserveUpsample()
        up.inputImage = img; up.smallImage = small; up.spatialSigma = 3; up.lumaSigma = 0.12
        let fallback = small.transformed(by: CGAffineTransform(scaleX: 1 / scale, y: 1 / scale))
        return (up.outputImage ?? fallback).cropped(to: extent)
    }

    /// Edges only (white), for sharpen masking: higher `masking` keeps only stronger edges.
    static func edgeMask(_ img: CIImage, long: Double, masking: Double) -> CIImage {
        let extent = img.extent
        let scale = min(1, 1600 / max(long, 1))
        var e = img.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let smallExtent = e.extent
        e = e.applyingFilter("CIEdges", parameters: [kCIInputIntensityKey: 3])
        let t = masking / 100 * 0.35, k = 1 / max(0.12, 0.45 - t)
        let row = CIVector(x: 0.2126 * k, y: 0.7152 * k, z: 0.0722 * k, w: 0)
        e = e.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": row, "inputGVector": row, "inputBVector": row,
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: -t * k, y: -t * k, z: -t * k, w: 0)])
            .applyingFilter("CIColorClamp")
        e = e.clampedToExtent().applyingGaussianBlur(sigma: 1.2).cropped(to: smallExtent)
        return e.transformed(by: CGAffineTransform(scaleX: extent.width / smallExtent.width,
                                                   y: extent.height / smallExtent.height)).cropped(to: extent)
    }

    /// Brings back bright skies and clouds (for RAW files from a second, darker development of the
    /// sensor data): inside an edge-aware mask of bright areas in the upper
    /// part of the frame (people/subject excluded), lowers exposure, compresses the brightest tones,
    /// adds cloud structure (two radii of local contrast) and a little colour. The ground — darker,
    /// lower, outside the mask — keeps its light.
    static func recoverSky(_ input: CIImage, darker: CIImage?, amount k: Double, long: Double, subject masks: PhotoMasks?,
                           recipe r: EditRecipe) -> CIImage {
        let extent = input.extent
        var mask = lumaMask(input, long: long, lo: 0.3, hi: 0.8, invert: false)
        // Upper-frame prior: full strength in the top 35 %, fading out by 80 % down.
        let g = CIFilter.linearGradient()
        g.point0 = CGPoint(x: extent.midX, y: extent.maxY - extent.height * 0.35)
        g.point1 = CGPoint(x: extent.midX, y: extent.maxY - extent.height * 0.8)
        g.color0 = CIColor(red: 1, green: 1, blue: 1); g.color1 = CIColor(red: 0, green: 0, blue: 0)
        if let grad = g.outputImage?.cropped(to: extent) {
            mask = mask.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: grad]).cropped(to: extent)
        }
        if let m = masks?.person ?? masks?.subject {
            let keep = MaskMaker.ciMask(m, recipe: r, extent: extent, feather: long * 0.006, guide: input)
                .applyingFilter("CIColorInvert")
            mask = mask.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: keep]).cropped(to: extent)
        }
        // RAW: the darker development holds real cloud detail; other files can only be pulled down.
        var sky = darker.map { $0.cropped(to: extent) }
            ?? input.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: -0.75 * k])
        // Roll off the top end so near-white cloud tops separate instead of sitting flat.
        sky = sky.applyingFilter("CIToneCurve", parameters: [
            "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: 0.25, y: 0.25),
            "inputPoint2": CIVector(x: 0.5, y: 0.5 - 0.03 * k), "inputPoint3": CIVector(x: 0.75, y: 0.72 - 0.06 * k),
            "inputPoint4": CIVector(x: 1, y: 1 - 0.08 * k)])
        let fine = CIFilter.unsharpMask()
        fine.inputImage = sky; fine.radius = Float(long * 0.005); fine.intensity = Float(0.8 * k)
        sky = fine.outputImage ?? sky
        let broad = CIFilter.unsharpMask()
        broad.inputImage = sky; broad.radius = Float(long * 0.025); broad.intensity = Float(0.35 * k)
        sky = broad.outputImage ?? sky
        sky = sky.applyingFilter("CIColorControls", parameters: [
            kCIInputSaturationKey: 1 + 0.25 * k, kCIInputContrastKey: 1 + 0.06 * k])
        return blend(sky.cropped(to: extent), over: input, mask: mask)
    }

    static func addGrain(_ image: CIImage, amount: Double, size: Double) -> CIImage {
        let extent = image.extent
        let long = max(extent.width, extent.height)
        // Grain scale relative to a 3000 px image; larger "size" = coarser grain.
        let scale = max(0.5, long / 3000 * (0.6 + size / 100 * 2.4))
        var noise = CIFilter.randomGenerator().outputImage!
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 0.33, y: 0.33, z: 0.33, w: 0), "inputGVector": CIVector(x: 0.33, y: 0.33, z: 0.33, w: 0),
                "inputBVector": CIVector(x: 0.33, y: 0.33, z: 0.33, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        if scale > 1 { noise = noise.applyingGaussianBlur(sigma: scale * 0.35) }
        noise = noise.cropped(to: extent)
        // Overlay blend around mid-grey, faded by amount.
        let strength = amount / 100 * 0.35
        let grey = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: extent)
        let mixed = CIFilter.dissolveTransition()
        mixed.inputImage = grey; mixed.targetImage = noise; mixed.time = Float(strength)
        let f = CIFilter.overlayBlendMode()
        f.inputImage = mixed.outputImage; f.backgroundImage = image
        return (f.outputImage ?? image).cropped(to: extent)
    }

    /// Exact quarter-turn rotation (clockwise) and flips, moved back to the origin.
    static func orient(_ image: CIImage, quarterTurns: Int, flipH: Bool, flipV: Bool) -> CIImage {
        var img = image
        let turns = ((quarterTurns % 4) + 4) % 4
        if turns != 0 {
            let t: CGAffineTransform = switch turns {
            case 1: CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 0)
            case 2: CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 0, ty: 0)
            default: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 0, ty: 0)
            }
            img = img.transformed(by: t)
        }
        if flipH { img = img.transformed(by: CGAffineTransform(scaleX: -1, y: 1)) }
        if flipV { img = img.transformed(by: CGAffineTransform(scaleX: 1, y: -1)) }
        let e = img.extent
        return img.transformed(by: CGAffineTransform(translationX: -e.minX.rounded(), y: -e.minY.rounded()))
    }
}
