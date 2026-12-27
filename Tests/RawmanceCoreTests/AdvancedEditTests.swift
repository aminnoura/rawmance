import XCTest
import CoreGraphics
import CoreImage
import ImageIO
@testable import RawmanceCore

final class AdvancedEditTests: XCTestCase {
    // MARK: Fixtures

    /// 800×500 test photo: a blue "sky" on top, green "grass" below, a dark-to-bright ramp across,
    /// and fine stripes for detail.
    private static func makePhoto() throws -> URL {
        let w = 800, h = 500
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for x in 0..<w {
            let t = 0.05 + 0.9 * Double(x) / Double(w - 1)
            let stripe = (x / 3) % 2 == 0 ? 0.06 : -0.06
            // CG rows run bottom-up: y ≥ h/2 is the top half.
            ctx.setFillColor(CGColor(srgbRed: t * 0.55 + stripe, green: t * 0.7 + stripe, blue: min(1, t * 1.1) + stripe, alpha: 1))
            ctx.fill(CGRect(x: x, y: h / 2, width: 1, height: h / 2))
            ctx.setFillColor(CGColor(srgbRed: t * 0.45 + stripe, green: min(1, t * 0.95) + stripe, blue: t * 0.3 + stripe, alpha: 1))
            ctx.fill(CGRect(x: x, y: 0, width: 1, height: h / 2))
        }
        // Sparse "hot pixels" for impulse noise reduction.
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        for y in stride(from: 5, to: h, by: 9) { for x in stride(from: 4, to: w, by: 11) { ctx.fill(CGRect(x: x, y: y, width: 1, height: 1)) } }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("adv-\(UUID().uuidString).png")
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    private struct Pixels {
        let w: Int, h: Int, data: [UInt8]
        /// Mean RGB (0…255) of a 9×9 patch at normalised (x, y), top-left origin.
        func at(_ x: Double, _ y: Double) -> (Double, Double, Double) {
            let cx = Int(x * Double(w - 1)), cy = Int(y * Double(h - 1))
            var s = (0.0, 0.0, 0.0), n = 0.0
            for yy in max(0, cy - 4)...min(h - 1, cy + 4) {
                for xx in max(0, cx - 4)...min(w - 1, cx + 4) {
                    let i = (yy * w + xx) * 4
                    s.0 += Double(data[i]); s.1 += Double(data[i + 1]); s.2 += Double(data[i + 2]); n += 1
                }
            }
            return (s.0 / n, s.1 / n, s.2 / n)
        }
        func luma(_ x: Double, _ y: Double) -> Double { let p = at(x, y); return 0.2126 * p.0 + 0.7152 * p.1 + 0.0722 * p.2 }
        func meanAbsDiff(_ o: Pixels) -> Double {
            var s = 0.0
            for i in stride(from: 0, to: data.count, by: 4) {
                s += abs(Double(data[i]) - Double(o.data[i])) + abs(Double(data[i + 1]) - Double(o.data[i + 1]))
                    + abs(Double(data[i + 2]) - Double(o.data[i + 2]))
            }
            return s / Double(data.count / 4 * 3)
        }
    }

    private func render(_ url: URL, _ edit: (inout EditRecipe) -> Void) throws -> Pixels {
        var r = EditRecipe.original
        edit(&r)
        let cg = try XCTUnwrap(PhotoRenderer.shared.previewImage(url: url, recipe: r, maxPixel: 800, targetBrightness: nil))
        let data = try XCTUnwrap(MaskMaker.pixels(cg, cg.width, cg.height))
        return Pixels(w: cg.width, h: cg.height, data: data)
    }

    // MARK: Maths

    func testSignedSumRoundTrips() {
        let extent = CGRect(x: 0, y: 0, width: 4, height: 4)
        // Linear values, so they reach the working space unchanged.
        let linear = CGColorSpace(name: CGColorSpace.linearSRGB)!
        let a = CIImage(color: CIColor(red: 0.6, green: 0.3, blue: 0.1, colorSpace: linear)!).cropped(to: extent)
        let b = CIImage(color: CIColor(red: 0.8, green: 0.1, blue: 0.5, colorSpace: linear)!).cropped(to: extent)
        func read(_ i: CIImage) -> [Float] {
            var px = [Float](repeating: 0, count: 4)
            PhotoRenderer.sampleContext.render(i, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: 1, y: 1, width: 1, height: 1),
                                               format: .RGBAf, colorSpace: nil)
            return px
        }
        // Negative intermediate values must survive.
        let d = CIMath.sum([(a, 1), (b, -1)], extent: extent)
        let dv = read(d)
        XCTAssertEqual(dv[0], -0.2, accuracy: 0.01); XCTAssertEqual(dv[1], 0.2, accuracy: 0.01); XCTAssertEqual(dv[2], -0.4, accuracy: 0.01)
        XCTAssertEqual(dv[3], 1, accuracy: 0.001)
        let back = read(CIMath.sum([(d, 1), (b, 1)], extent: extent))
        XCTAssertEqual(back[0], 0.6, accuracy: 0.01); XCTAssertEqual(back[2], 0.1, accuracy: 0.01)
        let pos = read(CIMath.positive(d))
        XCTAssertEqual(pos[0], 0, accuracy: 0.001); XCTAssertEqual(pos[1], 0.2, accuracy: 0.01)
        let mag = read(CIMath.absolute(d))
        XCTAssertEqual(mag[0], 0.2, accuracy: 0.01); XCTAssertEqual(mag[2], 0.4, accuracy: 0.01)
    }

