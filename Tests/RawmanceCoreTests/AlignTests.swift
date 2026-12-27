import XCTest
import CoreGraphics
import ImageIO
import AVFoundation
@testable import RawmanceCore

final class AlignTests: XCTestCase {
    // MARK: - Crop geometry

    func testAnchorIsPlacedExactly() throws {
        var s = AlignSettings()
        s.aspect = .wide16x9
        s.anchor = CGPoint(x: 1.0 / 3, y: 2.0 / 3)
        s.sizeMode = .frameFraction(0.5)
        let ball = CGRect(x: 0.48, y: 0.45, width: 0.02, height: 0.03)
        let r = try XCTUnwrap(AlignCrop.rect(objectBox: ball, photoAspect: 1.5, referenceAspect: 1.5, settings: s).rect)
        XCTAssertEqual(r.minX + s.anchor.x * r.width, ball.midX, accuracy: 1e-9)
        XCTAssertEqual(r.minY + s.anchor.y * r.height, ball.midY, accuracy: 1e-9)
        // Crop has the requested pixel shape on a 3:2 photo.
        XCTAssertEqual((r.width * 1.5) / r.height, 16.0 / 9, accuracy: 1e-9)
    }

    func testEveryAspectAndBothSizeModes() throws {
        let ball = CGRect(x: 0.49, y: 0.49, width: 0.02, height: 0.03)
        for aspect in AlignAspect.allCases {
            for mode in [AlignSizeMode.frameFraction(0.4), .objectMultiple(8)] {
                var s = AlignSettings(); s.aspect = aspect; s.sizeMode = mode
                let r = try XCTUnwrap(AlignCrop.rect(objectBox: ball, photoAspect: 1.5, referenceAspect: 1.5, settings: s).rect,
                                      "\(aspect) \(mode)")
                XCTAssertEqual((r.width * 1.5) / r.height, aspect.ratio(photoAspect: 1.5), accuracy: 1e-9)
                XCTAssertGreaterThanOrEqual(r.minX, 0); XCTAssertLessThanOrEqual(r.maxX, 1 + 1e-9)
                XCTAssertGreaterThanOrEqual(r.minY, 0); XCTAssertLessThanOrEqual(r.maxY, 1 + 1e-9)
            }
        }
    }

    func testObjectMultipleKeepsObjectSameSizeInSlide() throws {
        var s = AlignSettings(); s.sizeMode = .objectMultiple(6)
        let small = CGRect(x: 0.4, y: 0.4, width: 0.02, height: 0.03)
        let big = CGRect(x: 0.4, y: 0.4, width: 0.04, height: 0.06)
        let a = try XCTUnwrap(AlignCrop.rect(objectBox: small, photoAspect: 1.5, referenceAspect: 1.5, settings: s).rect)
        let b = try XCTUnwrap(AlignCrop.rect(objectBox: big, photoAspect: 1.5, referenceAspect: 1.5, settings: s).rect)
        XCTAssertEqual(small.width / a.width, big.width / b.width, accuracy: 1e-9)
    }

    func testNearEdgeIsSkippedButReachableLimitIsCropped() {
        var s = AlignSettings()
        s.aspect = .square; s.anchor = CGPoint(x: 0.5, y: 0.5); s.sizeMode = .frameFraction(0.5)
        // Square crop on a 3:2 photo at 50 %: height 0.5, width 0.5/1.5.
        let w = 0.5 / 1.5
        func box(_ cx: Double, _ cy: Double) -> CGRect { CGRect(x: cx - 0.01, y: cy - 0.01, width: 0.02, height: 0.02) }
        // Exactly at the reachable limit on each side → cropped.
        for (cx, cy) in [(w / 2, 0.5), (1 - w / 2, 0.5), (0.5, 0.25), (0.5, 0.75)] {
            XCTAssertNotNil(AlignCrop.rect(objectBox: box(cx, cy), photoAspect: 1.5, referenceAspect: 1.5, settings: s).rect,
                            "(\(cx), \(cy))")
        }
        // Past it → skipped.
        for (cx, cy) in [(w / 2 - 0.01, 0.5), (1 - w / 2 + 0.01, 0.5), (0.5, 0.24), (0.5, 0.76)] {
            XCTAssertEqual(AlignCrop.rect(objectBox: box(cx, cy), photoAspect: 1.5, referenceAspect: 1.5, settings: s),
                           .skip(.tooCloseToEdge))
            // …unless the user includes it anyway (shifted inside).
            let r = AlignCrop.rect(objectBox: box(cx, cy), photoAspect: 1.5, referenceAspect: 1.5, settings: s, allowShift: true).rect
            XCTAssertNotNil(r)
        }
        // Crop bigger than the photo.
        s.sizeMode = .objectMultiple(200)
        XCTAssertEqual(AlignCrop.rect(objectBox: box(0.5, 0.5), photoAspect: 1.5, referenceAspect: 1.5, settings: s),
                       .skip(.cropLargerThanPhoto))
    }

