import XCTest
@testable import RawmanceCore

final class GalleryLookTests: XCTestCase {
    func testGalleryLooksAreListedAndHaveTables() {
        let looks = EditStyle.Family.gallery.styles
        XCTAssertEqual(looks.count, 6)
        for s in looks { XCTAssertNotNil(LookTable.spec(s), s.rawValue) }
        XCTAssertTrue(EditStyle.galleryMono.isMonochrome)
        XCTAssertFalse(EditStyle.galleryClean.isMonochrome)
    }

    func testGalleryLookSeparatesSubjectAndBackground() {
        var r = EditRecipe()
        RuleRecipes.applyStyle(.galleryClean, to: &r)
        XCTAssertTrue(r.advanced.exposeForFaces)
        XCTAssertEqual(r.subjectMask, 1)
        XCTAssertLessThan(r.backgroundHighlights, r.highlights)  // walls and art recovered more than faces
        XCTAssertEqual(r.subjectHighlights, 0)                   // faces keep their contrast
        XCTAssertGreaterThan(r.advanced.eyeLight, 0)
        XCTAssertGreaterThan(r.skinSmoothing, 0)
        XCTAssertTrue(r.advanced.exposeForFaces)
        XCTAssertFalse(r.autoExposure)                           // camera rendering is the baseline
        XCTAssertEqual(r.hslSaturation, GalleryLooks.skinSaturation)
        XCTAssertTrue(r.hasLocalAdjustments)
    }

    func testSpotlightRescueRecoversMore() {
        var a = EditRecipe(), b = EditRecipe()
        RuleRecipes.applyStyle(.galleryClean, to: &a)
        RuleRecipes.applyStyle(.gallerySpotlight, to: &b)
        XCTAssertLessThan(b.highlights, a.highlights)
        XCTAssertLessThan(b.backgroundHighlights, a.backgroundHighlights)
        XCTAssertGreaterThan(b.advanced.eyeLight, a.advanced.eyeLight)
    }

    func testSwitchingAwayRemovesTheLooksLocalSettings() {
        var r = EditRecipe()
        RuleRecipes.applyStyle(.galleryMoody, to: &r)
        XCTAssertNotEqual(r.backgroundExposure, 0)
        RuleRecipes.applyStyle(.vivid, to: &r)
        XCTAssertEqual(r.backgroundExposure, 0)
        XCTAssertEqual(r.subjectTemperature, 0)
        XCTAssertEqual(r.advanced.eyeLight, 0)
        XCTAssertEqual(r.skinSmoothing, 0)
        XCTAssertFalse(r.advanced.exposeForFaces)
        XCTAssertFalse(r.advanced.exposeForFaces)
        XCTAssertTrue(r.hslSaturation.isEmpty)
        XCTAssertEqual(r.tint, 0, accuracy: 1e-9)
    }

    func testSwitchingBetweenGalleryLooksAndBackIsStable() {
        var a = EditRecipe()
        RuleRecipes.applyStyle(.galleryClean, to: &a)
        var b = a
        RuleRecipes.applyStyle(.galleryWarm, to: &b)
        RuleRecipes.applyStyle(.galleryClean, to: &b)
        XCTAssertEqual(a, b)
    }

    func testHandMadeChangesAreKept() {
        var r = EditRecipe()
        r.hslSaturation = [0, 0, 0, 20, 0, 0, 0, 0]
        RuleRecipes.applyStyle(.galleryClean, to: &r)
        r.advanced.eyeLight = 70
        RuleRecipes.applyStyle(.natural, to: &r)
        XCTAssertEqual(r.advanced.eyeLight, 70)
        XCTAssertEqual(r.hslSaturation, [0, 0, 0, 20, 0, 0, 0, 0])
    }

    func testOldRecipesDecodeWithoutPortraitLight() throws {
        let json = #"{"chromaNR": 20}"#.data(using: .utf8)!
        let a = try JSONDecoder().decode(AdvancedSettings.self, from: json)
        XCTAssertEqual(a.chromaNR, 20)
        XCTAssertEqual(a.eyeLight, 0)
        XCTAssertFalse(a.exposeForFaces)
    }

    /// Chroma noise reduction must not paint a colour rim into dark pixels next to a bright colour
    /// (it used to leave red around skin on black clothes).
    func testChromaNoiseReductionLeavesNoRimOnDarkEdges() {
        let w = 200.0, h = 40.0
        let orange = CIImage(color: CIColor(red: 0.9, green: 0.45, blue: 0.25)).cropped(to: CGRect(x: 0, y: 0, width: w / 2, height: h))
        let black = CIImage(color: CIColor(red: 0.01, green: 0.01, blue: 0.01)).cropped(to: CGRect(x: w / 2, y: 0, width: w / 2, height: h))
        let img = orange.composited(over: black)
        var a = AdvancedSettings(); a.chromaNR = 60
        let out = PhotoRenderer.advancedPre(img, a, long: 4000, draft: false)
        // A pixel just inside the black side.
        var px = [Float](repeating: 0, count: 4)
        let ctx = CIContext(options: [.workingColorSpace: NSNull()])
        ctx.render(out, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: w / 2 + 3, y: h / 2, width: 1, height: 1),
                   format: .RGBAf, colorSpace: nil)
        XCTAssertLessThan(px[0], 0.06, "red bleeding into black: \(px)")
    }
}