    // MARK: Model

    func testOldRecipesDecodeAndNewFieldsRoundTrip() throws {
        // A recipe saved before the Advanced tab existed.
        let old = #"{"style":"vivid","exposure":0.5,"source":"Manual"}"#.data(using: .utf8)!
        let r = try JSONDecoder().decode(EditRecipe.self, from: old)
        XCTAssertEqual(r.advanced, AdvancedSettings())
        XCTAssertTrue(r.spots.isEmpty)
        XCTAssertEqual(r.exposure, 0.5)

        // Unknown enum values and partial blocks fall back to defaults instead of failing.
        let partial = #"{"advanced":{"sharpMethod":9,"lcAmount":30},"spots":[{"shape":7,"exposure":1}]}"#.data(using: .utf8)!
        let p = try JSONDecoder().decode(EditRecipe.self, from: partial)
        XCTAssertEqual(p.advanced.sharpMethod, .deconvolution)
        XCTAssertEqual(p.advanced.lcAmount, 30)
        XCTAssertEqual(p.spots.first?.shape, .ellipse)
        XCTAssertEqual(p.spots.first?.exposure, 1)

        var full = EditRecipe()
        full.advanced.waveletContrast = [10, 20, 0, 0, 0, 0, -5]
        full.advanced.curveMode = .filmLike
        var s = SelectiveSpot(); s.exposure = 0.7; s.mode = .excluding
        full.spots = [s]
        let back = try JSONDecoder().decode(EditRecipe.self, from: JSONEncoder().encode(full))
        XCTAssertEqual(back, full)
    }

    func testClampingAndPaste() {
        var r = EditRecipe()
        r.advanced.waveletContrast = [500, -500]
        r.advanced.toneEqualizer = [0, 0, 0, 0, 0]
        r.advanced.sharpRadius = 99
        r.advanced.mixerRed = [1, 2]
        r.advanced.drcAmount = .nan
        var s = SelectiveSpot(); s.lumaLow = 80; s.lumaHigh = 20; s.width = -3; s.exposure = 9
        r.spots = Array(repeating: s, count: 40)
        let c = r.clamped()
        XCTAssertEqual(c.advanced.waveletContrast, [100, -100, 0, 0, 0, 0, 0])
        XCTAssertEqual(c.advanced.toneEqualizer, [], "all-zero bands are stored as off")
        XCTAssertEqual(c.advanced.sharpRadius, 3)
        XCTAssertEqual(c.advanced.mixerRed, [100, 0, 0])
        XCTAssertEqual(c.advanced.drcAmount, 0)
        XCTAssertEqual(c.spots.count, EditRecipe.maxSpots)
        XCTAssertEqual(c.spots[0].lumaHigh, 80)
        XCTAssertEqual(c.spots[0].width, 0.01)
        XCTAssertEqual(c.spots[0].exposure, 2)

        var target = EditRecipe()
        target.paste(c, groups: [.advanced])
        XCTAssertEqual(target.advanced, c.advanced)
        XCTAssertTrue(target.spots.isEmpty)
        target.paste(c, groups: [.local])
        XCTAssertEqual(target.spots.count, EditRecipe.maxSpots)
        XCTAssertTrue(EditGroup.creative.contains(.advanced))
    }

    // MARK: Rendering

