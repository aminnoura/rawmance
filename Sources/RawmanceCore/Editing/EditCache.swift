import Foundation

/// Persistent cache for the editor, so nothing is analysed twice and no AI question is asked twice:
/// on-device analysis, AI recipes, AI critiques and export records per file.
/// Same validity rule as `ScoreCache`: an entry is used only while the file's size and
/// modification date are unchanged.
///
/// Stored in ~/Library/Application Support/Rawmance/edit-cache/ as 256 shard files; only shards
/// that changed are rewritten (the old single file was re-encoded whole on every change and pinned
/// a CPU core). The ~4 KB feature print of each photo (≈ 85 % of the cache) is not kept in memory:
/// it lives in its own small file under edit-cache/prints/ and is read only while grouping similar
/// shots, so 70 000 photos don't pin ~300 MB of RAM for the whole session.
public final class EditCache: @unchecked Sendable {
    public struct Entry: Codable, Sendable {
        public var size: Int
        public var modified: Double
        public var version: Int
        /// AI recipe and the provider/model it came from (reused only for the same provider/model).
        public var aiRecipeKey: String?
        /// Last export: output path + recipe fingerprint (skip re-exporting identical edits).
        public var exportPath: String?
        public var exportFingerprint: String?

        // The big values are boxed: stored inline, two optional recipes alone made every entry
        // ~2 KB even when empty, which for 70 000 photos was ~150 MB of mostly nothing.
        private var _analysis: Box<SceneAnalysis>?
        private var _aiRecipe: Box<EditRecipe>?
        private var _critique: Box<AICritique>?
        private var _exportRecipe: Box<EditRecipe>?
        private var _previousRecipe: Box<EditRecipe>?

        public var analysis: SceneAnalysis? {
            get { _analysis?.value } set { _analysis = newValue.map(Box.init) }
        }
        public var aiRecipe: EditRecipe? {
            get { _aiRecipe?.value } set { _aiRecipe = newValue.map(Box.init) }
        }
        public var critique: AICritique? {
            get { _critique?.value } set { _critique = newValue.map(Box.init) }
        }
        /// Recipe used for the last export, for the before/after view and re-editing.
        public var exportRecipe: EditRecipe? {
            get { _exportRecipe?.value } set { _exportRecipe = newValue.map(Box.init) }
        }
        /// The saved edit before the last one replaced or discarded it ("Restore Previous Edit").
        public var previousRecipe: EditRecipe? {
            get { _previousRecipe?.value } set { _previousRecipe = newValue.map(Box.init) }
        }

        public init(size: Int, modified: Double, version: Int, analysis: SceneAnalysis? = nil) {
            self.size = size
            self.modified = modified
            self.version = version
            self.analysis = analysis
        }

        enum CodingKeys: String, CodingKey {
            case size, modified, version, analysis, aiRecipe, aiRecipeKey, critique
            case exportPath, exportFingerprint, exportRecipe, previousRecipe
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            size = try c.decode(Int.self, forKey: .size)
            modified = try c.decode(Double.self, forKey: .modified)
            version = try c.decode(Int.self, forKey: .version)
            aiRecipeKey = try c.decodeIfPresent(String.self, forKey: .aiRecipeKey)
            exportPath = try c.decodeIfPresent(String.self, forKey: .exportPath)
            exportFingerprint = try c.decodeIfPresent(String.self, forKey: .exportFingerprint)
            analysis = try c.decodeIfPresent(SceneAnalysis.self, forKey: .analysis)
            aiRecipe = try c.decodeIfPresent(EditRecipe.self, forKey: .aiRecipe)
            critique = try c.decodeIfPresent(AICritique.self, forKey: .critique)
            exportRecipe = try c.decodeIfPresent(EditRecipe.self, forKey: .exportRecipe)
            previousRecipe = try? c.decodeIfPresent(EditRecipe.self, forKey: .previousRecipe)
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(size, forKey: .size)
            try c.encode(modified, forKey: .modified)
            try c.encode(version, forKey: .version)
            try c.encodeIfPresent(aiRecipeKey, forKey: .aiRecipeKey)
            try c.encodeIfPresent(exportPath, forKey: .exportPath)
            try c.encodeIfPresent(exportFingerprint, forKey: .exportFingerprint)
            try c.encodeIfPresent(analysis, forKey: .analysis)
            try c.encodeIfPresent(aiRecipe, forKey: .aiRecipe)
            try c.encodeIfPresent(critique, forKey: .critique)
            try c.encodeIfPresent(exportRecipe, forKey: .exportRecipe)
            try c.encodeIfPresent(previousRecipe, forKey: .previousRecipe)
        }
    }

