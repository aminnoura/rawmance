import Foundation
import CoreGraphics
import ImageIO

/// Creative LUTs imported by the user (.cube files, the format used by Lightroom, Resolve,
/// Final Cut, …). Stored in ~/Library/Application Support/Rawmance/LUTs; a recipe refers to one by name.
public enum LUTLibrary {
    public static var directory: URL {
        AppPaths.support.appendingPathComponent("LUTs", isDirectory: true)
    }

    public enum LUTError: LocalizedError {
        case unreadable(String), unsupported(String)
        public var errorDescription: String? {
            switch self {
            case .unreadable(let f): "Couldn't read \(f)"
            case .unsupported(let why): why
            }
        }
    }

    /// Names of the installed LUTs, sorted.
    public static func names() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension.lowercased() == "cube" }
            .map { $0.deletingPathExtension().lastPathComponent }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Image types accepted as HaldCLUTs (RawTherapee's film simulation format).
    public static let haldExtensions: Set<String> = ["png", "tif", "tiff"]

    /// Copies a .cube file into the library (after checking it parses), or converts a HaldCLUT image
    /// (e.g. RawTherapee's film simulation collection) to one. Returns its name.
    @discardableResult
    public static func importCube(from url: URL) throws -> String {
        if haldExtensions.contains(url.pathExtension.lowercased()) { return try importHald(from: url) }
        let text = try String(contentsOf: url, encoding: .utf8)
        _ = try parse(text, name: url.lastPathComponent)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = url.deletingPathExtension().lastPathComponent
        let dest = directory.appendingPathComponent(name + ".cube")
        if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
        try FileManager.default.copyItem(at: url, to: dest)
        lock.withLock { cache = cache.filter { !$0.key.hasPrefix(name + "#") } }
        return name
    }

    /// Converts a HaldCLUT image (level L: an L³ × L³ image holding an L²-sized cube, red fastest,
    /// rows top to bottom) into a .cube file in the library. Cubes larger than 64 are resampled.
    @discardableResult
    public static func importHald(from url: URL) throws -> String {
        let file = url.lastPathComponent
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { throw LUTError.unreadable(file) }
        let (n, rgb) = try haldCube(image, name: file)
        let m = min(n, 64)
        var lines = ["# Converted from HaldCLUT \(file)", "LUT_3D_SIZE \(m)"]
        lines.reserveCapacity(m * m * m + 2)
        func sample(_ r: Double, _ g: Double, _ b: Double) -> (Float, Float, Float) {
            // Trilinear lookup in the source cube.
            let x = r * Double(n - 1), y = g * Double(n - 1), z = b * Double(n - 1)
            let x0 = min(Int(x), n - 2), y0 = min(Int(y), n - 2), z0 = min(Int(z), n - 2)
            let fx = Float(x - Double(x0)), fy = Float(y - Double(y0)), fz = Float(z - Double(z0))
            var out: (Float, Float, Float) = (0, 0, 0)
            for dz in 0...1 { for dy in 0...1 { for dx in 0...1 {
                let w = (dx == 1 ? fx : 1 - fx) * (dy == 1 ? fy : 1 - fy) * (dz == 1 ? fz : 1 - fz)
                let i = ((z0 + dz) * n * n + (y0 + dy) * n + (x0 + dx)) * 3
                out.0 += w * rgb[i]; out.1 += w * rgb[i + 1]; out.2 += w * rgb[i + 2]
            } } }
            return out
        }
        for b in 0..<m {
            for g in 0..<m {
                for r in 0..<m {
                    let v: (Float, Float, Float)
                    if m == n {
                        let i = (b * n * n + g * n + r) * 3
                        v = (rgb[i], rgb[i + 1], rgb[i + 2])
                    } else {
                        v = sample(Double(r) / Double(m - 1), Double(g) / Double(m - 1), Double(b) / Double(m - 1))
                    }
                    lines.append(String(format: "%.5f %.5f %.5f", v.0, v.1, v.2))
                }
            }
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = url.deletingPathExtension().lastPathComponent
        let dest = directory.appendingPathComponent(name + ".cube")
        try (lines.joined(separator: "\n") + "\n").write(to: dest, atomically: true, encoding: .utf8)
        lock.withLock { cache = cache.filter { !$0.key.hasPrefix(name + "#") } }
        return name
    }

    /// The cube held in a HaldCLUT image: size and N³ RGB triples (red fastest), 0…1.
    static func haldCube(_ image: CGImage, name: String) throws -> (Int, [Float]) {
        let w = image.width, h = image.height
        // Level L: the image is L³ pixels square and holds an L² cube.
        let level = Int((pow(Double(w), 1.0 / 3)).rounded())
        guard w == h, level >= 2, level * level * level == w else {
            throw LUTError.unsupported("\(name) is not a HaldCLUT (a square image of 8, 27, 64, 125, 216, 343, 512, … pixels per side)")
        }
        let n = level * level
        var px = [UInt16](repeating: 0, count: w * h * 4)
        let ok = px.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 16, bytesPerRow: w * 8,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
            else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { throw LUTError.unreadable(name) }
        var rgb = [Float](repeating: 0, count: n * n * n * 3)
        for i in 0..<(n * n * n) {
            // Entry i is the i-th pixel in reading order (row 0 = top of the image).
            let p = i * 4
            rgb[i * 3] = Float(px[p]) / 65535
            rgb[i * 3 + 1] = Float(px[p + 1]) / 65535
            rgb[i * 3 + 2] = Float(px[p + 2]) / 65535
        }
        return (n, rgb)
    }

    public static func remove(_ name: String) {
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(name + ".cube"))
        lock.withLock { cache = cache.filter { !$0.key.hasPrefix(name + "#") } }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: (Int, Data)] = [:]

    /// Cube (dimension, RGBA float data) for `CIColorCubeWithColorSpace`, blended with the identity
    /// by `amount`. Nil if the LUT is missing or unreadable.
    static func cube(named name: String, amount: Double) -> (Int, Data)? {
        let a = (min(max(amount, 0), 1) * 20).rounded() / 20
        guard a > 0 else { return nil }
        let key = "\(name)#\(a)"
        if let c = lock.withLock({ cache[key] }) { return c }
        let url = directory.appendingPathComponent(name + ".cube")
        guard let text = try? String(contentsOf: url, encoding: .utf8),
              let (n, rgb) = try? parse(text, name: name) else { return nil }
        var values = [Float](repeating: 1, count: n * n * n * 4)
        var i = 0, j = 0
        for b in 0..<n {
            for g in 0..<n {
                for r in 0..<n {
                    let id = [Float(r), Float(g), Float(b)].map { $0 / Float(n - 1) }
                    for c in 0..<3 { values[i + c] = id[c] + (rgb[j + c] - id[c]) * Float(a) }
                    i += 4; j += 3
                }
            }
        }
        let result = (n, values.withUnsafeBufferPointer { Data(buffer: $0) })
        lock.withLock {
            if cache.count > 12 { cache.removeAll() }
            cache[key] = result
        }
        return result
    }

    /// Parses a .cube file: returns the size and N³ RGB triples (red fastest), normalised to 0…1.
    static func parse(_ text: String, name: String) throws -> (Int, [Float]) {
        var size = 0
        var lo: [Float] = [0, 0, 0], hi: [Float] = [1, 1, 1]
        var rgb: [Float] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            switch parts.first?.uppercased() {
            case "TITLE": continue
            case "LUT_1D_SIZE": throw LUTError.unsupported("\(name) is a 1D LUT; only 3D .cube LUTs are supported")
            case "LUT_3D_SIZE": size = Int(parts.dropFirst().first ?? "") ?? 0
            case "DOMAIN_MIN": lo = parts.dropFirst().compactMap { Float($0) }
            case "DOMAIN_MAX": hi = parts.dropFirst().compactMap { Float($0) }
            default:
                let v = parts.compactMap { Float($0) }
                if v.count == 3 { rgb += v }
            }
        }
        guard size >= 2, size <= 128, lo.count == 3, hi.count == 3 else { throw LUTError.unreadable(name) }
        guard rgb.count == size * size * size * 3 else {
            throw LUTError.unsupported("\(name): expected \(size * size * size) entries, found \(rgb.count / 3)")
        }
        for k in 0..<rgb.count {
            let c = k % 3
            rgb[k] = min(max((rgb[k] - lo[c]) / max(hi[c] - lo[c], 1e-6), 0), 1)
        }
        return (size, rgb)
    }
}
