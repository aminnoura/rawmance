import AppKit
import RawmanceCore
import Observation

/// Runs Auto Edit and Top Picks. Everything is local first; AI is asked at most once per group of
/// similar photos (and once per Top Pick for a critique), within the budget set in Settings, and
/// every answer is cached so re-running costs nothing.
@MainActor @Observable
final class EditModel {
    enum Status: Equatable { case queued, analyzing, thinking, rendering, done, skipped, keptManual, failed(String) }

    struct Overrides: Sendable { var style: EditStyle?; var crop: CGRect? }

    let settings: SettingsStore
    let cache = EditCache.shared

    // Auto Edit state
    private(set) var status: [URL: Status] = [:]
    private(set) var isRunning = false
    private(set) var phase = ""
    private(set) var done = 0
    private(set) var total = 0
    private(set) var aiCalls = 0
    private(set) var aiReused = 0
    private(set) var groupCount = 0
    private(set) var lastAIError: String?
    /// Bumped after each export so thumbnails of edited files refresh.
    private(set) var exportRevision = 0
    private var task: Task<Void, Never>?

    // AI judge state
    private(set) var critiques: [URL: AICritique] = [:]
    private(set) var isJudging = false
    private(set) var judgeDone = 0
    private(set) var judgeTotal = 0
    private var judgeTask: Task<Void, Never>?

    init(settings: SettingsStore) { self.settings = settings }

    // MARK: - Queries for the UI

    /// Edited JPG for `url`, if it was exported (this session or earlier) and still exists.
    func editedURL(for url: URL) -> URL? {
        _ = exportRevision
        guard let p = cache.entry(for: url)?.exportPath, FileManager.default.fileExists(atPath: p) else { return nil }
        return URL(fileURLWithPath: p)
    }

    func exportRecipe(for url: URL) -> EditRecipe? { _ = exportRevision; return cache.entry(for: url)?.exportRecipe }
    func previousRecipe(for url: URL) -> EditRecipe? { _ = exportRevision; return cache.entry(for: url)?.previousRecipe }

    /// True when the photo's saved edit was made by the user (editor, paste, match): Auto Edit keeps it.
    func hasManualEdit(_ url: URL) -> Bool { exportRecipe(for: url)?.source == "Manual" }
    func analysis(for url: URL) -> SceneAnalysis? { _ = exportRevision; return cache.analysis(for: url) }

    var aiDescription: String {
        guard let c = settings.aiConfig(withKey: false) else { return "AI off · on-device editing" }
        return "AI: \(c.displayName)"
    }

    // MARK: - Auto Edit

    func cancel() {
        task?.cancel()
        judgeTask?.cancel()
    }