    /// Immutable heap box (values are replaced, never mutated, so sharing is safe).
    final class Box<T: Sendable>: @unchecked Sendable {
        let value: T
        init(_ value: T) { self.value = value }
    }

    public static let shared = EditCache()
    /// Folder holding the shard files.
    public let directory: URL
    private let lock = NSLock()
    private let writeLock = NSLock()
    private var entries: [String: Entry] = [:]
    private var dirtyShards = Set<Int>()
    private var saveScheduled = false
    private let saveQueue = DispatchQueue(label: "Rawmance.EditCache.save", qos: .utility)
    static let shardCount = 256

    public static var defaultDirectory: URL {
        AppPaths.support.appendingPathComponent("edit-cache", isDirectory: true)
    }

    /// The pre-shard single-file cache; migrated on first launch, then removed.
    static var legacyFile: URL {
        defaultDirectory.deletingLastPathComponent().appendingPathComponent("edit-cache.plist")
    }

    public init(directory: URL = EditCache.defaultDirectory) {
        self.directory = directory
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: directory.path))?.filter { $0.hasSuffix(".plist") } ?? []
        if !names.isEmpty {
            // Decode shards in parallel: a large cache loads in a fraction of the time.
            // Feature prints still stored inside a shard (older versions) move to their own files.
            var parts = [[String: Entry]](repeating: [:], count: names.count)
            var migrated = [Bool](repeating: false, count: names.count)
            let dir = directory
            parts.withUnsafeMutableBufferPointer { buf in
                migrated.withUnsafeMutableBufferPointer { mig in
                    let out = buf, moved = mig
                    DispatchQueue.concurrentPerform(iterations: names.count) { i in
                        autoreleasepool {
                            guard let data = try? Data(contentsOf: dir.appendingPathComponent(names[i])),
                                  var d = try? PropertyListDecoder().decode([String: Entry].self, from: data) else { return }
                            d = d.filter { $0.value.version == SceneAnalyzer.version }
                            for (k, var e) in d where e.analysis?.featurePrint != nil {
                                Self.writePrint(e.analysis?.featurePrint, path: k, in: dir)
                                e.analysis?.featurePrint = nil
                                d[k] = e
                                moved[i] = true
                            }
                            out[i] = d
                        }
                    }
                }
            }
            entries.reserveCapacity(parts.reduce(0) { $0 + $1.count })
            for part in parts { entries.merge(part) { a, _ in a } }
            if migrated.contains(true) {
                dirtyShards = Set(0..<Self.shardCount)
                saveQueue.async { [weak self] in self?.save() }
            }
        } else if directory == Self.defaultDirectory, fm.fileExists(atPath: Self.legacyFile.path),
                  let data = try? Data(contentsOf: Self.legacyFile),
                  let decoded = try? PropertyListDecoder().decode([String: Entry].self, from: data) {
            entries = decoded.filter { $0.value.version == SceneAnalyzer.version }
            for (k, e) in entries where e.analysis?.featurePrint != nil {
                Self.writePrint(e.analysis?.featurePrint, path: k, in: directory)
                entries[k]?.analysis?.featurePrint = nil
            }
            dirtyShards = Set(0..<Self.shardCount)
            let legacy = Self.legacyFile
            saveQueue.async { [weak self] in
                guard let self else { return }
                self.save()
                // Remove the old file only once every shard is on disk.
                if self.lock.withLock({ self.dirtyShards.isEmpty }) { try? FileManager.default.removeItem(at: legacy) }
            }
        }
    }

    /// Stable shard for a path (FNV-1a; `hashValue` changes between launches).
    static func shard(_ path: String) -> Int {
        var h: UInt32 = 2166136261
        for b in path.utf8 { h = (h ^ UInt32(b)) &* 16777619 }
        return Int(h % UInt32(shardCount))
    }

    // MARK: Feature prints (on disk, not in memory)

    /// Stable 64-bit FNV-1a of a path, for the print's file name.
    static func hash64(_ path: String) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for b in path.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return h
    }

    static func printFile(path: String, in dir: URL) -> URL {
        dir.appendingPathComponent("prints", isDirectory: true)
            .appendingPathComponent(String(format: "%02x", shard(path)), isDirectory: true)
            .appendingPathComponent(String(format: "%016llx.fp", hash64(path)))
    }

    /// Writes (or, with nil, deletes) the feature print of `path`.
    static func writePrint(_ data: Data?, path: String, in dir: URL) {
        let file = printFile(path: path, in: dir)
        guard let data else { try? FileManager.default.removeItem(at: file); return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    /// Archived `VNFeaturePrintObservation` of `url`, while its analysis is still valid.
    public func featurePrint(for url: URL) -> Data? {
        guard entry(for: url)?.analysis != nil else { return nil }
        return try? Data(contentsOf: Self.printFile(path: url.path, in: directory))
    }

    static func fileInfo(_ url: URL) -> (Int, Double)? {
        guard let v = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else { return nil }
        return (v.fileSize ?? 0, v.contentModificationDate?.timeIntervalSince1970 ?? 0)
    }

    /// Valid entry for `url`, or nil if missing / the file changed.
    public func entry(for url: URL) -> Entry? {
        guard let (size, mod) = Self.fileInfo(url) else { return nil }
        return lock.withLock {
            guard let e = entries[url.path], e.size == size, abs(e.modified - mod) < 1 else { return nil }
            return e
        }
    }

    /// Updates (or creates) the entry for `url`.
    public func update(_ url: URL, _ change: (inout Entry) -> Void) {
        guard let (size, mod) = Self.fileInfo(url) else { return }
        let print: Data? = lock.withLock {
            var e = entries[url.path]
            if e == nil || e!.size != size || abs(e!.modified - mod) >= 1 {
                e = Entry(size: size, modified: mod, version: SceneAnalyzer.version)
            }
            change(&e!)
            // The feature print goes to its own file, not into memory.
            let p = e!.analysis?.featurePrint
            e!.analysis?.featurePrint = nil
            entries[url.path] = e
            markDirty(url.path)
            return p
        }
        if let print { Self.writePrint(print, path: url.path, in: directory) }
    }

    public func analysis(for url: URL) -> SceneAnalysis? { entry(for: url)?.analysis }

    /// True when the analysis's blur score comes from an older `BlurDetector`.
    public static func hasStaleSharpness(_ a: SceneAnalysis) -> Bool { a.sharpnessVersion != BlurDetector.version }

    /// True when the people part of the analysis is missing or from an older `PeopleAnalyzer`.
    public static func hasStalePeople(_ a: SceneAnalysis) -> Bool { a.peopleVersion != PeopleAnalyzer.version }

    /// True when part of the analysis needs redoing (done on its own, not a full re-analysis).
    public static func hasStaleParts(_ a: SceneAnalysis) -> Bool { hasStaleSharpness(a) || hasStalePeople(a) }

    /// Cached analysis, or analyse now (and cache).
    public func analyze(_ url: URL) -> SceneAnalysis? {
        if let a = analysis(for: url) {
            guard Self.hasStaleParts(a) else { return a }
            var b = a
            // Only parts changed since this was analysed: recompute just those.
            if Self.hasStaleSharpness(a), let s = AnalysisWorkerPool.shared.sharpness(url) {
                b.sharpness = s; b.sharpnessVersion = BlurDetector.version
            }
            if Self.hasStalePeople(a) {
                // Photos with no faces and no people scene get an empty result without decoding.
                if !a.mayHavePeople {
                    b.people = PeopleAnalysis(); b.peopleVersion = PeopleAnalyzer.version
                } else if let p = AnalysisWorkerPool.shared.people(url) {
                    b.people = p; b.peopleVersion = PeopleAnalyzer.version
                }
            }
            update(url) { $0.analysis = b }
            return b
        }
        // Decoded in a helper process when the app set one up (a decoder crash can't take the app down).
        guard var a = AnalysisWorkerPool.shared.analyze(url) else { return nil }
        update(url) { $0.analysis = a }
        a.featurePrint = nil // kept on disk; read with featurePrint(for:)
        return a
    }

    /// Forgets the analysis of these files (used by "Rescan Everything").
    public func forgetAnalysis(_ urls: [URL]) {
        lock.withLock {
            for u in urls where entries[u.path]?.analysis != nil {
                entries[u.path]?.analysis = nil
                markDirty(u.path)
            }
        }
        for u in urls { Self.writePrint(nil, path: u.path, in: directory) }
    }

    public func remove(_ urls: [URL]) {
        lock.withLock {
            for u in urls where entries.removeValue(forKey: u.path) != nil { markDirty(u.path) }
        }
        for u in urls { Self.writePrint(nil, path: u.path, in: directory) }
    }

    /// Removes cached entries for everything inside `folder` (or everything, if nil).
    public func clear(under folder: URL? = nil) {
        let removed: [String]? = lock.withLock {
            if let folder {
                let prefix = folder.path.hasSuffix("/") ? folder.path : folder.path + "/"
                let keysToRemove = entries.keys.filter { $0.hasPrefix(prefix) }
                for k in keysToRemove {
                    entries.removeValue(forKey: k)
                    dirtyShards.insert(Self.shard(k))
                }
                if !keysToRemove.isEmpty { scheduleSave() }
                return keysToRemove
            } else {
                entries.removeAll()
                dirtyShards = Set(0..<Self.shardCount)
                scheduleSave()
                return nil
            }
        }
        if let removed {
            for k in removed { Self.writePrint(nil, path: k, in: directory) }
        } else {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent("prints", isDirectory: true))
        }
    }

    public var count: Int { lock.withLock { entries.count } }

    /// Writes the shards that changed. Safe to call from any thread.
    public func save() {
        writeLock.withLock {
            let work: [(Int, [String: Entry])] = lock.withLock {
                saveScheduled = false
                guard !dirtyShards.isEmpty else { return [] }
                let shards = dirtyShards
                dirtyShards.removeAll()
                var buckets = Dictionary(uniqueKeysWithValues: shards.map { ($0, [String: Entry]()) })
                for (k, v) in entries {
                    let s = Self.shard(k)
                    if buckets[s] != nil { buckets[s]![k] = v }
                }
                return Array(buckets)
            }
            guard !work.isEmpty else { return }
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var failed: [Int] = []
            for (shard, part) in work {
                let file = directory.appendingPathComponent(String(format: "%02x.plist", shard))
                do {
                    if part.isEmpty {
                        try? FileManager.default.removeItem(at: file)
                    } else {
                        let enc = PropertyListEncoder(); enc.outputFormat = .binary
                        try enc.encode(part).write(to: file, options: .atomic)
                    }
                } catch {
                    failed.append(shard)
                }
            }
            if !failed.isEmpty { lock.withLock { dirtyShards.formUnion(failed) } } // retry next time
        }
    }

    /// Must be called with `lock` held.
    private func markDirty(_ path: String) {
        dirtyShards.insert(Self.shard(path))
        scheduleSave()
    }

    /// Must be called with `lock` held. Batches writes: at most one save every few seconds.
    private func scheduleSave() {
        guard !saveScheduled else { return }
        saveScheduled = true
        saveQueue.asyncAfter(deadline: .now() + 5) { [weak self] in self?.save() }
    }
}