    func testRecipeKeepsSmallCrops() {
        var r = EditRecipe()
        r.crop = CGRect(x: 0.9, y: 0.92, width: 0.04, height: 0.05)
        let c = r.clamped().crop
        XCTAssertNotNil(c)
        XCTAssertEqual(c?.width ?? 0, 0.04, accuracy: 1e-9)
        XCTAssertEqual(c?.minY ?? 0, 0.92, accuracy: 1e-9)
    }

    // MARK: - Object finder

    /// A pitch: green stripes, a white line, a few "players" and a white sock-like distractor.
    /// The ball (white with dark patches) is drawn at `ball` (centre, normalised) with `radius` pixels.
    static func pitch(width: Int = 1200, height: Int = 800, ball: CGPoint?, radius: Double,
                      brightness: Double = 1, seed: UInt64 = 1) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let k = brightness
        func fill(_ r: Double, _ g: Double, _ b: Double) { ctx.setFillColor(red: r * k, green: g * k, blue: b * k, alpha: 1) }
        // Flipped so y grows downward like the normalised boxes.
        ctx.translateBy(x: 0, y: Double(height)); ctx.scaleBy(x: 1, y: -1)
        for i in 0..<12 {
            fill(0.16, i % 2 == 0 ? 0.48 : 0.42, 0.18)
            ctx.fill(CGRect(x: Double(i) * Double(width) / 12, y: 0, width: Double(width) / 12 + 1, height: Double(height)))
        }
        var rng = SplitMix(seed: seed)
        // Grass texture.
        for _ in 0..<1500 {
            let v = 0.3 + rng.next() * 0.25
            fill(0.12, v, 0.14)
            ctx.fill(CGRect(x: rng.next() * Double(width), y: rng.next() * Double(height), width: 3, height: 3))
        }
        fill(0.92, 0.92, 0.9)
        ctx.fill(CGRect(x: 0, y: Double(height) * 0.8, width: Double(width), height: 6))
        for _ in 0..<5 {
            fill(rng.next(), rng.next() * 0.3, rng.next())
            ctx.fill(CGRect(x: rng.next() * Double(width - 60), y: rng.next() * Double(height - 160), width: 40, height: 120))
        }
        fill(0.95, 0.95, 0.95)
        ctx.fill(CGRect(x: rng.next() * Double(width - 60), y: rng.next() * Double(height - 60), width: 14, height: 34))
        if let ball {
            let c = CGPoint(x: ball.x * Double(width), y: ball.y * Double(height))
            fill(0.55, 0.55, 0.55)
            ctx.fillEllipse(in: CGRect(x: c.x - radius - 1, y: c.y - radius - 1, width: 2 * radius + 2, height: 2 * radius + 2))
            fill(0.97, 0.97, 0.97)
            ctx.fillEllipse(in: CGRect(x: c.x - radius, y: c.y - radius, width: 2 * radius, height: 2 * radius))
            fill(0.08, 0.08, 0.1)
            let p = radius * 0.28
            ctx.fillEllipse(in: CGRect(x: c.x - p, y: c.y - p, width: 2 * p, height: 2 * p))
            for a in stride(from: 0.0, to: 2 * Double.pi, by: 2 * Double.pi / 5) {
                let q = CGPoint(x: c.x + cos(a) * radius * 0.7, y: c.y + sin(a) * radius * 0.7)
                ctx.fillEllipse(in: CGRect(x: q.x - p * 0.8, y: q.y - p * 0.8, width: 1.6 * p, height: 1.6 * p))
            }
        }
        return ctx.makeImage()!
    }

    static func write(_ image: CGImage) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("align-\(UUID().uuidString).png")
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    func testFinderLocatesMovedRescaledDarkerBall() throws {
        let r = 14.0
        let refURL = try Self.write(Self.pitch(ball: CGPoint(x: 0.3, y: 0.4), radius: r))
        defer { try? FileManager.default.removeItem(at: refURL) }
        let box = CGRect(x: 0.3 - r / 1200, y: 0.4 - r / 800, width: 2 * r / 1200, height: 2 * r / 800)
        let ref = try XCTUnwrap(ObjectReference(url: refURL, box: box))

        let cases: [(CGPoint, Double, Double, UInt64)] = [
            (CGPoint(x: 0.7, y: 0.3), 1.0, 1.0, 2),
            (CGPoint(x: 0.2, y: 0.65), 0.6, 1.0, 3),
            (CGPoint(x: 0.55, y: 0.5), 1.8, 0.8, 4),
            (CGPoint(x: 0.85, y: 0.7), 1.3, 0.85, 5),
        ]
        for (c, scale, bright, seed) in cases {
            let img = Self.pitch(ball: c, radius: r * scale, brightness: bright, seed: seed)
            let res = ObjectFinder.find(in: img, references: [ref])
            let d = try XCTUnwrap(res.detection, "no detection for \(c) ×\(scale)")
            XCTAssertEqual(d.box.midX, c.x, accuracy: 0.02, "x for \(c) ×\(scale)")
            XCTAssertEqual(d.box.midY, c.y, accuracy: 0.03, "y for \(c) ×\(scale)")
            XCTAssertGreaterThanOrEqual(d.confidence, ObjectFinder.unsureBelow, "confidence for \(c) ×\(scale)")
        }
        // No ball: not found, or at least not confident.
        let empty = ObjectFinder.find(in: Self.pitch(ball: nil, radius: r, seed: 9), references: [ref])
        XCTAssertLessThan(empty.detection?.confidence ?? 0, ObjectFinder.unsureBelow)
    }

    // MARK: - Same size, round fit

    func testRoundFitTightensLooseSelection() throws {
        let r = 20.0, W = 1200.0, H = 800.0
        let img = Self.pitch(ball: CGPoint(x: 0.5, y: 0.5), radius: r)
        // Outline drawn at r + 1 (grey ring).
        let trueD = 2 * (r + 1)
        for (dx, dy, f) in [(6.0, -4.0, 0.65), (-5.0, 3.0, 1.5), (0.0, 0.0, 1.0)] {
            let side = trueD * f
            let loose = CGRect(x: (600 + dx - side / 2) / W, y: (400 + dy - side / 2) / H, width: side / W, height: side / H)
            let fit = try XCTUnwrap(RoundFit.fit(img, near: loose))
            XCTAssertGreaterThanOrEqual(fit.score, RoundFit.acceptScore)
            XCTAssertEqual(fit.box.midX * W, 600, accuracy: 1.5, "x from \(f)")
            XCTAssertEqual(fit.box.midY * H, 400, accuracy: 1.5, "y from \(f)")
            XCTAssertEqual(fit.box.width * W, trueD, accuracy: trueD * 0.08, "diameter from \(f)")
        }
        // Blank grass: nothing round.
        let blank = Self.pitch(ball: nil, radius: r, seed: 9)
        let none = RoundFit.fit(blank, near: CGRect(x: 0.5, y: 0.1, width: 0.03, height: 0.045))
        XCTAssertLessThan(none?.score ?? 0, RoundFit.acceptScore)
    }

    func testSameBallSizeKeepsReferenceSlideAndSkipsFarBalls() throws {
        let A = 1.5, R = 16.0 / 9
        let refBox = CGRect(x: 0.5, y: 0.5, width: 0.04, height: 0.06)
        // Switching "same framing" → "same ball size" keeps the reference slide.
        let k = AlignCrop.objectMultiple(matching: 0.5, objectBox: refBox, photoAspect: A, aspectRatio: R)
        let a = AlignCrop.size(objectBox: refBox, photoAspect: A, aspectRatio: R, mode: .frameFraction(0.5))
        let b = AlignCrop.size(objectBox: refBox, photoAspect: A, aspectRatio: R, mode: .objectMultiple(k))
        XCTAssertEqual(a.width, b.width, accuracy: 1e-9); XCTAssertEqual(a.height, b.height, accuracy: 1e-9)

        var s = AlignSession(folder: "/x")
        s.settings.sizeMode = .objectMultiple(8); s.settings.outputLongEdge = 1920; s.settings.maxUpscale = 2
        var near = AlignPhotoState(size: 1, modified: 0)
        near.aspect = A; near.searched = true; near.pixels = 6000
        near.detection = .init(box: CGRect(x: 0.45, y: 0.45, width: 0.04, height: 0.06), confidence: 0.9)
        var far = near
        far.detection = .init(box: CGRect(x: 0.5, y: 0.5, width: 0.004, height: 0.006), confidence: 0.9)
        s.photos["/x/near"] = near; s.photos["/x/far"] = far
        XCTAssertEqual(s.status("/x/near").0, .ready)
        // 8 × 0.0049 photo-height units ≈ 0.039 × 6000 / 1.5 px ≈ 157 px wide → 12× to fill 1920.
        XCTAssertEqual(s.status("/x/far").0, .tooSmall)
        s.settings.maxUpscale = 0
        XCTAssertEqual(s.status("/x/far").0, .ready)
        s.settings.maxUpscale = 2; s.photos["/x/far"]?.includeAnyway = true
        XCTAssertEqual(s.status("/x/far").0, .ready)
    }

    func testSettingsSavedBeforeMaxZoomStillLoad() throws {
        let old = #"{"aspect":"story9x16","anchor":[1,0.1],"sizeMode":{"frameFraction":{"_0":0.6}},"outputLongEdge":1920}"#
        let s = try JSONDecoder().decode(AlignSettings.self, from: Data(old.utf8))
        XCTAssertEqual(s.aspect, .story9x16)
        XCTAssertEqual(s.sizeMode, .frameFraction(0.6))
        XCTAssertEqual(s.maxUpscale, 2)
        let photo = #"{"size":1,"modified":0,"aspect":1.5,"searched":true,"excluded":false,"includeAnyway":false}"#
        XCTAssertNil(try JSONDecoder().decode(AlignPhotoState.self, from: Data(photo.utf8)).pixels)
    }

    func testExportPinsBallExactlyEvenFromRoughBox() throws {
        // 1500×1000 photo, ball radius 30 px (outline at 31) at (0.6, 0.45).
        let r = 30.0, W = 1500.0, H = 1000.0
        let photo = try Self.write(Self.pitch(width: 1500, height: 1000, ball: CGPoint(x: 0.6, y: 0.45), radius: r))
        defer { try? FileManager.default.removeItem(at: photo) }
        var settings = AlignSettings()
        settings.aspect = .wide16x9; settings.anchor = CGPoint(x: 1.0 / 3, y: 2.0 / 3); settings.sizeMode = .objectMultiple(6)
        settings.outputLongEdge = 960
        let out = settings.outputSize(photoAspect: W / H)
        // A rough box: 12 % too small and 5 px off.
        let d = 2 * (r + 1) * 0.88
        let rough = CGRect(x: (900 + 5 - d / 2) / W, y: (450 - 4 - d / 2) / H, width: d / W, height: d / H)
        let crop = try XCTUnwrap(AlignCrop.rect(objectBox: rough, photoAspect: W / H, referenceAspect: W / H, settings: settings).rect)
        var lock = AlignExporter.Lock(settings: settings); lock.required = true
        let img = try XCTUnwrap(AlignExporter.render(.init(url: photo, crop: crop, recipe: .original, lock: lock),
                                                     width: out.width, height: out.height))
        // Where is the ball in the slide, and how big?
        let expD = Double(out.width) / 6
        let spot = CGPoint(x: Double(out.width) / 3, y: Double(out.height) * 2 / 3)
        let near = CGRect(x: (spot.x - expD / 2) / Double(out.width), y: (spot.y - expD / 2) / Double(out.height),
                          width: expD / Double(out.width), height: expD / Double(out.height))
        let fit = try XCTUnwrap(RoundFit.fit(img, near: near, sizeRange: 0.7...1.4, shift: 0.4, preferLarger: false))
        XCTAssertEqual(fit.box.midX * Double(out.width), spot.x, accuracy: 1.0)
        XCTAssertEqual(fit.box.midY * Double(out.height), spot.y, accuracy: 1.0)
        XCTAssertEqual(fit.box.width * Double(out.width), expD, accuracy: expD * 0.02)

        // Nothing round where the box says: left out when pinning is required.
        let empty = try Self.write(Self.pitch(width: 1500, height: 1000, ball: nil, radius: r, seed: 9))
        defer { try? FileManager.default.removeItem(at: empty) }
        XCTAssertNil(AlignExporter.render(.init(url: empty, crop: crop, recipe: .original, lock: lock), width: out.width, height: out.height))
        lock.required = false
        XCTAssertNotNil(AlignExporter.render(.init(url: empty, crop: crop, recipe: .original, lock: lock), width: out.width, height: out.height))
    }

    func testOldFramingSessionSwitchesToSameBallSize() {
        var s = AlignSession(folder: "/x")
        s.references = [AlignReferenceSpec(path: "/x/a", box: CGRect(x: 0.4, y: 0.4, width: 0.04, height: 0.06))]
        var st = AlignPhotoState(size: 1, modified: 0); st.aspect = 1.5; st.manual = s.references[0].box
        s.photos["/x/a"] = st
        s.settings.sizeMode = .frameFraction(0.5); s.settings.maxUpscale = 0
        let before = s.status("/x/a").1
        s.useSameObjectSize()
        XCTAssertTrue(s.settings.sizeMode.isObjectMultiple)
        let after = s.status("/x/a").1
        XCTAssertEqual(before?.width ?? 0, after?.width ?? 1, accuracy: 1e-9)
        XCTAssertEqual(before?.minX ?? 0, after?.minX ?? 1, accuracy: 1e-9)
    }

    // MARK: - Export and sessions

    func testExportWritesExactSizeJPGsAndMovieOfRightLength() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("align-out-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        var urls: [URL] = []
        for i in 0..<3 { urls.append(try Self.write(Self.pitch(width: 600, height: 400, ball: CGPoint(x: 0.5, y: 0.5),
                                                               radius: 10, seed: UInt64(10 + i)))) }
        defer { urls.forEach { try? FileManager.default.removeItem(at: $0) } }
        let crop = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5 * 1.5 / (16.0 / 9))
        let items = urls.map { AlignExporter.Item(url: $0, crop: crop, recipe: .original) }
        var o = AlignExporter.Options(width: 320, height: 180)
        o.secondsPerSlide = 1; o.crossfade = 0.3
        let summary = try await AlignExporter.export(items, to: dir, options: o) { _, _ in }
        XCTAssertEqual(summary.written, 3)
        XCTAssertTrue(summary.failed.isEmpty)
        let jpgs = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".jpg") }.sorted()
        XCTAssertEqual(jpgs.count, 3)
        XCTAssertTrue(jpgs[0].hasPrefix("001_"))
        let src = try XCTUnwrap(CGImageSourceCreateWithURL(dir.appendingPathComponent(jpgs[0]) as CFURL, nil))
        let img = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
        XCTAssertEqual(img.width, 320); XCTAssertEqual(img.height, 180)
        let movie = try XCTUnwrap(summary.movie)
        let duration = try await AVURLAsset(url: movie).load(.duration).seconds
        XCTAssertEqual(duration, 3, accuracy: 0.1)
    }

    func testSessionStatusAndPersistence() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("align-store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let photo = try Self.write(Self.pitch(width: 300, height: 200, ball: nil, radius: 5))
        defer { try? FileManager.default.removeItem(at: photo) }
        let folder = photo.deletingLastPathComponent()
        var s = AlignSession(folder: folder.path)
        s.settings.sizeMode = .frameFraction(0.5)
        s.settings.maxUpscale = 0   // a tiny test photo: no zoom limit
        var st = try XCTUnwrap(AlignStore.newState(photo))
        st.aspect = 1.5; st.searched = true
        s.photos[photo.path] = st
        XCTAssertEqual(s.status(photo.path).0, .notFound)
        s.photos[photo.path]?.detection = .init(box: CGRect(x: 0.49, y: 0.49, width: 0.02, height: 0.02), confidence: 0.9)
        XCTAssertEqual(s.status(photo.path).0, .ready)
        s.photos[photo.path]?.detection?.confidence = 0.3
        XCTAssertEqual(s.status(photo.path).0, .unsure)
        s.photos[photo.path]?.manual = CGRect(x: 0.01, y: 0.49, width: 0.02, height: 0.02)
        XCTAssertEqual(s.status(photo.path).0, .tooCloseToEdge)
        s.photos[photo.path]?.includeAnyway = true
        XCTAssertEqual(s.status(photo.path).0, .ready)

        let store = AlignStore(directory: dir)
        store.save(s)
        let back = try XCTUnwrap(store.load(folder: folder))
        XCTAssertEqual(back.photos[photo.path], s.photos[photo.path])
        XCTAssertEqual(back.settings, s.settings)
        // A changed file is forgotten.
        try Data([1, 2, 3]).write(to: photo)
        XCTAssertNil(store.load(folder: folder)?.photos[photo.path])
    }
}
