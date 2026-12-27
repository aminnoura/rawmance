import XCTest
import CoreGraphics
import CoreText
import ImageIO
@testable import RawmanceCore

final class RawmanceCoreTests: XCTestCase {
    func testCurvePaddingAndClamping() {
        // Short array should be safely padded to 5 points without crashing.
        let shortCurve = Curve([0.1, 0.5])
        XCTAssertGreaterThanOrEqual(shortCurve(0.0), 0.0)
        XCTAssertLessThanOrEqual(shortCurve(1.0), 1.0)
        XCTAssertEqual(shortCurve(0.0), 0.1, accuracy: 1e-6)

        // Values outside 0...1 should be clamped to [0, 1].
        let extremeCurve = Curve([-0.5, 0.25, 0.5, 0.75, 1.5])
        for i in 0...20 {
            let y = extremeCurve(Double(i) / 20.0)
            XCTAssertGreaterThanOrEqual(y, 0.0)
            XCTAssertLessThanOrEqual(y, 1.0)
        }
    }

    func testRuleRecipesNonCumulativeWarmthAndTint() {
        var a = SceneAnalysis()
        a.category = .landscape
        var recipe = RuleRecipes.recipe(for: a)
        let initialTemp = recipe.temperature
        let initialTint = recipe.tint

        // Switching across multiple warm/cool looks must not accumulate temperature or tint.
        RuleRecipes.applyStyle(.golden, to: &recipe)
        XCTAssertEqual(recipe.temperature, initialTemp + 300, accuracy: 1e-5)

        RuleRecipes.applyStyle(.landDesert, to: &recipe)
        XCTAssertEqual(recipe.temperature, initialTemp + 400, accuracy: 1e-5)

        RuleRecipes.applyStyle(.nordic, to: &recipe)
        XCTAssertEqual(recipe.temperature, initialTemp - 300, accuracy: 1e-5)

        RuleRecipes.applyStyle(.natural, to: &recipe)
        XCTAssertEqual(recipe.temperature, initialTemp, accuracy: 1e-5)
        XCTAssertEqual(recipe.tint, initialTint, accuracy: 1e-5)
    }

    func testEditRecipeNewFieldsClampingAndPaste() {
        var r = EditRecipe()
        r.highlightRollOff = 150
        r.midtoneContrast = -80
        r.defringe = 140
        r.lensDistortion = 90
        r.skyAngle = 270
        r.radialExposure = 3.5
        r.radialRadius = 2.0
        r.radialFeather = -10
        r.radialInvert = true

        let clamped = r.clamped()
        XCTAssertEqual(clamped.highlightRollOff, 100)
        XCTAssertEqual(clamped.midtoneContrast, -50)
        XCTAssertEqual(clamped.defringe, 100)
        XCTAssertEqual(clamped.lensDistortion, 50)
        XCTAssertEqual(clamped.skyAngle, 180)
        XCTAssertEqual(clamped.radialExposure, 2.0)
        XCTAssertEqual(clamped.radialRadius, 1.0)
        XCTAssertEqual(clamped.radialFeather, 0)
        XCTAssertTrue(clamped.hasRadialAdjustments)
        XCTAssertTrue(clamped.hasLocalAdjustments)

        var target = EditRecipe()
        target.paste(clamped, groups: [.light, .detail, .local, .geometry])
        XCTAssertEqual(target.highlightRollOff, 100)
        XCTAssertEqual(target.midtoneContrast, -50)
        XCTAssertEqual(target.defringe, 100)
        XCTAssertEqual(target.lensDistortion, 50)
        XCTAssertEqual(target.radialExposure, 2.0)
        XCTAssertTrue(target.radialInvert)
    }

    func testScoreCacheUserAnnotationsPersistence() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("score-cache-\(UUID().uuidString).plist")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let cache = ScoreCache(fileURL: tmp)
        let file = FoundFile(url: URL(fileURLWithPath: "/tmp/IMG_0001.CR3"), size: 12345, modified: 1700000000)
        cache.store(file, score: 42.5)
        cache.setManualRating(9, paths: [file.url.path])
        cache.setFlag(.pick, paths: [file.url.path])
        cache.setColorLabel(.green, paths: [file.url.path])
        cache.save()

