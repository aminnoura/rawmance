import XCTest
import CoreGraphics
import ImageIO
@testable import RawmanceCore

/// Behaviour that keeps huge folders (tens of thousands of photos) from crashing the app.
final class LargeLibraryTests: XCTestCase {
    private func makeJPEG(_ name: String = UUID().uuidString) throws -> URL {
        let w = 640, h = 480
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for y in stride(from: 0, to: h, by: 8) { for x in stride(from: 0, to: w, by: 8) {
            ctx.setFillColor(CGColor(gray: (x / 8 + y / 8) % 2 == 0 ? 0.1 : 0.9, alpha: 1))
            ctx.fill(CGRect(x: x, y: y, width: 8, height: 8))
        } }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).jpg")
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    /// A helper that dies (like a RAW decoder crash) costs that photo, never the caller.
    func testWorkerCrashIsSurvived() throws {
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("crash-\(UUID().uuidString).sh")
        try "#!/bin/sh\nkill -SEGV $$\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        defer { try? FileManager.default.removeItem(at: script) }
        let img = try makeJPEG(); defer { try? FileManager.default.removeItem(at: img) }

        let pool = AnalysisWorkerPool()
        pool.executable = script
        for _ in 0..<5 {
            XCTAssertNil(pool.analyze(img))
            XCTAssertNil(pool.sharpness(img))
        }
    }

    /// A helper that hangs is killed after the timeout.
    func testHungWorkerTimesOut() throws {
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("hang-\(UUID().uuidString).sh")
        try "#!/bin/sh\nsleep 60\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        defer { try? FileManager.default.removeItem(at: script) }
        let img = try makeJPEG(); defer { try? FileManager.default.removeItem(at: img) }

        let pool = AnalysisWorkerPool()
        pool.executable = script
        pool.timeout = 0.5
        let t = Date()
        XCTAssertNil(pool.sharpness(img))
        XCTAssertLessThan(Date().timeIntervalSince(t), 10)
    }

    /// The real helper (the app binary) gives the same answer as in-process analysis.
    func testRealWorkerMatchesInProcess() throws {
        let exe = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("Rawmance")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: exe.path), "build the Rawmance product first")
        let img = try makeJPEG(); defer { try? FileManager.default.removeItem(at: img) }

        let pool = AnalysisWorkerPool()
        pool.executable = exe
        pool.photosPerWorker = 2 // exercise recycling
        defer { pool.shutdown() }
        let local = try XCTUnwrap(SceneAnalyzer.analyze(url: img))
        for _ in 0..<3 {
            let remote = try XCTUnwrap(pool.analyze(img))
            XCTAssertEqual(remote.sharpness, local.sharpness, accuracy: 1e-6)
            XCTAssertEqual(remote.pixelWidth, 640)
            XCTAssertEqual(remote.featurePrint != nil, local.featurePrint != nil)
            XCTAssertEqual(try XCTUnwrap(pool.sharpness(img)), local.sharpness, accuracy: 1e-6)
        }
    }

    /// Feature prints are kept on disk, not in the in-memory cache, and still reach the grouper.
    func testFeaturePrintsLiveOnDisk() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ec-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = try makeJPEG(), b = try makeJPEG()
        defer { try? FileManager.default.removeItem(at: a); try? FileManager.default.removeItem(at: b) }

        let cache = EditCache(directory: dir)
        let aa = try XCTUnwrap(cache.analyze(a))
        let ab = try XCTUnwrap(cache.analyze(b))
        XCTAssertNil(aa.featurePrint)
        XCTAssertNil(cache.analysis(for: a)?.featurePrint)
        XCTAssertNotNil(cache.featurePrint(for: a))
        cache.save()

        // Reloaded from disk: still no print in memory, still available on request.
        let reloaded = EditCache(directory: dir)
        XCTAssertNil(reloaded.analysis(for: b)?.featurePrint)
        XCTAssertNotNil(reloaded.featurePrint(for: b))

        // Identical pictures, same moment: one burst when prints come from disk.
        var x = aa, y = ab
        x.captureDate = 1000; y.captureDate = 1001
        let urls = [a, b]
        XCTAssertEqual(SceneGrouper.bursts([x, y], prints: { reloaded.featurePrint(for: urls[$0]) }).count, 1)

        reloaded.remove([a])
        XCTAssertNil(reloaded.featurePrint(for: a))
        XCTAssertFalse(FileManager.default.fileExists(atPath: EditCache.printFile(path: a.path, in: dir).path))
    }

    /// Caches written by older versions (prints inside the shards) are migrated on load.
    func testInlinePrintsMigrate() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ec-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let img = try makeJPEG(); defer { try? FileManager.default.removeItem(at: img) }
        let a = try XCTUnwrap(SceneAnalyzer.analyze(url: img))
        let print = try XCTUnwrap(a.featurePrint)
        let v = try img.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let entry = EditCache.Entry(size: v.fileSize!, modified: v.contentModificationDate!.timeIntervalSince1970,
                                    version: SceneAnalyzer.version, analysis: a)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let enc = PropertyListEncoder(); enc.outputFormat = .binary
        try enc.encode([img.path: entry]).write(to: dir.appendingPathComponent(String(format: "%02x.plist", EditCache.shard(img.path))))

        let cache = EditCache(directory: dir)
        XCTAssertNil(cache.analysis(for: img)?.featurePrint)
        XCTAssertEqual(cache.featurePrint(for: img), print)
    }

    /// Stress run on a real folder: RAWMANCE_STRESS_DIR=/path [RAWMANCE_STRESS_COUNT=400] swift test --filter testStress
    func testStressRealFolder() throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["RAWMANCE_STRESS_DIR"] else { throw XCTSkip("set RAWMANCE_STRESS_DIR") }
        let exe = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("Rawmance")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: exe.path), "build the Rawmance product first")
        let n = Int(env["RAWMANCE_STRESS_COUNT"] ?? "") ?? 400
        var files = FileScanner.findImages(in: URL(fileURLWithPath: dir), extensions: FileScanner.rawExtensions).map(\.url)
        files = Array(files.shuffled().prefix(n))
        let pool = AnalysisWorkerPool()
        pool.executable = exe
        defer { pool.shutdown() }
        let failed = Locked(0), peak = Locked(0)
        let t = Date()
        DispatchQueue.concurrentPerform(iterations: files.count) { i in
            if pool.analyze(files[i]) == nil { failed.withLock { $0 += 1 } }
            let rss = Self.residentMB()
            peak.withLock { $0 = max($0, rss) }
        }
        print(String(format: "stress: %d photos in %.0fs, %d unreadable, peak app memory %d MB",
                     files.count, Date().timeIntervalSince(t), failed.withLock { $0 }, peak.withLock { $0 }))
        XCTAssertLessThan(failed.withLock { $0 }, max(1, files.count / 50))
    }

    static func residentMB() -> Int {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Int(info.resident_size / 1_048_576) : 0
    }
}

final class Locked<T>: @unchecked Sendable {
    private var value: T
    private let lock = NSLock()
    init(_ v: T) { value = v }
    func withLock<R>(_ f: (inout T) -> R) -> R { lock.withLock { f(&value) } }
}
