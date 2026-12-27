import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins
import Vision

/// On-device masks for local adjustments, computed once per photo from its preview (so they don't
/// depend on the edit) and cached in memory: the main subject, people and skin.
/// Masks are grayscale images (white = selected) in the photo's display orientation.
public struct PhotoMasks: @unchecked Sendable {
    public var subject: CGImage?
    public var person: CGImage?
    public var skin: CGImage?
    /// Soft blobs over each eye socket (eye up to the brow), from face landmarks.
    public var eyes: CGImage?
    /// Soft ovals over each face.
    public var faces: CGImage?
    /// Face boxes, normalised with a top-left origin (for metering).
    public var faceRects: [CGRect] = []
}

public enum MaskMaker {
    static let size = 1024
    static let maxCacheEntries = 16
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: PhotoMasks] = [:]
    nonisolated(unsafe) private static var order: [String] = []
    static let context = CIContext(options: [.cacheIntermediates: false, .name: "Rawmance.masks"])

    /// Clears the in-memory mask cache.
    public static func clear() {
        lock.withLock {
            cache.removeAll()
            order.removeAll()
        }
    }

    /// Masks for `url` (computed on first use, then cached by path + modification date for this session).
    public static func masks(for url: URL) -> PhotoMasks? {
        let mod = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?.timeIntervalSince1970 ?? 0
        let key = "\(url.path)#\(Int(mod))"
        if let m = lock.withLock({ () -> PhotoMasks? in
            guard let hit = cache[key] else { return nil }
            if let idx = order.firstIndex(of: key) {
                order.remove(at: idx)
                order.append(key)
            }
            return hit
        }) { return m }
        guard let image = ImageLoader.thumbnail(url: url, maxPixel: size) else { return nil }
        var m = PhotoMasks()
        m.subject = subjectMask(image)
        m.person = personMask(image)
        m.skin = skinMask(image, person: m.person)
        (m.eyes, m.faces, m.faceRects) = faceMasks(image)
        lock.withLock {
            cache[key] = m
            order.removeAll { $0 == key }
            order.append(key)
            while order.count > maxCacheEntries {
                cache.removeValue(forKey: order.removeFirst())
            }
        }
        return m
    }

    static func subjectMask(_ image: CGImage) -> CGImage? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image)
        guard (try? handler.perform([request])) != nil, let result = request.results?.first,
              let buffer = try? result.generateScaledMaskForImage(forInstances: result.allInstances, from: handler) else { return nil }
        return gray(CIImage(cvPixelBuffer: buffer))
    }

    static func personMask(_ image: CGImage) -> CGImage? {
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .accurate
        let handler = VNImageRequestHandler(cgImage: image)
        guard (try? handler.perform([request])) != nil, let buffer = request.results?.first?.pixelBuffer else { return nil }
        // Person masks come back at their own resolution; stretch to the photo.
        var mask = CIImage(cvPixelBuffer: buffer)
        mask = mask.transformed(by: CGAffineTransform(scaleX: CGFloat(image.width) / mask.extent.width,
                                                      y: CGFloat(image.height) / mask.extent.height))
        guard let g = gray(mask) else { return nil }
        // An empty mask (no people) is not useful.
        return hasCoverage(g) ? g : nil
    }

    /// Skin: skin-tone pixels inside people.
    static func skinMask(_ image: CGImage, person: CGImage?) -> CGImage? {
        guard let person else { return nil }
        let w = 512, h = max(1, Int(Double(512) * Double(image.height) / Double(max(image.width, 1))))
        guard let px = pixels(image, w, h), let pm = pixels(person, w, h) else { return nil }
        var out = [UInt8](repeating: 0, count: w * h)
        for k in 0..<(w * h) {
            let i = k * 4
            let p = Double(pm[i]) / 255
            guard p > 0.2 else { continue }
            let r = Double(px[i]) / 255, g = Double(px[i + 1]) / 255, b = Double(px[i + 2]) / 255
            // YCbCr skin range (works across skin tones).
            let y = 0.299 * r + 0.587 * g + 0.114 * b
            let cb = 0.5 - 0.168736 * r - 0.331264 * g + 0.5 * b
            let cr = 0.5 + 0.5 * r - 0.418688 * g - 0.081312 * b
            if y > 0.12 && cb > 0.30 && cb < 0.52 && cr > 0.52 && cr < 0.70 { out[k] = UInt8(p * 255) }
        }
        return grayImage(out, w, h).flatMap { blurred($0, radius: 2) }
    }

    /// Eye-socket and face masks from Vision face landmarks (nil when there are no faces).
    static func faceMasks(_ image: CGImage) -> (eyes: CGImage?, faces: CGImage?, rects: [CGRect]) {
        func detect(_ img: CGImage) -> [VNFaceObservation] {
            let request = VNDetectFaceLandmarksRequest()
            guard (try? VNImageRequestHandler(cgImage: img).perform([request])) != nil else { return [] }
            return request.results ?? []
        }
        var found = detect(image)
        if found.isEmpty {
            // Faces in shadow (side light, dark rooms) are often missed: try again on a brightened copy.
            let lifted = CIImage(cgImage: image).applyingFilter("CIGammaAdjust", parameters: ["inputPower": 0.55])
            if let cg = MaskMaker.context.createCGImage(lifted, from: lifted.extent) { found = detect(cg) }
        }
        guard !found.isEmpty else { return (nil, nil, []) }
        let w = image.width, h = image.height
        let size = CGSize(width: w, height: h)
        func context() -> CGContext? {
            let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            c?.setFillColor(gray: 0, alpha: 1); c?.fill(CGRect(origin: .zero, size: size))
            c?.setBlendMode(.lighten)
            return c
        }
        guard let eyeCtx = context(), let faceCtx = context(),
              let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceGray(),
                                        colors: [CGColor(gray: 1, alpha: 1), CGColor(gray: 1, alpha: 1), CGColor(gray: 0, alpha: 1)] as CFArray,
                                        locations: [0, 0.45, 1]) else { return (nil, nil, []) }
        // A soft ellipse: white core, fading out to the edge.
        func blob(_ c: CGContext, centre: CGPoint, rx: CGFloat, ry: CGFloat, angle: CGFloat = 0) {
            guard rx > 0.5, ry > 0.5 else { return }
            c.saveGState()
            c.translateBy(x: centre.x, y: centre.y); c.rotate(by: angle); c.scaleBy(x: rx, y: ry)
            c.drawRadialGradient(gradient, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 1, options: [])
            c.restoreGState()
        }
        func centroid(_ p: [CGPoint]) -> CGPoint {
            CGPoint(x: p.map(\.x).reduce(0, +) / CGFloat(p.count), y: p.map(\.y).reduce(0, +) / CGFloat(p.count))
        }
        var anyEye = false
        let rects = found.map { CGRect(x: $0.boundingBox.minX, y: 1 - $0.boundingBox.maxY,
                                       width: $0.boundingBox.width, height: $0.boundingBox.height) }
        for face in found {
            // Vision boxes and landmark points have a bottom-left origin, like this context.
            let box = VNImageRectForNormalizedRect(face.boundingBox, w, h)
            guard box.width >= 12 else { continue }
            let roll = CGFloat(face.roll?.doubleValue ?? 0)
            blob(faceCtx, centre: CGPoint(x: box.midX, y: box.midY - box.height * 0.05),
                 rx: box.width * 0.62, ry: box.height * 0.72, angle: roll)
            guard let lm = face.landmarks else { continue }
            for (eye, brow) in [(lm.leftEye, lm.leftEyebrow), (lm.rightEye, lm.rightEyebrow)] {
                guard let eye, eye.pointCount >= 3 else { continue }
                let pts = eye.pointsInImage(imageSize: size)
                let c = centroid(pts)
                let eyeW = max(pts.map(\.x).max()! - pts.map(\.x).min()!, box.width * 0.18)
                // Socket: from just below the eye up to the brow.
                var top = c.y + eyeW * 0.45
                if let brow, brow.pointCount >= 2 { top = max(top, centroid(brow.pointsInImage(imageSize: size)).y) }
                let bottom = c.y - eyeW * 0.4
                let centre = CGPoint(x: c.x, y: (top + bottom) / 2)
                blob(eyeCtx, centre: centre, rx: eyeW * 0.95, ry: max((top - bottom) * 0.75, eyeW * 0.5), angle: roll)
                anyEye = true
            }
        }
        return (anyEye ? eyeCtx.makeImage() : nil, faceCtx.makeImage(), rects)
    }

    // MARK: Helpers

    static func gray(_ image: CIImage) -> CGImage? {
        let mono = image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 1, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 1, y: 0, z: 0, w: 0),
            "inputBVector": CIVector(x: 1, y: 0, z: 0, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
        return context.createCGImage(mono, from: image.extent.integral, format: .RGBA8,
                                     colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }

    static func blurred(_ image: CGImage, radius: Double) -> CGImage? {
        let ci = CIImage(cgImage: image)
        let b = ci.clampedToExtent().applyingGaussianBlur(sigma: radius).cropped(to: ci.extent)
        return context.createCGImage(b, from: ci.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }

    static func pixels(_ image: CGImage, _ w: Int, _ h: Int) -> [UInt8]? {
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let ok = data.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? data : nil
    }

    static func grayImage(_ values: [UInt8], _ w: Int, _ h: Int) -> CGImage? {
        var rgba = [UInt8](repeating: 255, count: w * h * 4)
        for k in 0..<(w * h) { rgba[k * 4] = values[k]; rgba[k * 4 + 1] = values[k]; rgba[k * 4 + 2] = values[k] }
        guard let provider = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    static func hasCoverage(_ image: CGImage) -> Bool {
        guard let px = pixels(image, 64, 64) else { return false }
        var n = 0
        for k in stride(from: 0, to: px.count, by: 4) where px[k] > 128 { n += 1 }
        return n > 20
    }

    /// The mask as a CIImage matching an image of `extent` after the recipe's rotation/flips.
    /// With a `guide` (the photo being edited), the low-resolution mask is upsampled edge-aware so its
    /// border snaps to the real outline in the photo: no glow or dark band around a subject when the
    /// two sides are edited differently. `feather` then only softens by a hair.
    static func ciMask(_ mask: CGImage, recipe r: EditRecipe, extent: CGRect, feather: Double,
                       guide: CIImage? = nil) -> CIImage {
        var m = CIImage(cgImage: mask)
        m = PhotoRenderer.orient(m, quarterTurns: r.quarterTurns, flipH: r.flipHorizontal, flipV: r.flipVertical)
        m = m.transformed(by: CGAffineTransform(translationX: -m.extent.minX, y: -m.extent.minY))
        if let guide, guide.extent.width > m.extent.width * 1.05 {
            // Raw mask values (no colour conversion), sharpened to a near-binary edge: the soft
            // low-res transition would otherwise stay partly transparent inside uniform areas (dark
            // hair) and leave a band; the upsample then places the exact edge from the photo.
            let row = CIVector(x: 2.5, y: 0, z: 0, w: 0)
            let crisp = CIImage(cgImage: mask, options: [.colorSpace: NSNull()])
                .applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": row, "inputGVector": row, "inputBVector": row,
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                    "inputBiasVector": CIVector(x: -0.75, y: -0.75, z: -0.75, w: 0)])
                .applyingFilter("CIColorClamp")
            var o = PhotoRenderer.orient(crisp, quarterTurns: r.quarterTurns, flipH: r.flipHorizontal, flipV: r.flipVertical)
            o = o.transformed(by: CGAffineTransform(translationX: -o.extent.minX, y: -o.extent.minY))
            // The mask must be the smaller image; it is matched to the guide's aspect first.
            let small = o.transformed(by: CGAffineTransform(
                scaleX: 1, y: (m.extent.width * extent.height / max(extent.width, 1)) / max(m.extent.height, 1)))
            let up = CIFilter.edgePreserveUpsample()
            up.inputImage = guide; up.smallImage = small; up.spatialSigma = 2; up.lumaSigma = 0.1
            if let out = up.outputImage {
                var refined = out.cropped(to: extent)
                if feather > 0 { refined = refined.clampedToExtent().applyingGaussianBlur(sigma: min(feather, 1.5)).cropped(to: extent) }
                return refined
            }
        }
        m = m.transformed(by: CGAffineTransform(scaleX: extent.width / max(m.extent.width, 1),
                                                y: extent.height / max(m.extent.height, 1)))
        if feather > 0 { m = m.clampedToExtent().applyingGaussianBlur(sigma: feather).cropped(to: extent) }
        return m.cropped(to: extent)
    }
}