        // Re-storing a refreshed score for the same file must preserve annotations.
        cache.store(file, score: 48.0)
        let ann = cache.userAnnotations([file])
        XCTAssertEqual(ann.ratings[file.url], 9)
        XCTAssertEqual(ann.flags[file.url], .pick)
        XCTAssertEqual(ann.labels[file.url], .green)
        XCTAssertTrue(cache.keptURLs([file]).contains(file.url))
    }

    func testEditCacheFolderClear() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("edit-cache-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let f1 = dir.appendingPathComponent("shootA/one.jpg")
        let f2 = dir.appendingPathComponent("shootB/two.jpg")
        try FileManager.default.createDirectory(at: f1.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: f2.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("a".utf8).write(to: f1)
        try Data("b".utf8).write(to: f2)

        let cache = EditCache(directory: dir.appendingPathComponent("shards", isDirectory: true))
        cache.update(f1) { $0.exportPath = "/tmp/out1.jpg" }
        cache.update(f2) { $0.exportPath = "/tmp/out2.jpg" }
        XCTAssertEqual(cache.count, 2)

        cache.clear(under: dir.appendingPathComponent("shootA", isDirectory: true))
        XCTAssertNil(cache.entry(for: f1))
        XCTAssertNotNil(cache.entry(for: f2))
        XCTAssertEqual(cache.count, 1)
    }

    func testAIEditorJSONExtractionWithReasoningBlocks() throws {
        let reply = """
        <think>
        The user wants a warm sunset edit. Maybe {"exposure": 0.5} is too bright, let's use -0.1.
        </think>
        Here is the suggested recipe:
        ```json
        {"scene": "golden sunset", "style": "golden", "exposure": -0.1, "temperature": 350}
        ```
        """
        let json = try AIEditor.json(from: reply)
        XCTAssertEqual(json["scene"] as? String, "golden sunset")
        XCTAssertEqual(json["style"] as? String, "golden")
        XCTAssertEqual(json["temperature"] as? Int, 350)
    }

    func testProviderPresetNormalizedLocalURL() {
        let ollama = ProviderPreset.normalizedURL("localhost:11434", local: true)
        XCTAssertEqual(ollama?.absoluteString, "http://localhost:11434/v1")

        let lmstudio = ProviderPreset.normalizedURL("http://192.168.1.25:1234/", local: true)
        XCTAssertEqual(lmstudio?.absoluteString, "http://192.168.1.25:1234/v1")

        let cloud = ProviderPreset.normalizedURL("https://api.openai.com/v1/chat/completions", local: false)
        XCTAssertEqual(cloud?.absoluteString, "https://api.openai.com/v1")

        // Ollama's native API paths map to its OpenAI-compatible endpoint.
        XCTAssertEqual(ProviderPreset.normalizedURL("http://localhost:11434/api/chat", local: true)?.absoluteString,
                       "http://localhost:11434/v1")
        XCTAssertEqual(ProviderPreset.normalizedURL("127.0.0.1:11434/api", local: true)?.absoluteString,
                       "http://127.0.0.1:11434/v1")
        XCTAssertEqual(ProviderPreset.normalizedURL(" http://10.0.0.5:11434/v1/ ", local: true)?.absoluteString,
                       "http://10.0.0.5:11434/v1")
        XCTAssertNil(ProviderPreset.normalizedURL("http://", local: true))
    }

    func testLocalRunnerCrashHint() {
        let body = #"{"error":{"message":"mlx runner failed: panic: mlx: [metal::Device] Unable to load kernel vn_copyint64int32 (exit: exit status 2)"}}"#
        let text = AIError.http(500, body).errorDescription ?? ""
        XCTAssertTrue(text.contains("model crashed while loading"), text)
        XCTAssertFalse(text.contains("try again shortly"))
        XCTAssertTrue(AIError.http(503, "overloaded").errorDescription!.contains("try again shortly"))
    }

    func testTextSearchNumbers() {
        XCTAssertTrue(TextSearch.numbers(in: "11584").contains("11584"))
        XCTAssertTrue(TextSearch.numbers(in: "11S84").contains("11584"))      // S read for 5
        XCTAssertTrue(TextSearch.numbers(in: "115 84").contains("11584"))     // two groups
        XCTAssertTrue(TextSearch.numbers(in: "M-11584 RUN").contains("11584"))
        XCTAssertEqual(TextSearch.numbers(in: "BLUE SOLO"), [])               // words stay words

        func item(_ t: String, y: Double = 0.5) -> RecognizedText {
            RecognizedText(text: t, box: CGRect(x: 0.4, y: y, width: 0.2, height: 0.05), confidence: 0.9)
        }
        XCTAssertEqual(TextSearch.matches("11584", in: [item("I1584")]).first?.exact, true)
        XCTAssertEqual(TextSearch.matches("1158", in: [item("11584")]).first?.exact, false)  // partial
        XCTAssertTrue(TextSearch.matches("11584", in: [item("21584")]).isEmpty)
        XCTAssertTrue(TextSearch.matches("11584", in: [item("115", y: 0.4), item("84", y: 0.46)]).first?.exact == true)
        XCTAssertEqual(TextSearch.matches("berlin", in: [item("BERLIN MARATHON")]).count, 1)
        XCTAssertEqual(TextSearch.terms("11584, 2033; finish"), ["11584", "2033", "finish"])
    }

    /// Draws a bib and reads it back with Vision.
    func testTextRecognizerReadsBibNumber() throws {
        let w = 1600, h = 1000
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(gray: 0.35, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(.white); ctx.fill(CGRect(x: 900, y: 300, width: 360, height: 200))
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 110, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "11584", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)]))
        ctx.textPosition = CGPoint(x: 930, y: 360)
        CTLineDraw(line, ctx)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("bib-\(UUID().uuidString).png")
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        defer { try? FileManager.default.removeItem(at: url) }

        for thorough in [false, true] {
            let r = try XCTUnwrap(TextRecognizer.recognize(url: url, thorough: thorough))
            XCTAssertEqual(r.aspect, 1.6, accuracy: 0.01)
            let m = try XCTUnwrap(TextSearch.matches("11584", in: r.items).first, "read: \(r.items.map(\.text))")
            XCTAssertTrue(m.exact)
            // Box is on the right half, upper-middle (top-left origin).
            XCTAssertGreaterThan(m.item.box.midX, 0.55); XCTAssertLessThan(m.item.box.midY, 0.65)
        }
    }

    func testOriginalRecipeHasNoEdits() {
        let r = EditRecipe.original
        XCTAssertFalse(r.autoExposure)
        XCTAssertEqual(r.exposure, 0); XCTAssertEqual(r.autoTone, 0); XCTAssertEqual(r.style, .natural)
        XCTAssertNil(r.crop)
    }

    func testEXIFDateParserAndQualityScorerSuggestedCrop() {
        let ts = SceneAnalyzer.parseEXIFDate("2026:07:15 18:30:45", subsec: "25")
        XCTAssertNotNil(ts)

        var a = SceneAnalysis()
        a.subject = CGRect(x: 0.42, y: 0.40, width: 0.22, height: 0.25)
        let crop = QualityScorer.suggestedCrop(for: a)
        XCTAssertNotNil(crop)
        if let crop {
            XCTAssertGreaterThanOrEqual(crop.minX, 0)
            XCTAssertGreaterThanOrEqual(crop.minY, 0)
            XCTAssertLessThanOrEqual(crop.maxX, 1)
            XCTAssertLessThanOrEqual(crop.maxY, 1)
        }
    }

    func testXMPWriterAndReaderRoundTrip() {
        var r = EditRecipe()
        r.exposure = 0.45
        r.contrast = 12
        r.highlights = -35
        r.shadows = 25
        r.clarity = 20
        r.quarterTurns = 1
        r.straighten = 2.5
        r.crop = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)

        let xml = XMPWriter.xmp(r, autoExposure: 0)
        XCTAssertTrue(xml.contains("tiff:Orientation=\"6\""))
        XCTAssertTrue(xml.contains("crs:HasCrop=\"True\""))

        let parsed = XMPReader.parse(xmp: xml)
        XCTAssertNotNil(parsed?.recipe)
        XCTAssertEqual(parsed?.recipe?.exposure ?? 0, 0.45, accuracy: 0.01)
        XCTAssertEqual(parsed?.recipe?.highlights ?? 0, -35, accuracy: 0.5)
        XCTAssertEqual(parsed?.recipe?.shadows ?? 0, 25, accuracy: 0.5)
        XCTAssertEqual(parsed?.recipe?.straighten ?? 0, 2.5, accuracy: 0.05)
        XCTAssertNotNil(parsed?.recipe?.crop)
    }

    func testContactSheetRelativeHrefNoDoubleEncoding() {
        let base = URL(fileURLWithPath: "/Users/test/Photos/Edited", isDirectory: true)
        let img = URL(fileURLWithPath: "/Users/test/Photos/Edited/Sub Folder/IMG 01.jpg")
        let href = ContactSheet.relativeHref(from: base, to: img)
        XCTAssertEqual(href, "Sub%20Folder/IMG%2001.jpg")
        XCTAssertFalse(href.contains("%2520"))
    }

    func testBlurDetectorSharpnessAnisotropyAndPeaking() {
        let w = 128, h = 128
        var px = [UInt8](repeating: 40, count: w * h * 4)
        for y in 32..<96 {
            for x in 32..<96 {
                let v: UInt8 = ((x + y) % 2 == 0) ? 200 : 50
                let i = (y * w + x) * 4
                px[i] = v; px[i + 1] = v; px[i + 2] = v; px[i + 3] = 255
            }
        }
        let provider = CGDataProvider(data: Data(px) as CFData)!
        let cg = CGImage(
            width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )!
        let score = BlurDetector.sharpness(of: cg) ?? 0
        XCTAssertGreaterThan(score, 100)
        let regionScore = BlurDetector.sharpness(of: cg, in: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)) ?? 0
        XCTAssertGreaterThan(regionScore, 100)
        let aniso = BlurDetector.motionAnisotropy(of: cg)
        XCTAssertGreaterThanOrEqual(aniso, 1.0)
        XCTAssertNotNil(BlurDetector.focusPeakingOverlay(for: cg))
    }
}
