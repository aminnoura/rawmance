import Foundation
import CoreGraphics
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import AVFoundation

/// Renders aligned slides and writes them as numbered JPGs and/or an MP4 slideshow.
public enum AlignExporter {
    public struct Item: Sendable {
        public var url: URL
        /// Normalised crop (0…1, top-left origin) in the upright photo.
        public var crop: CGRect
        public var recipe: EditRecipe
        /// Pins a round object (the ball) exactly: it is measured again in the full-size render and
        /// the slide is shifted / scaled so it lands on the spot at exactly the size.
        public var lock: Lock?
        public init(url: URL, crop: CGRect, recipe: EditRecipe, lock: Lock? = nil) {
            self.url = url; self.crop = crop; self.recipe = recipe; self.lock = lock
        }
    }

    public struct Lock: Sendable, Hashable {
        /// Where the object's centre goes in the slide (0…1, top-left origin).
        public var anchor: CGPoint
        /// Its diameter as a share of the slide's width; nil keeps the crop's scale.
        public var diameter: Double?
        /// Leave the slide out when the object can't be measured and pinned in it (a wrong or
        /// hidden object would jump out of place); otherwise the plain crop is used.
        public var required = false
        public init(anchor: CGPoint, diameter: Double?, required: Bool = false) {
            self.anchor = anchor; self.diameter = diameter; self.required = required
        }

        /// The lock for `settings` (diameter fixed in "same ball size" mode).
        public init(settings: AlignSettings) {
            anchor = settings.anchor
            if case .objectMultiple(let k) = settings.sizeMode { diameter = 1 / max(k, 1) } else { diameter = nil }
        }
    }

    public struct Options: Sendable {
        public var width: Int
        public var height: Int
        public var jpeg = true
        public var jpegQuality = 0.92
        /// Written into the folder as "<movieName>.mp4" when set.
        public var movieName: String? = "Aligned slideshow"
        public var secondsPerSlide = 1.5
        public var crossfade = 0.3
        public var fps: Int32 = 30
        public init(width: Int, height: Int) { self.width = width; self.height = height }
    }

    public struct Summary: Sendable {
        public var written = 0
        public var failed: [String] = []
        /// Left out: the object couldn't be pinned exactly (see `Lock.required`).
        public var unpinned: [URL] = []
        public var movie: URL?
    }

