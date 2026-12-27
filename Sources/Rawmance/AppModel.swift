import AppKit
import RawmanceCore
import Observation

/// One scanned photo with everything the single scan found out about it.
struct ScannedImage: Identifiable, Hashable {
    let url: URL
    /// Sharpness (variance of Laplacian of the sharpest tile). Lower = blurrier.
    let score: Double
    /// 0…100 on-device quality score (valid once `analyzed`).
    var quality: Double = 0
    /// false while only the (cached) blur score is known and the full rating is still running.
    var analyzed = true
    var category: SceneCategory = .general
    /// What's good about it (for picks) …
    var strengths: [String] = []
    /// … and why it's probably useless (for "Not Good").
    var problems: [String] = []
    /// Smaller flaws ("1 of 4: eyes closed") that cost points but leave it a usable photo.
    var flaws: [String] = []
    /// Faces found, eyes closed, smiling, not ready (nil = not analysed for people yet).
    var people: PeopleAnalysis.Summary?
    var captureDate: Double?
    /// Best frame of its burst of near-identical shots.
    var bestOfBurst = true
    var burstSize = 1
    var burstID: Int?
    /// Extended metadata & focus diagnostics.
    var subjectSharpness: Double?
    var faceSharpness: Double?
    var motionAnisotropy: Double = 1.0
    var iso: Double?
    var exposureTime: Double?
    var fNumber: Double?
    var focalLength: Double?
    var camera: String?
    var lensModel: String?
    var labels: [String] = []
    var fileSize: Int = 0

    var id: URL { url }
    var name: String { url.lastPathComponent }

    func blurKind(threshold: Double) -> BlurKind {
        if score < threshold {
            let slowShutter = (exposureTime ?? 0) >= (1.0 / 80.0)
            if motionAnisotropy >= 1.42 || (slowShutter && motionAnisotropy >= 1.28) {
                return .motion
            }
            return .defocus
        }
        if let fs = faceSharpness, fs < threshold * 0.45 { return .softSubject }
        if let ss = subjectSharpness, ss < threshold * 0.42 { return .softSubject }
        return .sharp
    }
}

/// The group a photo falls in after the scan.
enum PhotoStatus: String, CaseIterable, Identifiable {
    case top, good, notGood, blurry, pending
    var id: String { rawValue }
    var title: String {
        switch self {
        case .top: "Top Pick"
        case .good: "Good"
        case .notGood: "Not Good"
        case .blurry: "Blurry"
        case .pending: "Rating…"
        }
    }
    var icon: String {
        switch self {
        case .top: "star.fill"
        case .good: "checkmark.circle"
        case .notGood: "hand.thumbsdown"
        case .blurry: "camera.metering.unknown"
        case .pending: "hourglass"
        }
    }
}

/// What the Review grid shows.
enum StatusFilter: String, CaseIterable, Identifiable {
    case all, top, good, notGood, blurry, rejects
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: "All"
        case .top: "★ Top Picks"
        case .good: "Good"
        case .notGood: "Not Good"
        case .blurry: "Blurry"
        case .rejects: "Not Good + Blurry"
        }
    }
    func matches(_ s: PhotoStatus) -> Bool {
        switch self {
        case .all: true
        case .top: s == .top
        case .good: s == .good
        case .notGood: s == .notGood
        case .blurry: s == .blurry
        case .rejects: s == .notGood || s == .blurry
        }
    }
}

enum SortOrder: String, CaseIterable, Identifiable {
    case ratingHigh, ratingLow, sharpnessHigh, sharpnessLow, time, name, iso, shutter, focalLength, fileSize
    var id: String { rawValue }
    var title: String {
        switch self {
        case .ratingHigh: "Best first"
        case .ratingLow: "Worst first"
        case .sharpnessHigh: "Sharpest first"
        case .sharpnessLow: "Blurriest first"
        case .time: "Capture time"
        case .name: "File name"
        case .iso: "ISO (high to low)"
        case .shutter: "Shutter speed"
        case .focalLength: "Focal length"
        case .fileSize: "File size"
        }
    }
}

enum ReportFormat: String, CaseIterable, Identifiable {
    case csv, json
    var id: String { rawValue }
}

@MainActor @Observable
final class AppModel {
    // Settings
    var folder: URL? {
        didSet {
            UserDefaults.standard.set(folder?.path, forKey: "lastFolder")
            if let folder { settings.addRecentFolder(folder) }
            if folder != oldValue {
                commitAllDeletes()
                loadEditList()
            }
        }
    }
    var threshold: Double = UserDefaults.standard.object(forKey: "threshold") as? Double ?? 30 {
        didSet { UserDefaults.standard.set(threshold, forKey: "threshold") }
    }
    // These live in Settings (⌘,) and are persisted there.
    let settings = SettingsStore.shared
    var includeNonRaw: Bool { get { settings.includeNonRaw } set { settings.includeNonRaw = newValue } }
    var trashSidecars: Bool { get { settings.trashSidecars } set { settings.trashSidecars = newValue } }
    var deletePermanently: Bool { get { settings.deletePermanently } set { settings.deletePermanently = newValue } }
    /// Parallel file reads. Keep low for spinning external hard drives, higher for SSDs.
    var parallelReads: Int { get { settings.parallelReads } set { settings.parallelReads = newValue } }

