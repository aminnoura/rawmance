import Foundation

/// Lightroom-style triage flag.
public enum TriageFlag: String, Codable, Sendable, CaseIterable, Identifiable {
    case pick, reject
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .pick: "Picked"
        case .reject: "Rejected"
        }
    }
}

/// 5-colour workflow labels for organising a shoot.
public enum ColorLabel: String, Codable, Sendable, CaseIterable, Identifiable {
    case red, yellow, green, blue, purple
    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
    public var finderTagName: String { title }
}

/// Persistent cache of sharpness scores, so files that were already analyzed are not analyzed again.
///
/// Entries are keyed by file path and are only reused while the file's size and modification date
/// are unchanged (an edited or replaced file is re-analyzed automatically). The cache stores the raw
/// score, not a blurry/sharp verdict, so changing the threshold never needs a rescan. It also
/// remembers which images the user marked as "Keep", manual 1–10 ratings, triage flags and colour labels.
///
/// Stored at ~/Library/Application Support/Rawmance/score-cache.plist
public final class ScoreCache: @unchecked Sendable {
    public struct Entry: Codable, Sendable {
        public var size: Int
        public var modified: Double
        /// nil = file could not be decoded (cached too, so unreadable files aren't retried every scan).
        public var score: Double?
        public var kept: Bool
        public var version: Int
        /// Optional user override for the 1–10 rating.
        public var manualRating: Int?
        /// Optional Pick / Reject triage flag.
        public var flag: TriageFlag?
        /// Optional colour label.
        public var colorLabel: ColorLabel?

        public init(size: Int, modified: Double, score: Double?, kept: Bool, version: Int,
                    manualRating: Int? = nil, flag: TriageFlag? = nil, colorLabel: ColorLabel? = nil) {
            self.size = size
            self.modified = modified
            self.score = score
            self.kept = kept
            self.version = version
            self.manualRating = manualRating
            self.flag = flag
            self.colorLabel = colorLabel
        }
    }

    /// Scores from another algorithm version are recomputed (the entry, and its "Keep" mark, stay).
    public static var algorithmVersion: Int { BlurDetector.version }

    public static let shared = ScoreCache()

    public let fileURL: URL
    private let lock = NSLock()
    private let writeLock = NSLock()
    private var entries: [String: Entry] = [:]
    private var dirty = false
    private var saveScheduled = false
    private let saveQueue = DispatchQueue(label: "Rawmance.ScoreCache.save", qos: .utility)

    public static var defaultLocation: URL {
        AppPaths.support.appendingPathComponent("score-cache.plist")
    }

    public init(fileURL: URL = ScoreCache.defaultLocation) {
        self.fileURL = fileURL
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? PropertyListDecoder().decode([String: Entry].self, from: data) {
            entries = decoded // old-version scores are refreshed by the next scan; "Keep" marks survive
        }
    }

    public var count: Int { lock.withLock { entries.count } }

    /// Splits files into cache hits (unchanged since last analysis) and misses (need analysis).
    public func partition(_ files: [FoundFile]) -> (hits: [(FoundFile, Entry)], misses: [FoundFile]) {
        lock.withLock {
            var hits: [(FoundFile, Entry)] = []
            var misses: [FoundFile] = []
            hits.reserveCapacity(files.count)
            for f in files {
                if let e = entries[f.url.path],
                   e.version == Self.algorithmVersion, e.size == f.size, abs(e.modified - f.modified) < 1 {
                    hits.append((f, e))
                } else {
                    misses.append(f)
                }
            }
            return (hits, misses)
        }
    }

    /// Files the user marked "Keep" (unchanged since), including ones whose score is being refreshed.
    public func keptURLs(_ files: [FoundFile]) -> Set<URL> {
        lock.withLock {
            Set(files.filter { f in
                guard let e = entries[f.url.path] else { return false }
                return e.kept && e.size == f.size && abs(e.modified - f.modified) < 1
            }.map(\.url))
        }
    }