    func testEveryAdvancedToolChangesThePhoto() throws {
        let url = try Self.makePhoto()
        defer { try? FileManager.default.removeItem(at: url) }
        let base = try render(url) { _ in }
        let tools: [(String, (inout EditRecipe) -> Void)] = [
            ("wavelets", { $0.advanced.waveletContrast = [60, 60, 40, 20, 0, 0, 0] }),
            ("wavelets colour", { $0.advanced.waveletContrast = [0, 0, 0, 80, 80, 0, 0]; $0.advanced.waveletLumaOnly = false }),
            ("tone equalizer", { $0.advanced.toneEqualizer = [80, 60, 0, -40, -60] }),
            ("shadows/highlights", { $0.advanced.shShadows = 80; $0.advanced.shHighlights = 60 }),
            ("drc", { $0.advanced.drcAmount = 80 }),
            ("local contrast", { $0.advanced.lcAmount = 90; $0.advanced.lcLightness = 200 }),
            ("rl deconvolution", { $0.advanced.sharpAmount = 100; $0.advanced.sharpRadius = 3; $0.advanced.sharpThreshold = 0 }),
            ("usm + halo", { $0.advanced.sharpMethod = .unsharpMask; $0.advanced.sharpAmount = 100; $0.advanced.sharpRadius = 3
                             $0.advanced.sharpHaloControl = 60; $0.advanced.sharpThreshold = 0 }),
            ("microcontrast", { $0.advanced.microContrast = 100; $0.advanced.microUniformity = 0 }),
            ("impulse nr", { $0.advanced.impulseNR = 100 }),
            ("chroma nr", { $0.advanced.chromaNR = 100 }),
            ("pastel vibrance", { $0.advanced.pastelTones = 100 }),
            ("channel mixer", { $0.advanced.mixerRed = [60, 40, 0] }),
            ("black and white", { $0.advanced.bwEnabled = true }),
            ("soft light", { $0.advanced.softLight = 100 }),
            ("film-like curve", { $0.curve = [0, 0.15, 0.5, 0.85, 1]; $0.advanced.curveMode = .filmLike }),
            ("perspective", { $0.advanced.perspectiveVertical = 60 }),
        ]
        for (name, edit) in tools {
            let out = try render(url, edit)
            XCTAssertEqual(out.w, base.w, name); XCTAssertEqual(out.h, base.h, name)
            XCTAssertGreaterThan(out.meanAbsDiff(base), 0.4, "\(name) did nothing")
        }
    }

    func testToneEqualizerAndShadowsTargetTheirTones() throws {
        let url = try Self.makePhoto()
        defer { try? FileManager.default.removeItem(at: url) }
        let base = try render(url) { _ in }
        let lifted = try render(url) { $0.advanced.toneEqualizer = [100, 100, 0, 0, 0] }
        let darkGain = lifted.luma(0.08, 0.75) - base.luma(0.08, 0.75)
        let brightGain = lifted.luma(0.95, 0.75) - base.luma(0.95, 0.75)
        XCTAssertGreaterThan(darkGain, 8, "shadows lifted")
        XCTAssertLessThan(abs(brightGain), darkGain / 3, "highlights left alone")

        let sh = try render(url) { $0.advanced.shHighlights = 100 }
        XCTAssertLessThan(sh.luma(0.95, 0.75), base.luma(0.95, 0.75) - 5, "highlights pulled down")
        XCTAssertEqual(sh.luma(0.1, 0.75), base.luma(0.1, 0.75), accuracy: 3, "shadows untouched")
    }

    func testBlackAndWhiteIsNeutral() throws {
        let url = try Self.makePhoto()
        defer { try? FileManager.default.removeItem(at: url) }
        let bw = try render(url) { $0.advanced.bwEnabled = true; $0.advanced.bwRed = 80; $0.advanced.bwGreen = 20; $0.advanced.bwBlue = 0 }
        let p = bw.at(0.6, 0.25)
        XCTAssertEqual(p.0, p.1, accuracy: 2); XCTAssertEqual(p.1, p.2, accuracy: 2)
    }

    func testSpotOnlyChangesInsideItsShape() throws {
        let url = try Self.makePhoto()
        defer { try? FileManager.default.removeItem(at: url) }
        let base = try render(url) { _ in }
        for shape in SelectiveSpot.Shape.allCases {
            let out = try render(url) {
                var s = SelectiveSpot()
                s.shape = shape; s.centerX = 0.5; s.centerY = 0.25; s.width = 0.12; s.height = 0.15; s.feather = 20
                s.exposure = 1
                $0.spots = [s]
            }
            XCTAssertGreaterThan(out.luma(0.5, 0.25), base.luma(0.5, 0.25) + 15, "\(shape): centre brighter")
            XCTAssertEqual(out.luma(0.9, 0.75), base.luma(0.9, 0.75), accuracy: 1, "\(shape): far away untouched")
            XCTAssertEqual(out.luma(0.5, 0.75), base.luma(0.5, 0.75), accuracy: 1, "\(shape): below untouched")
        }
        // A disabled or neutral spot changes nothing.
        let off = try render(url) { var s = SelectiveSpot(); s.exposure = 1; s.enabled = false; $0.spots = [s] }
        XCTAssertLessThan(off.meanAbsDiff(base), 0.01)
    }