    enum Mode: String, CaseIterable, Identifiable {
        case review, edit, search, align
        var id: String { rawValue }
        var title: String {
            switch self {
            case .review: "Review & Rank"
            case .edit: "Auto Edit"
            case .search: "Search"
            case .align: "Align"
            }
        }
        var icon: String {
            switch self {
            case .review: "square.grid.3x3.square"
            case .edit: "wand.and.stars"
            case .search: "text.magnifyingglass"
            case .align: "scope"
            }
        }
    }
    var mode: Mode = .review
    /// "Align on This Object…": the photo to box the object in, and the photos to look in (nil = all).
    struct AlignRequest: Equatable { var url: URL; var scope: [URL]? }
    var alignRequest: AlignRequest?

    // Review filters
    var statusFilter: StatusFilter = .all
    var minRating = 1
    var maxRating = 10
    /// nil = all scene types.
    var categoryFilter: SceneCategory?
    /// nil = all colour labels.
    var colorFilter: ColorLabel?
    /// Live search query matching filename, camera, lens, scene labels, or reasons.
    var searchText: String = ""
    /// Optional burst ID to inspect a single burst of similar shots.
    var burstFilter: Int?
    /// nil = all photos; otherwise only photos with people matching it.
    var peopleFilter: PeopleFilter?
    // MARK: Auto Edit list
    /// Photos the user sent to the Auto Edit tab (right-click → Auto Edit in Review), in the order
    /// added. Starts empty; remembered per folder.
    private(set) var editList: [URL] = [] { didSet { editListVersion &+= 1 } }
    private(set) var editListVersion = 0
    @ObservationIgnored private var editMemo: (key: String, list: [ScannedImage])?

    /// The Auto Edit tab's photos, with their scan data when the scan has it.
    var editPhotos: [ScannedImage] {
        let key = "\(resultsVersion)|\(editListVersion)"
        if let m = editMemo, m.key == key { return m.list }
        let byURL = Dictionary(results.map { ($0.url, $0) }, uniquingKeysWith: { a, _ in a })
        let list = editList.map { byURL[$0] ?? ScannedImage(url: $0, score: 0, analyzed: false) }
        editMemo = (key, list)
        return list
    }

    func addToEdit(_ urls: [URL]) {
        let have = Set(editList)
        var seen = Set<URL>()
        let new = urls.filter { !have.contains($0) && seen.insert($0).inserted }
        guard !new.isEmpty else { return }
        editList.append(contentsOf: new)
        editMemo = nil
        saveEditList()
    }

    func removeFromEdit(_ urls: [URL]) {
        let drop = Set(urls)
        editList.removeAll { drop.contains($0) }
        editMemo = nil
        saveEditList()
    }

    private var editListKey: String? { folder.map { "editList.\($0.path)" } }

    private func saveEditList() {
        guard let k = editListKey else { return }
        UserDefaults.standard.set(editList.map(\.path), forKey: k)
    }

