import Foundation
import RawmanceCore

// Usage: blur-score [--json | --csv] [--no-cache] [--threshold N] <file-or-folder>...
// Prints "<score>\t<path>" sorted blurriest first (or JSON / CSV).
var args = Array(CommandLine.arguments.dropFirst())
func flag(_ name: String) -> Bool {
    guard let i = args.firstIndex(of: name) else { return false }
    args.remove(at: i)
    return true
}
func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let v = args[i + 1]
    args.removeSubrange(i...(i + 1))
    return v
}

let asJSON = flag("--json")
let asCSV = flag("--csv")
let noCache = flag("--no-cache")
let threshold = option("--threshold").flatMap(Double.init)

guard !args.isEmpty else {
    print("usage: blur-score [--json | --csv] [--no-cache] [--threshold N] <file-or-folder>...")
    exit(1)
}

var foundFiles: [FoundFile] = []
let exts = FileScanner.rawExtensions.union(FileScanner.otherImageExtensions)
for arg in args {
    let url = URL(fileURLWithPath: arg).standardizedFileURL
    var isDir: ObjCBool = false
    if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
        foundFiles += FileScanner.findImages(in: url, extensions: exts)
    } else if let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) {
        foundFiles.append(FoundFile(
            url: url,
            size: vals.fileSize ?? 0,
            modified: vals.contentModificationDate?.timeIntervalSince1970 ?? 0
        ))
    }
}

let cache = ScoreCache.shared
let (hits, misses) = noCache ? ([], foundFiles) : cache.partition(foundFiles)
var results: [(Double, String)] = hits.compactMap { f, entry in
    entry.score.map { ($0, f.url.path) }
}

if !misses.isEmpty {
    let lock = NSLock()
    DispatchQueue.concurrentPerform(iterations: misses.count) { i in
        let file = misses[i]
        let s = BlurDetector.sharpness(of: file.url)
        if !noCache { cache.store(file, score: s) }
        lock.withLock {
            if let s {
                results.append((s, file.url.path))
            } else {
                FileHandle.standardError.write("could not read \(file.url.path)\n".data(using: .utf8)!)
            }
        }
    }
    if !noCache { cache.save() }
}

var sorted = results.sorted { $0.0 < $1.0 }
if let threshold {
    sorted = sorted.filter { $0.0 < threshold }
}

if asJSON {
    struct Item: Encodable { let score: Double; let path: String; let blurry: Bool }
    let t = threshold ?? 30.0
    let items = sorted.map { Item(score: ($0.0 * 10).rounded() / 10, path: $0.1, blurry: $0.0 < t) }
    let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    if let data = try? enc.encode(items), let str = String(data: data, encoding: .utf8) {
        print(str)
    }
} else if asCSV {
    print("score,path")
    for (s, p) in sorted {
        let escaped = p.contains(",") || p.contains("\"") ? "\"\(p.replacingOccurrences(of: "\"", with: "\"\""))\"" : p
        print(String(format: "%.1f,%@", s, escaped))
    }
} else {
    for (s, p) in sorted {
        print(String(format: "%8.1f\t%@", s, p))
    }
}