    /// Edits `urls` and exports JPGs. `style` forces a look for all; `overrides` per photo
    /// (e.g. style/crop suggested by the Top Picks judge). `force` re-exports even if unchanged.
    /// `preset` (one of the user's saved presets) is applied on top of each photo's automatic edit.
    /// Photos the user edited by hand are left alone (`keepManual`), unless they explicitly asked to
    /// re-edit that photo.
    func autoEdit(_ allURLs: [URL], root: URL?, style: EditStyle? = nil, preset: UserPreset? = nil,
                  overrides: [URL: Overrides] = [:], force: Bool = false, keepManual: Bool = true) {
        guard !allURLs.isEmpty, !isRunning else { return }
        let kept = keepManual ? allURLs.filter(hasManualEdit) : []
        let keptSet = Set(kept)
        let urls = allURLs.filter { !keptSet.contains($0) }
        for u in kept { status[u] = .keptManual }
        guard !urls.isEmpty else { return }
        isRunning = true
        done = 0; total = urls.count; aiCalls = 0; aiReused = 0; groupCount = 0; lastAIError = nil
        for u in urls { status[u] = .queued }

        let settings = self.settings
        let cache = self.cache
        let width = max(1, settings.parallelReads)
        let aiConfig = settings.aiConfig()
        let shootBrief = settings.aiShootBrief.trimmingCharacters(in: .whitespacesAndNewlines)
        let budget = settings.maxAICallsPerBatch
        let review = settings.reviewPass
        let straighten = settings.autoStraighten
        let forcedStyle = style ?? settings.defaultStyle
        let groupSimilar = settings.groupSimilar
        let gap = settings.groupGapSeconds
        let options = settings.exportOptions
        let skipUnchanged = settings.skipAlreadyExported && !force

        task = Task {
            defer { isRunning = false; phase = ""; cache.save() }

            // 1. On-device analysis (cached).
            phase = "Analyzing photos on-device…"
            let analyzed = await concurrentMap(urls, width: width) { url -> SceneAnalysis? in
                await MainActor.run { self.status[url] = .analyzing }
                let a = await Task.detached(priority: .userInitiated) { cache.analyze(url) }.value
                await MainActor.run { if a == nil { self.status[url] = .failed("Couldn't read the image") } }
                return a
            }
            if Task.isCancelled { return }
            var analyses: [URL: SceneAnalysis] = [:]
            for (u, a) in zip(urls, analyzed) { if let a { analyses[u] = a } }
            let valid = urls.filter { analyses[$0] != nil }
            let list = valid.map { analyses[$0]! }

            // 2. Group similar shots → one decision per group.
            let groups = SceneGrouper.group(list, enabled: groupSimilar, maxGap: gap,
                                            prints: { cache.featurePrint(for: valid[$0]) })
            groupCount = groups.count

            // 3. Decide a recipe per group (AI if enabled and within budget, else rules).
            phase = aiConfig == nil ? "Choosing edits…" : "Asking \(aiConfig!.providerName) (\(groups.count) scene groups)…"
            var recipes: [URL: EditRecipe] = [:]
            let editor = aiConfig.map { AIEditor(client: AIClient(config: $0)) }
            let aiKey = aiConfig.map { $0.displayName + (shootBrief.isEmpty ? "" : "#\(shootBrief)") }
            var callsLeft = budget
            for g in groups {
                if Task.isCancelled { return }
                let members = g.map { valid[$0] }
                let rep = g.max { QualityScorer.score(list[$0]).score < QualityScorer.score(list[$1]).score }!
                let repURL = valid[rep], repA = list[rep]
                var groupRecipe: EditRecipe?

                if let editor, let aiKey {
                    // Reuse an earlier answer from the same provider/model for any photo of this group.
                    if let cached = members.lazy.compactMap({ cache.entry(for: $0) }).first(where: { $0.aiRecipeKey == aiKey })?.aiRecipe {
                        groupRecipe = cached
                        aiReused += 1
                    } else if callsLeft > 0 {
                        for m in members { status[m] = .thinking }
                        callsLeft -= 1
                        let base = RuleRecipes.recipe(for: repA, style: nil, autoStraighten: false)
                        do {
                            let preview = await Task.detached {
                                ImageLoader.thumbnail(url: repURL, maxPixel: 768).flatMap { PhotoRenderer.jpegData($0) }
                            }.value
                            var r = try await editor.suggestRecipe(analysis: repA, preview: preview, starting: base, shootBrief: shootBrief)
                            aiCalls += 1
                            if review, callsLeft > 0, editor.client.config.supportsVision {
                                callsLeft -= 1
                                let target = RuleRecipes.targetBrightness(for: repA.category, style: r.style)
                                let edited = await Task.detached { [r] in
                                    PhotoRenderer.shared.previewImage(url: repURL, recipe: r, maxPixel: 768, targetBrightness: target)
                                        .flatMap { PhotoRenderer.jpegData($0) }
                                }.value
                                if let edited, let reviewed = try? await editor.reviewRecipe(analysis: repA, edited: edited, recipe: r) {
                                    r = reviewed; aiCalls += 1
                                }
                            }
                            groupRecipe = r
                            for m in members { cache.update(m) { $0.aiRecipe = r; $0.aiRecipeKey = aiKey } }
                        } catch {
                            lastAIError = error.localizedDescription
                        }
                    }
                }

                for (i, m) in zip(g, members) {
                    let a = list[i]
                    var r: EditRecipe
                    if var gr = groupRecipe {
                        // Shared look; per-photo corrections stay local.
                        gr.straighten = straighten ? RuleRecipes.straightenAngle(for: a) : 0
                        gr.noiseReduction = max(gr.noiseReduction, RuleRecipes.recipe(for: a).noiseReduction)
                        r = gr
                    } else {
                        r = RuleRecipes.recipe(for: a, style: nil, autoStraighten: straighten)
                    }
                    let o = overrides[m]
                    if let preset {
                        r.paste(preset.recipe, groups: EditGroup.creative)
                        r.source = "Preset · \(preset.name)"
                    } else if let s = o?.style ?? forcedStyle {
                        RuleRecipes.applyStyle(s, to: &r)
                    }
                    if let c = o?.crop { r.crop = c }
                    recipes[m] = r.clamped()
                }
            }

            // 4. Render + export.
            await self.renderAll(valid, recipes: recipes, analyses: analyses, root: root,
                                 options: options, skipUnchanged: skipUnchanged)
        }
    }