    func testSpotScopeSelectsByColourAndExcludingRestores() throws {
        let url = try Self.makePhoto()
        defer { try? FileManager.default.removeItem(at: url) }
        let base = try render(url) { _ in }
        // Whole frame, but only colours like the blue sky under the centre.
        let scoped = try render(url) {
            var s = SelectiveSpot()
            s.mode = .fullImage; s.centerX = 0.6; s.centerY = 0.25; s.scope = 25; s.saturation = -100
            $0.spots = [s]
        }
        let skyBefore = base.at(0.6, 0.25), skyAfter = scoped.at(0.6, 0.25)
        XCTAssertLessThan(abs(skyAfter.2 - skyAfter.0), abs(skyBefore.2 - skyBefore.0) * 0.5, "sky desaturated")
        XCTAssertEqual(scoped.at(0.6, 0.75).1, base.at(0.6, 0.75).1, accuracy: 2, "grass keeps its colour")

        // An excluding spot protects its area from the spots before it.
        let protected = try render(url) {
            var all = SelectiveSpot(); all.mode = .fullImage; all.exposure = 1
            var keep = SelectiveSpot(); keep.mode = .excluding; keep.centerX = 0.3; keep.centerY = 0.75
            keep.width = 0.1; keep.height = 0.15; keep.feather = 10
            $0.spots = [all, keep]
        }
        XCTAssertEqual(protected.luma(0.3, 0.75), base.luma(0.3, 0.75), accuracy: 2, "protected area restored")
        XCTAssertGreaterThan(protected.luma(0.8, 0.25), base.luma(0.8, 0.25) + 10, "rest still edited")
    }

    func testSpotMaskOverlayIsPreviewOnly() throws {
        let url = try Self.makePhoto()
        defer { try? FileManager.default.removeItem(at: url) }
        var r = EditRecipe.original
        var s = SelectiveSpot(); s.centerX = 0.5; s.centerY = 0.5
        r.spots = [s]
        let plain = try XCTUnwrap(PhotoRenderer.shared.previewImage(url: url, recipe: r, maxPixel: 400, targetBrightness: nil))
        let tinted = try XCTUnwrap(PhotoRenderer.shared.previewImage(url: url, recipe: r, maxPixel: 400, targetBrightness: nil,
                                                                     overlay: .spot(s.id)))
        let a = try XCTUnwrap(MaskMaker.pixels(plain, 40, 25)), b = try XCTUnwrap(MaskMaker.pixels(tinted, 40, 25))
        let centre = (12 * 40 + 20) * 4
        XCTAssertGreaterThan(Int(b[centre]), Int(a[centre]) + 30, "neutral spot's mask still shows in red")
    }

    func testPreviousRecipeIsStoredInTheCache() throws {
        var e = EditCache.Entry(size: 1, modified: 2, version: 3)
        var manual = EditRecipe(); manual.source = "Manual"; manual.exposure = 0.7
        e.exportRecipe = EditRecipe()
        e.previousRecipe = manual
        let back = try JSONDecoder().decode(EditCache.Entry.self, from: JSONEncoder().encode(e))
        XCTAssertEqual(back.previousRecipe, manual)
        // Entries saved before the field existed still load.
        let old = try JSONDecoder().decode(EditCache.Entry.self, from: #"{"size":1,"modified":2,"version":3}"#.data(using: .utf8)!)
        XCTAssertNil(old.previousRecipe)
    }

    // MARK: HaldCLUT

    func testIdentityHaldCLUTImportsAsIdentityCube() throws {
        // Level 4: a 64×64 image holding a 16³ cube.
        let level = 4, n = level * level, side = level * level * level
        var px = [UInt8](repeating: 255, count: side * side * 4)
        for i in 0..<(n * n * n) {
            let r = i % n, g = (i / n) % n, b = i / (n * n)
            px[i * 4] = UInt8(r * 255 / (n - 1)); px[i * 4 + 1] = UInt8(g * 255 / (n - 1)); px[i * 4 + 2] = UInt8(b * 255 / (n - 1))
        }
        let provider = CGDataProvider(data: Data(px) as CFData)!
        let image = try XCTUnwrap(CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                          provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let (size, rgb) = try LUTLibrary.haldCube(image, name: "identity")
        XCTAssertEqual(size, 16)
        for (i, (r, g, b)) in [(0, 0, 0), (15, 0, 0), (3, 7, 11), (15, 15, 15)].enumerated() {
            let k = (b * n * n + g * n + r) * 3
            XCTAssertEqual(rgb[k], Float(r) / 15, accuracy: 0.01, "entry \(i) red")
            XCTAssertEqual(rgb[k + 1], Float(g) / 15, accuracy: 0.01, "entry \(i) green")
            XCTAssertEqual(rgb[k + 2], Float(b) / 15, accuracy: 0.01, "entry \(i) blue")
        }
        // Not a HaldCLUT.
        let wrong = image.cropping(to: CGRect(x: 0, y: 0, width: 50, height: 50))!
        XCTAssertThrowsError(try LUTLibrary.haldCube(wrong, name: "wrong"))
    }
}