    /// User annotations (manual rating, flag, colour label) for `files` that are still unchanged on disk.
    public func userAnnotations(_ files: [FoundFile]) -> (ratings: [URL: Int], flags: [URL: TriageFlag], labels: [URL: ColorLabel]) {
        lock.withLock {
            var ratings: [URL: Int] = [:]
            var flags: [URL: TriageFlag] = [:]
            var labels: [URL: ColorLabel] = [:]
            for f in files {
                guard let e = entries[f.url.path], e.size == f.size, abs(e.modified - f.modified) < 1 else { continue }
                if let r = e.manualRating { ratings[f.url] = r }
                if let fl = e.flag { flags[f.url] = fl }
                if let cl = e.colorLabel { labels[f.url] = cl }
            }
            return (ratings, flags, labels)
        }
    }

    public func store(_ file: FoundFile, score: Double?) {
        lock.withLock {
            // Keep the user's "Keep" mark and annotations when only the score is being refreshed.
            let old = entries[file.url.path]
            let sameFile = old.map { $0.size == file.size && abs($0.modified - file.modified) < 1 } ?? false
            let kept = sameFile ? (old?.kept ?? false) : false
            entries[file.url.path] = Entry(
                size: file.size, modified: file.modified, score: score,
                kept: kept, version: Self.algorithmVersion,
                manualRating: sameFile ? old?.manualRating : nil,
                flag: sameFile ? old?.flag : nil,
                colorLabel: sameFile ? old?.colorLabel : nil
            )
            markDirty()
        }
    }

    public func setKept(_ kept: Bool, paths: [String]) {
        lock.withLock {
            for p in paths { entries[p]?.kept = kept }
            markDirty()
        }
    }

    public func setManualRating(_ rating: Int?, paths: [String]) {
        lock.withLock {
            for p in paths { entries[p]?.manualRating = rating }
            markDirty()
        }
    }

    public func setFlag(_ flag: TriageFlag?, paths: [String]) {
        lock.withLock {
            for p in paths {
                entries[p]?.flag = flag
                if flag == .pick { entries[p]?.kept = true }
            }
            markDirty()
        }
    }

    public func setColorLabel(_ label: ColorLabel?, paths: [String]) {
        lock.withLock {
            for p in paths { entries[p]?.colorLabel = label }
            markDirty()
        }
    }

    public func remove(paths: [String]) {
        lock.withLock {
            for p in paths { entries.removeValue(forKey: p) }
            markDirty()
        }
    }

    /// Removes cached entries for everything inside `folder` (or everything, if nil).
    public func clear(under folder: URL? = nil) {
        lock.withLock {
            if let folder {
                let prefix = folder.path.hasSuffix("/") ? folder.path : folder.path + "/"
                entries = entries.filter { !$0.key.hasPrefix(prefix) }
            } else {
                entries.removeAll()
            }
            markDirty()
        }
    }

    public func count(under folder: URL) -> Int {
        let prefix = folder.path.hasSuffix("/") ? folder.path : folder.path + "/"
        return lock.withLock { entries.keys.reduce(0) { $0 + ($1.hasPrefix(prefix) ? 1 : 0) } }
    }

    /// Writes the cache to disk now (if anything changed). Safe to call from any thread.
    public func save() {
        let snapshot: [String: Entry]? = lock.withLock {
            saveScheduled = false
            guard dirty else { return nil }
            dirty = false
            return entries
        }
        guard let snapshot else { return }
        writeLock.withLock {
            do {
                try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                let encoder = PropertyListEncoder()
                encoder.outputFormat = .binary
                try encoder.encode(snapshot).write(to: fileURL, options: .atomic)
            } catch {
                lock.withLock { dirty = true } // try again next time
            }
        }
    }

    /// Must be called with `lock` held. Batches writes: at most one save every few seconds.
    private func markDirty() {
        dirty = true
        guard !saveScheduled else { return }
        saveScheduled = true
        saveQueue.asyncAfter(deadline: .now() + 5) { [weak self] in self?.save() }
    }
}