    private func loadEditList() {
        editMemo = nil
        guard let k = editListKey, let paths = UserDefaults.standard.stringArray(forKey: k) else { editList = []; return }
        let fm = FileManager.default
        editList = paths.filter { fm.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    /// Photo the Auto Edit tab should scroll to when it opens (set by "Auto Edit" in the review grid).
    var editFocus: URL?
    var sortOrder: SortOrder = .ratingHigh

    // Scan state
    private(set) var results: [ScannedImage] = [] { didSet { resultsVersion &+= 1 } }
    private(set) var kept: Set<URL> = [] { didSet { resultsVersion &+= 1 } }
    private(set) var manualRatings: [URL: Int] = [:] { didSet { resultsVersion &+= 1 } }
    private(set) var flags: [URL: TriageFlag] = [:] { didSet { resultsVersion &+= 1 } }
    private(set) var colorLabels: [URL: ColorLabel] = [:] { didSet { resultsVersion &+= 1 } }
    /// Bumped on every change to results/kept/annotations; keys the memoised filtered list and counts.
    private(set) var resultsVersion = 0
    @ObservationIgnored private var filteredMemo: (key: String, list: [ScannedImage])?
    @ObservationIgnored private var countsMemo: (key: String, counts: [PhotoStatus: Int])?
    /// Photos whose full rating is still running.
    private(set) var pendingCount = 0
    private(set) var isScanning = false
    private(set) var isListingFiles = false
    private(set) var isGrouping = false
    private(set) var filesListed = 0
    private(set) var totalFiles = 0
    private(set) var processed = 0
    private(set) var unreadable = 0
    /// Files whose analysis came from the cache in the current scan.
    private(set) var fromCache = 0
    /// Files that are new/changed and need analysis in the current scan.
    private(set) var toAnalyze = 0
    private var scanTask: Task<Void, Never>?
    let cache = ScoreCache.shared
    let editCache = EditCache.shared

    // Alerts
    var errorMessage: String?
    /// Files that could not be moved to the Trash (e.g. on volumes without Trash support).
    var untrashable: [URL] = []

    init() {
        if let path = UserDefaults.standard.string(forKey: "lastFolder"),
           FileManager.default.fileExists(atPath: path) {
            folder = URL(fileURLWithPath: path)
        }
        loadEditList() // didSet doesn't run during init
    }

    // MARK: - Rating & status

    func isBlurry(_ i: ScannedImage) -> Bool {
        i.score < threshold && !kept.contains(i.url) && flags[i.url] != .pick
    }

    /// 1…10, or 0 = not rated yet. User manual overrides win; otherwise blurry photos are capped at 1–3.
    func rating(_ i: ScannedImage) -> Int {
        if let manual = manualRatings[i.url] { return manual }
        let blur: Int? = isBlurry(i) ? { let ratio = i.score / max(threshold, 1); return ratio < 0.35 ? 1 : ratio < 0.7 ? 2 : 3 }() : nil
        guard i.analyzed else { return blur ?? 0 }
        let r = QualityScorer.rating(quality: i.quality)
        return blur.map { min(r, $0) } ?? r
    }

    func status(_ i: ScannedImage) -> PhotoStatus {
        if flags[i.url] == .reject { return .notGood }
        if isBlurry(i) { return .blurry }
        if !i.analyzed { return .pending }
        let r = rating(i)
        if !kept.contains(i.url) && flags[i.url] != .pick, !i.problems.isEmpty || r <= 2 { return .notGood }
        if (i.bestOfBurst || manualRatings[i.url] != nil || flags[i.url] == .pick), r >= QualityScorer.topPickRating { return .top }
        return .good
    }

    /// Short explanation for a card.
    func reason(_ i: ScannedImage) -> String {
        if flags[i.url] == .reject { return "Marked as Rejected (X)" }
        switch status(i) {
        case .blurry:
            let kind = i.blurKind(threshold: threshold)
            return "\(kind.title) (sharpness \(Int(i.score)))"
        case .pending: return "Rating in progress…"
        case .notGood: return (i.problems.isEmpty ? ["weak overall"] : i.problems).joined(separator: ", ").capitalizedFirst
        default:
            var r = i.strengths
            // Flaws first: "1 of 4: eyes closed" matters more than what's good.
            r.insert(contentsOf: i.flaws.prefix(2), at: 0)
            if flags[i.url] == .pick { r.insert("picked", at: 0) }
            if i.burstSize > 1 && i.bestOfBurst { r.insert("best of \(i.burstSize) similar shots", at: 0) }
            if i.burstSize > 1 && !i.bestOfBurst { r.insert("a similar shot is better", at: 0) }
            return r.prefix(3).joined(separator: ", ").capitalizedFirst
        }
    }

    private var memoKey: String {
        "\(resultsVersion)|\(threshold)|\(statusFilter.rawValue)|\(minRating)|\(maxRating)|\(categoryFilter?.rawValue ?? "-")|\(colorFilter?.rawValue ?? "-")|\(burstFilter.map(String.init) ?? "-")|\(searchText)|\(sortOrder.rawValue)|\(peopleFilter?.rawValue ?? "-")"
    }

    func matchesSearch(_ i: ScannedImage, query q: String) -> Bool {
        guard !q.isEmpty else { return true }
        if i.name.localizedCaseInsensitiveContains(q) { return true }
        if i.category.title.localizedCaseInsensitiveContains(q) { return true }
        if let cam = i.camera, cam.localizedCaseInsensitiveContains(q) { return true }
        if let lens = i.lensModel, lens.localizedCaseInsensitiveContains(q) { return true }
        if i.labels.contains(where: { $0.localizedCaseInsensitiveContains(q) }) { return true }
        if i.strengths.contains(where: { $0.localizedCaseInsensitiveContains(q) }) { return true }
        if i.problems.contains(where: { $0.localizedCaseInsensitiveContains(q) }) { return true }
        if i.flaws.contains(where: { $0.localizedCaseInsensitiveContains(q) }) { return true }
        if let c = colorLabels[i.url], c.title.localizedCaseInsensitiveContains(q) { return true }
        return false
    }

    /// Photos matching the current filters, sorted. Memoised: thousands of photos are only
    /// re-filtered when something relevant changed.
    var filtered: [ScannedImage] {
        let key = memoKey
        if let m = filteredMemo, m.key == key { return m.list }
        let fullRange = minRating == 1 && maxRating == 10
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        var list: [(ScannedImage, Int)] = []
        list.reserveCapacity(results.count)
        for i in results {
            let r = rating(i)
            guard r == 0 ? fullRange : (r >= minRating && r <= maxRating) else { continue }
            guard categoryFilter == nil || (i.analyzed && i.category == categoryFilter) else { continue }
            guard colorFilter == nil || colorLabels[i.url] == colorFilter else { continue }
            guard burstFilter == nil || i.burstID == burstFilter else { continue }
            guard peopleFilter?.matches(i.people) ?? true else { continue }
            guard statusFilter.matches(status(i)) else { continue }
            guard matchesSearch(i, query: q) else { continue }
            list.append((i, r))
        }
        let sorted: [ScannedImage]
        switch sortOrder {
        case .ratingHigh: sorted = list.sorted { ($0.1, $0.0.quality) > ($1.1, $1.0.quality) }.map(\.0)
        case .ratingLow: sorted = list.sorted { ($0.1, $0.0.quality, $0.0.score) < ($1.1, $1.0.quality, $1.0.score) }.map(\.0)
        case .sharpnessHigh: sorted = list.map(\.0).sorted { ($0.score, $0.quality) > ($1.score, $1.quality) }
        case .sharpnessLow: sorted = list.map(\.0).sorted { ($0.score, $0.quality) < ($1.score, $1.quality) }
        case .time: sorted = list.map(\.0).sorted { ($0.captureDate ?? 0, $0.name) < ($1.captureDate ?? 0, $1.name) }
        case .name: sorted = list.map(\.0).sorted { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
        case .iso: sorted = list.map(\.0).sorted { ($0.iso ?? 0, $0.name) > ($1.iso ?? 0, $1.name) }
        case .shutter: sorted = list.map(\.0).sorted { ($0.exposureTime ?? 999, $0.name) < ($1.exposureTime ?? 999, $1.name) }
        case .focalLength: sorted = list.map(\.0).sorted { ($0.focalLength ?? 0, $0.name) > ($1.focalLength ?? 0, $1.name) }
        case .fileSize: sorted = list.map(\.0).sorted { ($0.fileSize, $0.name) > ($1.fileSize, $1.name) }
        }
        filteredMemo = (key, sorted)
        return sorted
    }

    /// Counts per status (for the filter bar).
    var statusCounts: [PhotoStatus: Int] {
        let key = "\(resultsVersion)|\(threshold)"
        if let m = countsMemo, m.key == key { return m.counts }
        var c: [PhotoStatus: Int] = [:]
        for i in results { c[status(i), default: 0] += 1 }
        countsMemo = (key, c)
        return c
    }

    /// Photos worth editing (everything that isn't blurry or not good), in folder order.
    /// Memoised like `filtered`: the Auto Edit grid reads this on every redraw, and a fresh
    /// filter + localized sort of thousands of paths each time froze the app.
    var sharp: [ScannedImage] {
        let key = "\(resultsVersion)|\(threshold)"
        if let m = sharpMemo, m.key == key { return m.list }
        let list = results.filter { [.top, .good].contains(status($0)) }
            .sorted { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
        sharpMemo = (key, list)
        return list
    }
    @ObservationIgnored private var sharpMemo: (key: String, list: [ScannedImage])?

    var categoriesFound: [SceneCategory] {
        let present = Set(results.map(\.category))
        return SceneCategory.allCases.filter(present.contains)
    }

    // MARK: - Folder & scanning

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose a folder to scan, rate and sort"
        if let folder { panel.directoryURL = folder }
        if panel.runModal() == .OK, let url = panel.url {
            folder = url
            startScan()
        }
    }

    /// One scan does everything: sharpness, scene, quality rating, problems and bursts.
    /// Files analysed before (and unchanged since) come from the cache; `ignoreCache` redoes all.
    func startScan(ignoreCache: Bool = false) {
        guard let folder else { return }
        commitAllDeletes()
        scanTask?.cancel()
        results = []
        kept = []
        manualRatings = [:]
        flags = [:]
        colorLabels = [:]
        burstFilter = nil
        processed = 0
        unreadable = 0
        totalFiles = 0
        filesListed = 0
        fromCache = 0
        toAnalyze = 0
        isScanning = true
        isListingFiles = true
        isGrouping = false
        pendingCount = 0

        var exts = FileScanner.rawExtensions
        if includeNonRaw { exts.formUnion(FileScanner.otherImageExtensions) }
        let width = max(1, parallelReads)
        let cache = self.cache
        let editCache = self.editCache

        scanTask = Task {
            let files = await Task.detached(priority: .userInitiated) { [weak self] in
                FileScanner.findImages(
                    in: folder, extensions: exts, skipFolderNames: ["Edited"],
                    isCancelled: { Task.isCancelled },
                    progress: { n in Task { @MainActor in self?.filesListed = n } }
                )
            }.value
            guard !Task.isCancelled else { return }
            isListingFiles = false
            totalFiles = files.count

            // Phase 1 (instant): everything already known from the caches — blur scores from
            // earlier scans, full ratings from earlier analyses. Blurry works right away.
            let (hits, misses) = await Task.detached { cache.partition(files) }.value
            let keptURLs = await Task.detached { cache.keptURLs(files) }.value
            let annotations = await Task.detached { cache.userAnnotations(files) }.value
            kept = keptURLs
            manualRatings = annotations.ratings
            flags = annotations.flags
            colorLabels = annotations.labels
            if ignoreCache { editCache.forgetAnalysis(files.map(\.url)) }
            let known: [(FoundFile, Double?, SceneAnalysis?)] = await Task.detached(priority: .userInitiated) {
                let scores = Dictionary(hits.map { ($0.0.url, $0.1.score) }, uniquingKeysWith: { a, _ in a })
                return files.map { f in (f, ignoreCache ? nil : scores[f.url] ?? nil, ignoreCache ? nil : editCache.analysis(for: f.url)) }
            }.value
            guard !Task.isCancelled else { return }
            var initial: [ScannedImage] = []
            var todo: [FoundFile] = []
            for (f, score, analysis) in known {
                if let analysis {
                    initial.append(Self.makeImage(f.url, analysis, fileSize: f.size))
                    // Shown right away; its blur score is refreshed in the background.
                    if EditCache.hasStaleParts(analysis) { todo.append(f) }
                } else {
                    if let score { initial.append(ScannedImage(url: f.url, score: score, analyzed: false, fileSize: f.size)) }
                    todo.append(f)
                }
            }
            results = initial
            fromCache = files.count - todo.count
            toAnalyze = todo.count
            processed = fromCache
            pendingCount = todo.count
            // Photos already listed when the scan started. If one of them is missing at flush
            // time, the user deleted it meanwhile, so it must not come back.
            let listedAtStart = Set(initial.map(\.url))
            let missSet = Set(misses.map(\.url))

            // Phase 2 (background): full on-device rating of everything not analysed yet.
            // Decoding runs in helper processes (AnalysisWorkerPool), so a RAW decoder crash costs
            // one photo, not the app. The UI is refreshed at most twice a second, less often on
            // huge folders: every refresh copies the list and re-sorts the grid.
            await withTaskGroup(of: (FoundFile, SceneAnalysis?).self) { group in
                var iterator = todo.makeIterator()
                for _ in 0..<width {
                    guard let f = iterator.next() else { break }
                    group.addTask { await Self.analyze(f) }
                }
                var pending: [(FoundFile, SceneAnalysis?)] = []
                var lastFlush = Date()
                @MainActor func flush() {
                    guard !pending.isEmpty else { return }
                    for (file, analysis) in pending where missSet.contains(file.url) || ignoreCache {
                        cache.store(file, score: analysis?.sharpness)
                    }
                    // A newer scan (or a folder change) has reset `results`: don't touch them.
                    if Task.isCancelled { pending.removeAll(); return }
                    // `results` can change between flushes (deletes, undo), so positions are
                    // looked up fresh every time instead of being remembered.
                    var updated = results
                    var index = Dictionary(updated.enumerated().map { ($1.url, $0) }, uniquingKeysWith: { a, _ in a })
                    for (file, analysis) in pending {
                        guard let a = analysis else { unreadable += 1; continue }
                        let img = Self.makeImage(file.url, a, fileSize: file.size)
                        if let i = index[file.url] {
                            updated[i] = img
                        } else if !listedAtStart.contains(file.url) {
                            index[file.url] = updated.count
                            updated.append(img)
                        }
                    }
                    processed += pending.count
                    pendingCount -= pending.count
                    pending.removeAll()
                    results = updated
                    lastFlush = Date()
                }
                for await item in group {
                    pending.append(item)
                    if Task.isCancelled { group.cancelAll(); break }
                    if let f = iterator.next() { group.addTask { await Self.analyze(f) } }
                    let interval = results.count > 20_000 ? 3.0 : results.count > 5_000 ? 1.5 : 0.5
                    if Date().timeIntervalSince(lastFlush) > interval { flush() }
                }
                flush()
            }
            guard !Task.isCancelled else { return }

            // Bursts: only the best frame of near-identical shots can be a Top Pick.
            isGrouping = true
            let urls = results.map(\.url)
            let bursts = await Task.detached(priority: .userInitiated) { () -> [[Int]] in
                let validPairs: [(Int, SceneAnalysis)] = urls.enumerated().compactMap { idx, u in
                    editCache.analysis(for: u).map { (idx, $0) }
                }
                guard !validPairs.isEmpty else { return [] }
                // Feature prints are read from disk a few at a time, not all loaded up front.
                let grouped = SceneGrouper.bursts(validPairs.map(\.1),
                                                  prints: { editCache.featurePrint(for: urls[validPairs[$0].0]) })
                return grouped.map { g in g.map { validPairs[$0].0 } }
            }.value
            guard !Task.isCancelled else { return }
            // `results` may have changed while grouping ran (deletes, undo): map by URL, not position.
            var updated = results
            let pos = Dictionary(updated.enumerated().map { ($1.url, $0) }, uniquingKeysWith: { a, _ in a })
            for (bIndex, b) in bursts.enumerated() {
                let members = b.compactMap { $0 < urls.count ? pos[urls[$0]] : nil }
                guard let best = members.max(by: { updated[$0].quality < updated[$1].quality }) else { continue }
                for i in members {
                    updated[i].burstSize = members.count
                    updated[i].bestOfBurst = (i == best)
                    updated[i].burstID = members.count > 1 ? bIndex : nil
                }
            }
            results = updated
            isGrouping = false
            isScanning = false
            if settings.syncFinderTags { applyFinderTags() }
            await Task.detached { cache.save(); editCache.save() }.value
        }
    }

    func stopScan() {
        scanTask?.cancel()
        isScanning = false
        isListingFiles = false
        isGrouping = false
        let cache = self.cache, editCache = self.editCache
        Task.detached { cache.save(); editCache.save() }
    }

    @concurrent
    nonisolated private static func analyze(_ file: FoundFile) async -> (FoundFile, SceneAnalysis?) {
        (file, EditCache.shared.analyze(file.url))
    }

    nonisolated private static func makeImage(_ url: URL, _ a: SceneAnalysis, fileSize: Int = 0) -> ScannedImage {
        let q = QualityScorer.score(a)
        let sz = fileSize > 0 ? fileSize : ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        return ScannedImage(
            url: url, score: a.sharpness, quality: q.score, category: a.category,
            strengths: q.reasons, problems: QualityScorer.problems(a), flaws: q.flaws,
            people: a.people.map { $0.summary(blurThreshold: 30) }, captureDate: a.captureDate,
            subjectSharpness: a.subjectSharpness, faceSharpness: a.faceSharpness,
            motionAnisotropy: a.motionAnisotropy, iso: a.iso, exposureTime: a.exposureTime,
            fNumber: a.fNumber, focalLength: a.focalLength, camera: a.camera,
            lensModel: a.lensModel, labels: a.topLabels, fileSize: sz
        )
    }

    // MARK: - Cache

    /// Forgets cached scores and analyses for the current folder, then rescans it from scratch.
    func clearCacheForFolderAndRescan() {
        guard let folder else { return }
        cache.clear(under: folder)
        editCache.clear(under: folder)
        MaskMaker.clear()
        startScan(ignoreCache: true)
    }

    func clearEntireCache() {
        cache.clear()
        cache.save()
        editCache.clear()
        editCache.save()
        MaskMaker.clear()
    }

    var cachedCount: Int { cache.count }

    // MARK: - Actions & Triage Annotations

    /// "It's fine": moves blurry / not-good photos to Good (remembered across scans).
    func keep(_ items: [ScannedImage]) {
        let urls = items.map(\.url)
        kept.formUnion(urls)
        for u in urls where flags[u] == .reject { flags.removeValue(forKey: u) }
        cache.setKept(true, paths: urls.map(\.path))
        if settings.syncFinderTags { applyFinderTags(to: items) }
    }

    func resetKept() {
        cache.setKept(false, paths: kept.map(\.path))
        kept.removeAll()
    }

    /// Sets or clears a manual 1–10 rating override on `items`.
    func setManualRating(_ rating: Int?, for items: [ScannedImage]) {
        let clamped = rating.map { min(max($0, 1), 10) }
        for i in items {
            if let clamped { manualRatings[i.url] = clamped }
            else { manualRatings.removeValue(forKey: i.url) }
        }
        cache.setManualRating(clamped, paths: items.map(\.url.path))
        if settings.syncFinderTags { applyFinderTags(to: items) }
    }

    /// Lightroom-style triage: Pick (P), Reject (X) or Unflag (U = nil).
    func setFlag(_ flag: TriageFlag?, for items: [ScannedImage]) {
        let urls = items.map(\.url)
        for u in urls {
            if let flag {
                flags[u] = flag
                if flag == .pick { kept.insert(u) }
            } else {
                flags.removeValue(forKey: u)
            }
        }
        cache.setFlag(flag, paths: urls.map(\.path))
        if settings.syncFinderTags { applyFinderTags(to: items) }
    }

    /// Sets or clears a 5-colour workflow label on `items`.
    func setColorLabel(_ label: ColorLabel?, for items: [ScannedImage]) {
        for i in items {
            if let label { colorLabels[i.url] = label }
            else { colorLabels.removeValue(forKey: i.url) }
        }
        cache.setColorLabel(label, paths: items.map(\.url.path))
        if settings.syncFinderTags { applyFinderTags(to: items) }
    }

    /// Deletes all non-winner frames from multi-frame bursts in `list`.
    func nonBestBurstFrames(in list: [ScannedImage]) -> [ScannedImage] {
        list.filter { $0.burstSize > 1 && !$0.bestOfBurst && !kept.contains($0.url) && flags[$0.url] != .pick }
    }

    /// Imports ratings, flags, colour labels and recipes from existing `.xmp` sidecar files.
    @discardableResult
    func importXMPSidecars(for items: [ScannedImage]? = nil) -> Int {
        let targets = items ?? results
        var count = 0
        for item in targets {
            guard let sidecar = XMPReader.read(for: item.url) else { continue }
            count += 1
            if let r = sidecar.rating {
                manualRatings[item.url] = r
                cache.setManualRating(r, paths: [item.url.path])
            }
            if let fl = sidecar.flag {
                flags[item.url] = fl
                cache.setFlag(fl, paths: [item.url.path])
            }
            if let cl = sidecar.colorLabel {
                colorLabels[item.url] = cl
                cache.setColorLabel(cl, paths: [item.url.path])
            }
            if let rec = sidecar.recipe {
                editCache.update(item.url) { $0.exportRecipe = rec }
            }
        }
        cache.save()
        editCache.save()
        return count
    }

    /// Writes macOS Finder colour tags based on each photo's explicit `ColorLabel` or `PhotoStatus`.
    func applyFinderTags(to items: [ScannedImage]? = nil) {
        let targets = items ?? results
        for item in targets {
            let tag: String? = if let cl = colorLabels[item.url] {
                cl.finderTagName
            } else {
                switch status(item) {
                case .top: "Yellow"
                case .good: "Green"
                case .notGood: "Orange"
                case .blurry: "Red"
                case .pending: nil
                }
            }
            guard let tag else { continue }
            try? (item.url as NSURL).setResourceValue([tag], forKey: .tagNamesKey)
        }
    }

    /// Exports a CSV or JSON summary report of the scanned photos.
    func exportReport(to url: URL, format: ReportFormat) throws {
        struct Row: Codable {
            var filename: String
            var path: String
            var status: String
            var rating: Int
            var qualityScore: Double
            var sharpness: Double
            var subjectSharpness: Double?
            var faceSharpness: Double?
            var blurType: String
            var sceneCategory: String
            var burstSize: Int
            var bestOfBurst: Bool
            var colorLabel: String?
            var flag: String?
            var camera: String?
            var lens: String?
            var iso: Double?
            var shutterSeconds: Double?
            var fNumber: Double?
            var focalLengthMM: Double?
            var reasons: String
        }
        let rows: [Row] = filtered.map { i in
            Row(
                filename: i.name, path: i.url.path, status: status(i).title, rating: rating(i),
                qualityScore: i.quality, sharpness: (i.score * 10).rounded() / 10,
                subjectSharpness: i.subjectSharpness.map { ($0 * 10).rounded() / 10 },
                faceSharpness: i.faceSharpness.map { ($0 * 10).rounded() / 10 },
                blurType: i.blurKind(threshold: threshold).title, sceneCategory: i.category.title,
                burstSize: i.burstSize, bestOfBurst: i.bestOfBurst,
                colorLabel: colorLabels[i.url]?.title, flag: flags[i.url]?.title,
                camera: i.camera, lens: i.lensModel, iso: i.iso,
                shutterSeconds: i.exposureTime, fNumber: i.fNumber, focalLengthMM: i.focalLength,
                reasons: reason(i)
            )
        }
        switch format {
        case .json:
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try enc.encode(rows).write(to: url, options: .atomic)
        case .csv:
            func csvEsc(_ s: String) -> String {
                if s.contains(",") || s.contains("\"") || s.contains("\n") {
                    return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
                }
                return s
            }
            var lines = ["filename,path,status,rating,quality_score,sharpness,subject_sharpness,face_sharpness,blur_type,scene,burst_size,best_of_burst,color_label,flag,camera,lens,iso,shutter_s,f_number,focal_mm,reasons"]
            for r in rows {
                let cols: [String] = [
                    csvEsc(r.filename), csvEsc(r.path), csvEsc(r.status), "\(r.rating)",
                    String(format: "%.1f", r.qualityScore), String(format: "%.1f", r.sharpness),
                    r.subjectSharpness.map { String(format: "%.1f", $0) } ?? "",
                    r.faceSharpness.map { String(format: "%.1f", $0) } ?? "",
                    csvEsc(r.blurType), csvEsc(r.sceneCategory), "\(r.burstSize)", "\(r.bestOfBurst)",
                    csvEsc(r.colorLabel ?? ""), csvEsc(r.flag ?? ""),
                    csvEsc(r.camera ?? ""), csvEsc(r.lens ?? ""),
                    r.iso.map { "\(Int($0))" } ?? "",
                    r.shutterSeconds.map { String(format: "%.5f", $0) } ?? "",
                    r.fNumber.map { String(format: "%.1f", $0) } ?? "",
                    r.focalLengthMM.map { String(format: "%.0f", $0) } ?? "",
                    csvEsc(r.reasons),
                ]
                lines.append(cols.joined(separator: ","))
            }
            try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        }
    }

    func revealInFinder(_ item: ScannedImage) {
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }

    // MARK: - Delete with 5-second undo

    struct PendingDelete: Identifiable {
        let id = UUID()
        let items: [ScannedImage]
        let deadline: Date
    }
    /// Deletions waiting for their undo window to pass (newest last).
    private(set) var pendingDeletes: [PendingDelete] = []
    static let undoSeconds: Double = 5

    /// Removes the photos from the list now and deletes the files after 5 seconds unless undone.
    func delete(_ items: [ScannedImage]) {
        guard !items.isEmpty else { return }
        let urls = Set(items.map(\.url))
        results.removeAll { urls.contains($0.url) }
        let batch = PendingDelete(items: items, deadline: Date().addingTimeInterval(Self.undoSeconds))
        pendingDeletes.append(batch)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.undoSeconds))
            self?.commitDelete(batch.id)
        }
    }