    /// Renders and exports each photo with its recipe (2 at a time: RAW development is memory hungry).
    private func renderAll(_ urls: [URL], recipes: [URL: EditRecipe], analyses: [URL: SceneAnalysis],
                           root: URL?, options: ExportOptions, skipUnchanged: Bool) async {
        phase = "Rendering \(options.format == .jpeg ? "JPGs" : options.format.fileExtension.uppercased() + " files")…"
        let cache = self.cache
        let writeXMP = settings.writeXMP
        // Output paths from the name template; duplicates within a run get "-2", "-3", …
        let ratings = settings.renameTemplate.contains("{rating}") ? self.ratings : [:]
        var outputs: [URL: URL] = [:]
        var used = Set<String>()
        for (i, u) in urls.enumerated() {
            let name = settings.fileName(for: u, analysis: analyses[u], recipe: recipes[u], seq: i + 1, rating: ratings[u])
            var out = settings.outputURL(for: u, root: root, name: name)
            let ownLastExport = cache.entry(for: u)?.exportPath
            var n = 2
            while used.contains(out.path.lowercased())
                || (FileManager.default.fileExists(atPath: out.path) && ownLastExport != out.path && !settings.renameTemplate.contains("{name}")) {
                out = settings.outputURL(for: u, root: root, name: "\(name)-\(n)"); n += 1
            }
            used.insert(out.path.lowercased())
            outputs[u] = out
        }
        let finalOutputs = outputs
        _ = await concurrentMap(urls, width: 2) { url -> Void in
            guard let recipe = recipes[url], let out = finalOutputs[url], let a = analyses[url] else { return }
            let target = RuleRecipes.targetBrightness(for: a.category, style: recipe.style)
            let fingerprint = recipe.fingerprint + "|" + options.signature
            let entry = cache.entry(for: url)
            if skipUnchanged, entry?.exportFingerprint == fingerprint, entry?.exportPath == out.path,
               FileManager.default.fileExists(atPath: out.path) {
                await MainActor.run { self.status[url] = .skipped; self.done += 1 }
                return
            }
            await MainActor.run { self.status[url] = .rendering }
            let result: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
                Result {
                    let ev = try PhotoRenderer.shared.export(url: url, recipe: recipe, to: out, options: options, targetBrightness: target)
                    if writeXMP, PhotoRenderer.isRAW(url) { XMPWriter.write(recipe, autoExposure: ev, for: url) }
                }
            }.value
            await MainActor.run {
                switch result {
                case .success:
                    cache.update(url) {
                        // Keep the edit being replaced, so it can be brought back.
                        if let old = $0.exportRecipe, old.fingerprint != recipe.fingerprint { $0.previousRecipe = old }
                        $0.exportPath = out.path; $0.exportFingerprint = fingerprint; $0.exportRecipe = recipe
                    }
                    self.status[url] = .done
                    self.exportRevision += 1
                case .failure(let e):
                    self.status[url] = .failed(e.localizedDescription)
                }
                self.done += 1
            }
        }
    }

    /// Exports photos with recipes made by `make` (given the photo, its analysis and its current
    /// recipe, if any). Used for manual edits, pasted settings and presets. No AI calls.
    func apply(_ urls: [URL], root: URL?, phase label: String,
               _ make: @escaping @MainActor (URL, SceneAnalysis, EditRecipe?) -> EditRecipe) {
        guard !urls.isEmpty, !isRunning else { return }
        isRunning = true
        done = 0; total = urls.count; aiCalls = 0; aiReused = 0; groupCount = 0; lastAIError = nil
        for u in urls { status[u] = .queued }
        let cache = self.cache
        let options = settings.exportOptions
        task = Task {
            defer { isRunning = false; phase = ""; cache.save() }
            phase = label
            let analyzed = await concurrentMap(urls, width: max(1, settings.parallelReads)) { url -> SceneAnalysis? in
                await Task.detached(priority: .userInitiated) { cache.analyze(url) }.value
            }
            if Task.isCancelled { return }
            var analyses: [URL: SceneAnalysis] = [:], recipes: [URL: EditRecipe] = [:]
            for (u, a) in zip(urls, analyzed) {
                guard let a else { status[u] = .failed("Couldn't read the image"); done += 1; continue }
                analyses[u] = a
                recipes[u] = make(u, a, cache.entry(for: u)?.exportRecipe).clamped()
            }
            await renderAll(urls.filter { analyses[$0] != nil }, recipes: recipes, analyses: analyses,
                            root: root, options: options, skipUnchanged: false)
        }
    }

    /// The recipe a photo would start from in the editor: its last export, or the on-device edit.
    func startingRecipe(for url: URL, analysis: SceneAnalysis) -> EditRecipe {
        exportRecipe(for: url) ?? RuleRecipes.recipe(for: analysis, style: settings.defaultStyle, autoStraighten: settings.autoStraighten)
    }

    /// Discards the edits of `urls`: moves Rawmance's exported files to the Trash, deletes its
    /// XMP sidecars and forgets the saved recipe (and cached AI answer), so each photo is back to
    /// the untouched original. The originals themselves are never changed.
    func discardEdits(_ urls: [URL]) {
        let fm = FileManager.default
        for u in urls {
            if let p = cache.entry(for: u)?.exportPath, fm.fileExists(atPath: p) {
                let f = URL(fileURLWithPath: p)
                if (try? fm.trashItem(at: f, resultingItemURL: nil)) == nil { try? fm.removeItem(at: f) }
            }
            XMPWriter.removeOwn(for: u)
            cache.update(u) {
                if let old = $0.exportRecipe { $0.previousRecipe = old }
                $0.exportPath = nil; $0.exportFingerprint = nil; $0.exportRecipe = nil
                $0.aiRecipe = nil; $0.aiRecipeKey = nil
            }
            status[u] = nil
        }
        cache.save()
        exportRevision += 1
    }

    /// Brings back the saved edit that the last export or discard replaced (again = swap back).
    func restorePrevious(_ url: URL, root: URL?) {
        guard let prev = previousRecipe(for: url) else { return }
        apply([url], root: root, phase: "Restoring previous edit…") { _, _, _ in prev }
    }

    /// Exports a recipe adjusted by hand.
    func saveManual(_ url: URL, recipe: EditRecipe, root: URL?) {
        var r = recipe
        r.source = "Manual"
        apply([url], root: root, phase: "Saving edit…") { _, _, _ in r }
    }

    /// 1–10 ratings from the scan (for the {rating} file-name token and captions); set by the app.
    var ratingsProvider: (() -> [URL: Int])?
    var ratings: [URL: Int] { ratingsProvider?() ?? [:] }

    // MARK: - Match, AI instructions, contact sheet

    /// Gives `targets` the look of `reference` (its creative settings), then compensates each photo's
    /// colour cast so they match the reference's colour balance. Brightness is matched by auto exposure.
    func matchLook(of reference: URL, to targets: [URL], root: URL?) {
        guard let ref = exportRecipe(for: reference) else { return }
        let refStats = analysis(for: reference)?.meanRGB
        apply(targets.filter { $0 != reference }, root: root, phase: "Matching look…") { [unowned self] url, a, current in
            var r = current ?? self.startingRecipe(for: url, analysis: a)
            let keepWB = (r.temperature, r.tint)
            r.paste(ref, groups: EditGroup.creative)
            r.temperature = keepWB.0; r.tint = keepWB.1
            if let rs = refStats, rs.count == 3, a.meanRGB.count == 3 {
                // Warm/cool and green/magenta difference of the averages → white-balance shift.
                let warmRef = rs[0] - rs[2], warm = a.meanRGB[0] - a.meanRGB[2]
                let greenRef = rs[1] - (rs[0] + rs[2]) / 2, green = a.meanRGB[1] - (a.meanRGB[0] + a.meanRGB[2]) / 2
                r.temperature += min(max((warmRef - warm) * 4000, -1200), 1200) + (ref.temperature - keepWB.0) * 0.5
                r.tint += min(max(-(greenRef - green) * 250, -30), 30)
            }
            r.autoExposure = true
            r.source = "Manual"
            return r
        }
    }

    /// Asks the AI to change `recipe` as described. Returns nil (and sets `lastAIError`) on failure.
    func aiAdjust(_ url: URL, recipe: EditRecipe, analysis: SceneAnalysis, instruction: String) async -> EditRecipe? {
        guard let config = settings.aiConfig() else { lastAIError = "AI is off (Settings → AI Editor)"; return nil }
        let editor = AIEditor(client: AIClient(config: config))
        let target = RuleRecipes.targetBrightness(for: analysis.category, style: recipe.style)
        let preview = await Task.detached {
            PhotoRenderer.shared.previewImage(url: url, recipe: recipe, maxPixel: 768, targetBrightness: target)
                .flatMap { PhotoRenderer.jpegData($0) }
        }.value
        do {
            let r = try await editor.adjust(recipe: recipe, instruction: instruction, analysis: analysis, preview: preview)
            aiCalls += 1
            lastAIError = nil
            return r
        } catch {
            lastAIError = error.localizedDescription
            return nil
        }
    }

    /// Edited files of these photos with captions, for contact sheets / galleries.
    func sheetItems(_ urls: [URL]) -> [ContactSheet.Item] {
        let ratings = self.ratings
        return urls.compactMap { u in
            guard let e = editedURL(for: u) else { return nil }
            var caption = u.lastPathComponent
            let r = ratings[u]
            if let r { caption += " · \(r)/10" }
            let a = analysis(for: u)
            if let a { caption += " · \(a.category.title)" }
            var exifParts: [String] = []
            if let a {
                if let cam = a.camera { exifParts.append(cam) }
                if let f = a.focalLength { exifParts.append("\(Int(f))mm") }
                if let fn = a.fNumber { exifParts.append(String(format: "f/%.1f", fn)) }
                if let t = a.exposureTime { exifParts.append(t < 1 ? "1/\(Int((1 / t).rounded()))s" : String(format: "%.1fs", t)) }
                if let iso = a.iso { exifParts.append("ISO \(Int(iso))") }
                exifParts.append("Sharp \(Int(a.sharpness))")
            }
            if let rec = exportRecipe(for: u) {
                exifParts.append(rec.style.title)
            }
            return ContactSheet.Item(
                image: e, caption: caption,
                scene: a?.category.title ?? "",
                rating: r,
                exifSummary: exifParts.joined(separator: " · ")
            )
        }
    }

    // MARK: - Copy / paste / presets

    /// Settings copied with "Copy Edit Settings".
    var clipboard: EditRecipe?

    func copySettings(from url: URL) {
        if let r = exportRecipe(for: url) { clipboard = r }
    }

    /// Pastes the chosen groups of the copied settings onto each photo, keeping the rest of its edit.
    func paste(to urls: [URL], groups: Set<EditGroup>, root: URL?) {
        guard let clip = clipboard else { return }
        apply(urls, root: root, phase: "Pasting settings…") { [unowned self] url, a, current in
            var r = current ?? self.startingRecipe(for: url, analysis: a)
            r.paste(clip, groups: groups)
            r.source = "Manual"
            return r
        }
    }

    func applyPreset(_ preset: UserPreset, to urls: [URL], root: URL?) {
        apply(urls, root: root, phase: "Applying “\(preset.name)”…") { [unowned self] url, a, current in
            var r = current ?? self.startingRecipe(for: url, analysis: a)
            r.paste(preset.recipe, groups: EditGroup.creative)
            r.source = "Preset · \(preset.name)"
            return r
        }
    }

    /// Re-edits one photo with a different style, or asks the AI again (ignoring its cached answer).
    func reEdit(_ url: URL, root: URL?, style: EditStyle?, askAI: Bool) {
        if askAI { cache.update(url) { $0.aiRecipe = nil; $0.aiRecipeKey = nil } }
        let crop = exportRecipe(for: url)?.crop
        autoEdit([url], root: root, style: style, overrides: crop.map { [url: Overrides(style: style, crop: $0)] } ?? [:],
                 force: true, keepManual: false)
    }

    /// Re-edits photos with another look, keeping each photo's other settings (manual ones too).
    func applyLook(_ style: EditStyle, to urls: [URL], root: URL?) {
        apply(urls, root: root, phase: "Applying \(style.title)…") { [unowned self] url, a, current in
            var r = current ?? self.startingRecipe(for: url, analysis: a)
            RuleRecipes.applyStyle(style, to: &r)
            r.lookStrength = 1
            return r
        }
    }

    // MARK: - AI judge (Top Picks)

    /// Asks the AI to judge these photos like a competition judge (one call each, cached).
    func judge(_ urls: [URL]) {
        guard !urls.isEmpty, !isJudging, let aiConfig = settings.aiConfig() else { return }
        isJudging = true
        judgeDone = 0; judgeTotal = urls.count; lastAIError = nil
        let cache = self.cache
        let editor = AIEditor(client: AIClient(config: aiConfig))
        judgeTask = Task {
            defer { isJudging = false; cache.save() }
            for url in urls {
                if Task.isCancelled { return }
                if let c = cache.entry(for: url)?.critique, c.source == aiConfig.displayName {
                    critiques[url] = c
                } else if let a = cache.analysis(for: url) {
                    let preview = await Task.detached {
                        ImageLoader.thumbnail(url: url, maxPixel: 768).flatMap { PhotoRenderer.jpegData($0) }
                    }.value
                    do {
                        let c = try await editor.critique(analysis: a, preview: preview, localScore: QualityScorer.score(a))
                        critiques[url] = c
                        cache.update(url) { $0.critique = c }
                        aiCalls += 1
                    } catch {
                        lastAIError = error.localizedDescription
                    }
                }
                judgeDone += 1
            }
        }
    }

    /// Loads critiques already cached for these photos (no AI calls).
    func loadCachedCritiques(_ urls: [URL]) {
        guard let key = settings.aiConfig(withKey: false)?.displayName else { return }
        for u in urls where critiques[u] == nil {
            if let c = cache.entry(for: u)?.critique, c.source == key { critiques[u] = c }
        }
    }

    func overrides(for urls: [URL]) -> [URL: Overrides] {
        var o: [URL: Overrides] = [:]
        for u in urls { if let c = critiques[u] { o[u] = Overrides(style: c.style, crop: c.crop) } }
        return o
    }
}

/// Maps `items` with at most `width` running at once; results keep the input order.
/// Stops starting new work when the task is cancelled (remaining results are nil-equivalent defaults).
func concurrentMap<T: Sendable, R: Sendable>(_ items: [T], width: Int,
                                              _ body: @escaping @Sendable (T) async -> R) async -> [R] {
    await withTaskGroup(of: (Int, R).self) { group in
        var results = [R?](repeating: nil, count: items.count)
        var next = 0
        func start() {
            guard next < items.count else { return }
            let i = next, x = items[i]
            next += 1
            group.addTask { (i, await body(x)) }
        }
        for _ in 0..<max(1, width) { start() }
        while let (i, r) = await group.next() {
            results[i] = r
            if !Task.isCancelled { start() }
        }
        return results.compactMap { $0 }
    }
}