    static let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])

    /// The photo's look (edits made in the app, without their crop or rotation), or the original.
    public static func recipe(for url: URL, applyEdits: Bool) -> EditRecipe {
        var r = EditRecipe.original
        if applyEdits, let e = EditCache.shared.entry(for: url)?.exportRecipe {
            r.paste(e, groups: EditGroup.creative)
        }
        return r
    }

    /// Renders one slide at exactly `width` × `height`.
    public static func render(_ item: Item, width: Int, height: Int) -> CGImage? {
        renderSlide(item, width: width, height: height).image
    }

    enum Rendered { case image(CGImage), unpinned, failed
        var image: CGImage? { if case .image(let i) = self { return i } else { return nil } }
    }

    static func renderSlide(_ item: Item, width: Int, height: Int) -> Rendered {
        var recipe = item.recipe
        recipe.crop = nil   // placed below, to the sub-pixel
        let c = item.crop
        // Decode just big enough that the crop has the output's pixels (full size if it can't).
        let needed = max(Double(width) / max(c.width, 0.005), Double(height) / max(c.height, 0.005)) * 1.6
        let native = nativeLongEdge(item.url)
        let maxPixel: Int? = {
            guard let native, needed < Double(native) else { return nil }
            return Int(needed)
        }()
        guard let (full, _) = PhotoRenderer.shared.render(url: item.url, recipe: recipe, maxPixel: maxPixel,
                                                           targetBrightness: nil) else { return .failed }
        let E = full.extent
        guard E.width > 0, E.height > 0 else { return .failed }
        let W = Double(width), H = Double(height)
        // Plain placement: the crop rectangle fills the slide.
        var centre = CGPoint(x: c.midX * E.width, y: c.midY * E.height)            // full px, top-left origin
        var scale = W / (Double(c.width) * E.width)
        var spot = CGPoint(x: W / 2, y: H / 2)
        if let lock = item.lock {
            var pinned = false
            if let m = measure(full, crop: c, lock: lock, slideWidth: W) {
                let s = lock.diameter.map { $0 * W / m.diameter } ?? scale
                let o = CGPoint(x: lock.anchor.x * W, y: lock.anchor.y * H)
                // The slide must stay inside the photo.
                let src = CGRect(x: m.centre.x - o.x / s, y: m.centre.y - o.y / s, width: W / s, height: H / s)
                if src.minX >= -0.5, src.minY >= -0.5, src.maxX <= E.width + 0.5, src.maxY <= E.height + 0.5 {
                    centre = m.centre; scale = s; spot = o; pinned = true
                }
            }
            if !pinned && lock.required { return .unpinned }
        }
        // full (bottom-left origin, extent E) → slide: the centre point lands on the spot.
        let cCI = CGPoint(x: E.minX + centre.x, y: E.maxY - centre.y)
        let oCI = CGPoint(x: spot.x, y: H - spot.y)
        let t = CGAffineTransform(translationX: -cCI.x, y: -cCI.y)
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: oCI.x, y: oCI.y))
        let out = full.clampedToExtent().transformed(by: t).cropped(to: CGRect(x: 0, y: 0, width: W, height: H))
        guard let img = context.createCGImage(out, from: CGRect(x: 0, y: 0, width: W, height: H),
                                              format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        else { return .failed }
        return .image(img)
    }

    /// Measures the round object where `crop` and `lock` expect it, in the full render `full`:
    /// centre (pixels, top-left origin) and diameter in pixels. nil when it isn't clearly there.
    static func measure(_ full: CIImage, crop c: CGRect, lock: Lock, slideWidth W: Double)
        -> (centre: CGPoint, diameter: Double)? {
        let E = full.extent
        let p = CGPoint(x: (c.minX + lock.anchor.x * c.width) * E.width, y: (c.minY + lock.anchor.y * c.height) * E.height)
        // Expected size: from the lock, else the crop's own scale can't tell, so use 1/8 of it.
        let d = (lock.diameter ?? 0.125) * Double(c.width) * E.width
        guard d >= 4 else { return nil }
        // A patch around it, rendered so the object is about 200 px across.
        let q = min(2, 200 / d)
        let half = 1.9 * d
        let patch = CGRect(x: p.x - half, y: p.y - half, width: 2 * half, height: 2 * half)
            .intersection(CGRect(x: 0, y: 0, width: E.width, height: E.height))
        guard patch.width > 8, patch.height > 8 else { return nil }
        // patch (top-left px of full) → CI rect, scaled by q.
        let ciRect = CGRect(x: E.minX + patch.minX, y: E.maxY - patch.maxY, width: patch.width, height: patch.height)
        let scaled = full.cropped(to: ciRect)
            .transformed(by: CGAffineTransform(translationX: -ciRect.minX, y: -ciRect.minY).scaledBy(x: 1, y: 1))
            .transformed(by: CGAffineTransform(scaleX: q, y: q))
        let pw = Int((patch.width * q).rounded()), ph = Int((patch.height * q).rounded())
        guard pw > 8, ph > 8, let img = context.createCGImage(scaled, from: CGRect(x: 0, y: 0, width: pw, height: ph),
                                                               format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        else { return nil }
        let pwD = Double(pw), phD = Double(ph)
        let near = CGRect(x: (p.x - patch.minX) * q / pwD - d * q / 2 / pwD, y: (p.y - patch.minY) * q / phD - d * q / 2 / phD,
                          width: d * q / pwD, height: d * q / phD)
        guard let fit = RoundFit.fit(img, near: near, sizeRange: 0.6...1.7, shift: 0.5, preferLarger: false),
              fit.score >= 0.45 else { return nil }
        let centre = CGPoint(x: patch.minX + Double(fit.box.midX) * pwD / q, y: patch.minY + Double(fit.box.midY) * phD / q)
        let diameter = Double(fit.box.width) * pwD / q
        // Only a correction of the found position: never jump to something else.
        guard diameter / d >= 0.55, diameter / d <= 1.8, hypot(centre.x - p.x, centre.y - p.y) <= 0.6 * d else { return nil }
        return (centre, diameter)
    }

    static func nativeLongEdge(_ url: URL) -> Int? { ImageLoader.nativeLongEdge(url) }

    /// "001_IMG_1234.jpg"
    public static func fileName(index: Int, of total: Int, url: URL) -> String {
        let digits = max(3, String(total).count)
        let n = String(repeating: "0", count: max(0, digits - String(index + 1).count)) + String(index + 1)
        return "\(n)_\(url.deletingPathExtension().lastPathComponent).jpg"
    }

    /// Renders `items` in order (a few at a time) and writes them into `folder`. `progress` gets
    /// (done, total). Cancel the surrounding task to stop; files written so far are kept.
    public static func export(_ items: [Item], to folder: URL, options o: Options, parallel: Int = 3,
                              progress: @escaping @Sendable (Int, Int) -> Void) async throws -> Summary {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var summary = Summary()
        var movie: MovieWriter?
        if let name = o.movieName {
            let url = folder.appendingPathComponent("\(name).mp4")
            movie = try MovieWriter(url: url, width: o.width, height: o.height, fps: o.fps,
                                    seconds: o.secondsPerSlide, crossfade: o.crossfade)
            summary.movie = url
        }
        let total = items.count
        var done = 0
        try await withThrowingTaskGroup(of: (Int, Rendered).self) { group in
            var next = 0
            func start() {
                guard next < items.count else { return }
                let i = next; next += 1
                let item = items[i]
                group.addTask(priority: .userInitiated) {
                    (i, Task.isCancelled ? .failed : renderSlide(item, width: o.width, height: o.height))
                }
            }
            for _ in 0..<max(1, parallel) { start() }
            // Results arrive in any order; write them in order.
            var buffer: [Int: Rendered] = [:]
            var written = 0
            var number = 0   // slides numbered without gaps
            while let (i, img) = try await group.next() {
                try Task.checkCancellation()
                buffer[i] = img
                while let ready = buffer.removeValue(forKey: written) {
                    let item = items[written]
                    switch ready {
                    case .image(let img):
                        if o.jpeg {
                            let out = folder.appendingPathComponent(fileName(index: number, of: total, url: item.url))
                            if writeJPEG(img, to: out, quality: o.jpegQuality) { summary.written += 1 }
                            else { summary.failed.append(item.url.lastPathComponent) }
                        } else {
                            summary.written += 1
                        }
                        number += 1
                        try await movie?.append(img)
                    case .unpinned:
                        summary.unpinned.append(item.url)
                    case .failed:
                        summary.failed.append(item.url.lastPathComponent)
                    }
                    written += 1
                }
                done += 1
                progress(done, total)
                start()
            }
        }
        if let movie {
            try await movie.finish()
            if movie.slides == 0 { try? FileManager.default.removeItem(at: movie.url); summary.movie = nil }
        }
        return summary
    }

    public static func writeJPEG(_ image: CGImage, to url: URL, quality: Double) -> Bool {
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).jpg")
        guard let dest = CGImageDestinationCreateWithURL(tmp as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { try? FileManager.default.removeItem(at: tmp); return false }
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) { try? fm.removeItem(at: url) }
        return (try? fm.moveItem(at: tmp, to: url)) != nil
    }
}