    /// Puts back the most recent deletion (if its 5 seconds haven't passed).
    func undoDelete() {
        guard let batch = pendingDeletes.popLast() else { return }
        results.append(contentsOf: batch.items)
    }

    var pendingDeleteCount: Int { pendingDeletes.reduce(0) { $0 + $1.items.count } }

    private func commitDelete(_ id: UUID) {
        guard let i = pendingDeletes.firstIndex(where: { $0.id == id }) else { return } // undone
        let batch = pendingDeletes.remove(at: i)
        deleteURLs(batch.items.map(\.url), permanently: deletePermanently)
    }

    /// Deletes everything still waiting (called when the app quits).
    func commitAllDeletes() {
        for b in pendingDeletes { commitDelete(b.id) }
    }

    /// Called from the "can't move to Trash" alert.
    func deleteUntrashablePermanently() {
        let urls = untrashable
        untrashable = []
        deleteURLs(urls, permanently: true)
    }

    private func deleteURLs(_ urls: [URL], permanently: Bool) {
        let fm = FileManager.default
        var removed = Set<URL>()
        var cantTrash: [URL] = []
        var failures: [String] = []

        for url in urls {
            do {
                if permanently {
                    try fm.removeItem(at: url)
                } else {
                    try fm.trashItem(at: url, resultingItemURL: nil)
                }
                removed.insert(url)
                if trashSidecars {
                    for sidecar in Self.sidecars(of: url) {
                        if permanently { try? fm.removeItem(at: sidecar) }
                        else { try? fm.trashItem(at: sidecar, resultingItemURL: nil) }
                    }
                }
            } catch let error as CocoaError where !permanently && error.code == .featureUnsupported {
                cantTrash.append(url)
            } catch {
                if !fm.fileExists(atPath: url.path) {
                    removed.insert(url) // already gone
                } else if !permanently {
                    // Some external volumes (exFAT, network shares) have no Trash.
                    cantTrash.append(url)
                } else {
                    failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
                }
            }
        }

        results.removeAll { removed.contains($0.url) }
        kept.subtract(removed)
        if editList.contains(where: removed.contains) { removeFromEdit(Array(removed)) }
        cache.remove(paths: removed.map(\.path))
        editCache.remove(Array(removed))
        if !cantTrash.isEmpty { untrashable = cantTrash }
        if !failures.isEmpty {
            errorMessage = "Couldn't delete \(failures.count) file(s):\n" + failures.prefix(10).joined(separator: "\n")
        }
    }

