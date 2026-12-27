import XCTest
@testable import RawmanceCore

final class AppPathsTests: XCTestCase {
    private var base: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
    }
    override func tearDown() { try? fm.removeItem(at: base) }

    private func makeOldFolder() throws -> URL {
        let old = base.appendingPathComponent("BlurFinder")
        try fm.createDirectory(at: old.appendingPathComponent("align"), withIntermediateDirectories: true)
        try "session".write(to: old.appendingPathComponent("align/a.json"), atomically: true, encoding: .utf8)
        fm.createFile(atPath: old.appendingPathComponent("api-keys.json").path, contents: Data("{}".utf8),
                      attributes: [.posixPermissions: 0o600])
        return old
    }

    func testTestsNeverUseTheRealFolder() {
        XCTAssertFalse(AppPaths.support.path.contains("Application Support"))
    }

    func testCopiesOldDataAndKeepsTheOriginal() throws {
        let old = try makeOldFolder()
        let new = AppPaths.prepare(in: base)
        XCTAssertEqual(new.lastPathComponent, "Rawmance")
        XCTAssertEqual(try String(contentsOf: new.appendingPathComponent("align/a.json"), encoding: .utf8), "session")
        XCTAssertTrue(fm.fileExists(atPath: old.appendingPathComponent("align/a.json").path))
        let mode = try fm.attributesOfItem(atPath: new.appendingPathComponent("api-keys.json").path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: base.path).sorted(), ["BlurFinder", "Rawmance"])
    }

    func testNeverOverwritesNewData() throws {
        _ = try makeOldFolder()
        let new = base.appendingPathComponent("Rawmance")
        try fm.createDirectory(at: new, withIntermediateDirectories: true)
        try "newer".write(to: new.appendingPathComponent("presets.json"), atomically: true, encoding: .utf8)
        XCTAssertEqual(AppPaths.prepare(in: base), AppPaths.prepare(in: base))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: new.path), ["presets.json"])
    }

    func testFreshInstallCopiesNothing() throws {
        _ = AppPaths.prepare(in: base)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: base.path), [])
    }

    func testImportsOldSettingsOnceWithoutReplacingNewOnes() throws {
        let suite = "RawmanceTests.\(UUID().uuidString)"
        let d = try XCTUnwrap(UserDefaults(suiteName: suite)); defer { d.removePersistentDomain(forName: suite) }
        d.set(50, forKey: "threshold")
        AppPaths.importOldSettings(into: d, from: ["threshold": 30, "pageSize": 200])
        XCTAssertEqual(d.integer(forKey: "threshold"), 50)
        XCTAssertEqual(d.integer(forKey: "pageSize"), 200)
        AppPaths.importOldSettings(into: d, from: ["watermarkText": "late"])
        XCTAssertNil(d.string(forKey: "watermarkText"))
    }

    func testSidecarsFromBlurFinderAreStillOurs() throws {
        let raw = base.appendingPathComponent("IMG_1.CR3"), xmp = XMPWriter.sidecarURL(for: raw)
        try #"<x:xmpmeta x:xmptk="BlurFinder">"#.write(to: xmp, atomically: true, encoding: .utf8)
        guard case .written = XMPWriter.write(EditRecipe(), autoExposure: 0, for: raw) else { return XCTFail("not updated") }
        XCTAssertTrue(try String(contentsOf: xmp, encoding: .utf8).contains(#"x:xmptk="Rawmance""#))
        XCTAssertTrue(XMPWriter.removeOwn(for: raw))

        try #"<x:xmpmeta x:xmptk="Adobe XMP Core">"#.write(to: xmp, atomically: true, encoding: .utf8)
        guard case .skippedForeign = XMPWriter.write(EditRecipe(), autoExposure: 0, for: raw) else { return XCTFail("overwrote a foreign sidecar") }
        XCTAssertFalse(XMPWriter.removeOwn(for: raw))
    }
}