/// H.264 slideshow: each slide holds for `seconds`, its last `crossfade` seconds fading into the next.
final class MovieWriter {
    let url: URL
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let width: Int, height: Int
    private let fps: Int32
    private let seconds: Double, crossfade: Double
    private var previous: CGImage?
    private(set) var slides = 0

    init(url: URL, width: Int, height: Int, fps: Int32, seconds: Double, crossfade: Double) throws {
        self.url = url; self.width = width; self.height = height; self.fps = fps
        self.seconds = max(0.1, seconds)
        self.crossfade = min(max(0, crossfade), self.seconds * 0.9)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let bitrate = Double(width * height) * 0.25 * Double(fps) * 0.6
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: Int(bitrate)],
        ])
        input.expectsMediaDataInRealTime = false
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? AlignExportError.movie }
        writer.startSession(atSourceTime: .zero)
    }

    private func time(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 600) }

    /// Adds the next slide.
    func append(_ image: CGImage) async throws {
        let start = Double(slides) * seconds
        if let previous {
            // Fade from the previous slide over the end of its time.
            let frames = Int((crossfade * Double(fps)).rounded())
            if frames > 0 {
                let a = CIImage(cgImage: previous), b = CIImage(cgImage: image)
                for f in 1...frames {
                    let t = Double(f) / Double(frames + 1)
                    let mixed = a.applyingFilter("CIDissolveTransition",
                                                 parameters: [kCIInputTargetImageKey: b, kCIInputTimeKey: t])
                    try await write(mixed, at: start - crossfade + Double(f - 1) / Double(fps))
                }
            }
        }
        try await write(CIImage(cgImage: image), at: start)
        previous = image
        slides += 1
    }

    private func write(_ image: CIImage, at seconds: Double) async throws {
        while !input.isReadyForMoreMediaData {
            if writer.status == .failed { throw writer.error ?? AlignExportError.movie }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        guard let pool = adaptor.pixelBufferPool else { throw writer.error ?? AlignExportError.movie }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard let buffer else { throw AlignExportError.movie }
        AlignExporter.context.render(image, to: buffer, bounds: CGRect(x: 0, y: 0, width: width, height: height),
                                     colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        guard adaptor.append(buffer, withPresentationTime: time(seconds)) else { throw writer.error ?? AlignExportError.movie }
    }

    func finish() async throws {
        guard slides > 0 else { writer.cancelWriting(); return }
        // The last slide is shown for its full time.
        if let previous {
            try await write(CIImage(cgImage: previous), at: Double(slides) * seconds - 1.0 / Double(fps))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: time(Double(slides) * seconds))
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? AlignExportError.movie }
    }
}

public enum AlignExportError: LocalizedError {
    case movie
    public var errorDescription: String? { "Couldn't write the slideshow video." }
}