    /// XMP sidecars written by Lightroom/Capture One/darktable: "IMG_1.xmp" and "IMG_1.CR2.xmp".
    private static func sidecars(of url: URL) -> [URL] {
        let base = url.deletingPathExtension()
        let candidates = [
            base.appendingPathExtension("xmp"), base.appendingPathExtension("XMP"),
            url.appendingPathExtension("xmp"), url.appendingPathExtension("XMP"),
        ]
        var seen = Set<String>()
        return candidates.filter {
            FileManager.default.fileExists(atPath: $0.path) && seen.insert($0.path.lowercased()).inserted
        }
    }
}

/// Review filter on the people in a photo.
enum PeopleFilter: String, CaseIterable, Identifiable {
    case withPeople, eyesOpen, eyesClosed, smiling, notReady
    var id: String { rawValue }
    var title: String {
        switch self {
        case .withPeople: "With people"
        case .eyesOpen: "Everyone's eyes open"
        case .eyesClosed: "Someone's eyes closed"
        case .smiling: "Smiling"
        case .notReady: "Someone not ready"
        }
    }
    func matches(_ p: PeopleAnalysis.Summary?) -> Bool {
        guard let p, p.faces > 0 else { return false }
        switch self {
        case .withPeople: return true
        case .eyesOpen: return p.eyesClosed == 0
        case .eyesClosed: return p.eyesClosed > 0
        case .smiling: return p.smiling > 0
        case .notReady: return p.notReady > 0
        }
    }
}
