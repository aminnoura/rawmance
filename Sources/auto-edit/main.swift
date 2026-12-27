import Foundation
import RawmanceCore

// auto-edit — command-line version of the app's Auto Edit / Top Picks (handy for testing).
//
//   auto-edit [options] <file-or-folder>...
//     --out DIR          export edited JPGs here (default: ./Edited)
//     --analyze          only print the on-device analysis + rule recipe, don't export
//     --verbose          also print Vision labels, faces, scores
//     --picks N          print the N best photos (Top Picks) instead of exporting
//     --rank             print every photo with its 1–10 rating, status and reasons
//     --style NAME       force a look (natural vivid dramatic soft cinematic golden nordic portra moody
//                        pastel crossprocess film matte fade bleach highkey lowkey bw sepia selenium infrared)
//     --strength PCT     look strength 0–150 (default 100)
//     --format FMT       jpeg (default), heic, tiff, png
//     --preset NAME      export preset: instagram web email print archive (overrides format/size)
//     --recipe FILE      apply edit settings from a JSON recipe or an exported presets file (first preset)
//     --watermark TEXT   add a text watermark (bottom right)
//     --xmp              also write a Lightroom XMP sidecar next to RAW originals
//     --sheet FILE.pdf   also write a contact sheet of the exported photos
//     --long-edge PX     resize exports (default: full size)
//     --ai PRESET        ask an AI provider (ollama, lmstudio, gemini, claude, groq, deepseek, openai, openrouter)
//     --model NAME       model for --ai (default: the preset's default)
//     --base-url URL     override the provider endpoint
//     --find-text QUERY  list photos containing this text or number (e.g. a race bib: 11584;
//                        several: "11584, 2033"), then exit. Uses the app's text index cache.
//     --thorough         with --find-text: also find small / distant text (slower)
//     --align-ref FILE   Align: find the object boxed in FILE (--align-box x,y,w,h, normalised 0–1,
//                        top-left origin) in the photos and write crops that keep it on one spot
//                        to --out (numbered JPGs in shot order), then exit. Also:
//                        --align-aspect 16:9|4:3|3:2|1:1|4:5|9:16|original   (default 16:9)
//                        --align-anchor X,Y   spot in the slide, 0–1 (default 0.5,0.5)
//                        --align-size 60%|4x  share of the largest crop, or N× the object's size
//                                             (default 8x: the object keeps the same size)
//                        --align-max-zoom N   skip photos that must be enlarged more than N×
//                                             (object too far away; default 2, 0 = no limit)
//                        --align-long-edge PX (default 1920)   --mp4 SECONDS  also write a slideshow
//     API keys for cloud providers are read from $RAWMANCE_API_KEY.

var args = Array(CommandLine.arguments.dropFirst())
func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let v = args[i + 1]; args.removeSubrange(i...(i + 1)); return v
}
func flag(_ name: String) -> Bool {
    guard let i = args.firstIndex(of: name) else { return false }
    args.remove(at: i); return true
}

let outDir = URL(fileURLWithPath: option("--out") ?? "Edited")
let analyzeOnly = flag("--analyze")
let verbose = flag("--verbose")
let picks = option("--picks").flatMap(Int.init)
let rank = flag("--rank")
let style = option("--style").flatMap { EditStyle(rawValue: $0.lowercased()) }
let strength = option("--strength").flatMap(Double.init).map { $0 / 100 }
/// Keys from a JSON recipe (only these override the automatic edit), or a whole preset.
var recipeKeys: [String: Any]?
var presetRecipe: EditRecipe?
if let path = option("--recipe") {
    struct Preset: Decodable { var recipe: EditRecipe }
    guard let data = FileManager.default.contents(atPath: path) else { print("couldn't read recipe \(path)"); exit(1) }
    if let list = try? JSONDecoder().decode([Preset].self, from: data), let first = list.first {
        presetRecipe = first.recipe
    } else if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
        recipeKeys = obj
    } else { print("couldn't read recipe \(path)"); exit(1) }
}
func applyOverrides(_ r: inout EditRecipe) {
    if let presetRecipe { r.paste(presetRecipe, groups: EditGroup.creative) }
    if let recipeKeys, var dict = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(r))) as? [String: Any] {
        for (k, v) in recipeKeys { dict[k] = v }
        if let data = try? JSONSerialization.data(withJSONObject: dict),
           let merged = try? JSONDecoder().decode(EditRecipe.self, from: data) { r = merged }
    }
}
var exportOptions = ExportOptions()
exportOptions.longEdge = option("--long-edge").flatMap(Int.init) ?? 0
if let f = option("--format") {
    guard let fmt = ExportOptions.Format(rawValue: f.lowercased() == "jpg" ? "jpeg" : f.lowercased()) else {
        print("unknown --format \(f)"); exit(1)
    }
    exportOptions.format = fmt
}
if let w = option("--watermark") { exportOptions.watermarkText = w }
let writeXMP = flag("--xmp")
let sheetPath = option("--sheet")
var sheetItems: [ContactSheet.Item] = []
if let p = option("--preset") {
    guard let preset = ExportPreset(rawValue: p.lowercased()) else { print("unknown --preset \(p)"); exit(1) }
    exportOptions = preset.options(base: exportOptions)
}
let aiPreset = option("--ai")
let aiModel = option("--model")
let aiBase = option("--base-url")
let maxAICalls = option("--max-ai-calls").flatMap(Int.init) ?? 30
let shootBrief = option("--brief") ?? ""
let noCache = flag("--no-cache")
let importXMP = flag("--import-xmp")
let asJSON = flag("--json")
let asCSV = flag("--csv")
let findText = option("--find-text")
let thorough = flag("--thorough")
let alignRef = option("--align-ref")
let alignBox = option("--align-box")
let alignAspect = option("--align-aspect")
let alignAnchor = option("--align-anchor")
let alignSize = option("--align-size")
let alignMaxZoom = option("--align-max-zoom").flatMap(Double.init)
let alignLongEdge = option("--align-long-edge").flatMap(Int.init)
let mp4Seconds = option("--mp4").flatMap(Double.init)

guard !args.isEmpty else {
    print("usage: auto-edit [--out DIR] [--analyze] [--picks N] [--rank] [--json | --csv] [--no-cache] [--import-xmp] [--style NAME] [--long-edge PX] [--ai PRESET --model M --max-ai-calls N --brief TEXT] <file-or-folder>...")
    exit(1)
}

var files: [URL] = []
let exts = FileScanner.rawExtensions.union(FileScanner.otherImageExtensions)
for arg in args {
    let url = URL(fileURLWithPath: arg)
    var isDir: ObjCBool = false
    if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
        files += FileScanner.findImages(in: url, extensions: exts).map(\.url)
    } else {
        files.append(url)
    }
}

func log(_ s: String) { FileHandle.standardError.write((s + "\n").data(using: .utf8)!) }

if let findText {
    let terms = TextSearch.terms(findText)
    guard !terms.isEmpty else { log("empty --find-text"); exit(1) }
    let t = Date()
    let lock = NSLock()
    var found: [(URL, [TextSearch.Match])] = []
    DispatchQueue.concurrentPerform(iterations: files.count) { i in
        guard let e = TextIndex.shared.text(for: files[i], thorough: thorough) else {
            lock.withLock { log("could not read \(files[i].path)") }; return
        }
        let m = terms.flatMap { TextSearch.matches($0, in: e.items) }
        if !m.isEmpty { lock.withLock { found.append((files[i], m)) } }
    }
    TextIndex.shared.save()
    for (u, m) in found.sorted(by: { $0.0.path < $1.0.path }) {
        print("\(u.path)\t\(m.contains(where: \.exact) ? "exact" : "partial")\t\(m.map(\.item.text).joined(separator: " | "))")
    }
    log(String(format: "%d of %d photos match in %.1fs", found.count, files.count, Date().timeIntervalSince(t)))
    exit(found.isEmpty ? 2 : 0)
}

if let alignRef {
    func numbers(_ s: String?) -> [Double] { (s ?? "").split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) } }
    let b = numbers(alignBox)
    guard b.count == 4 else { log("--align-ref needs --align-box x,y,w,h (normalised 0–1)"); exit(1) }
    let refURL = URL(fileURLWithPath: alignRef)
    guard let ref = ObjectReference(url: refURL, box: CGRect(x: b[0], y: b[1], width: b[2], height: b[3])) else {
        log("couldn't read the object in \(alignRef)"); exit(1)
    }
    var settings = AlignSettings()
    if let a = alignAspect {
        let map: [String: AlignAspect] = ["16:9": .wide16x9, "4:3": .classic4x3, "3:2": .photo3x2, "1:1": .square,
                                          "4:5": .portrait4x5, "9:16": .story9x16, "original": .original]
        guard let v = map[a] else { log("unknown --align-aspect \(a)"); exit(1) }
        settings.aspect = v
    }
    let an = numbers(alignAnchor)
    if an.count == 2 { settings.anchor = CGPoint(x: an[0], y: an[1]) }
    if let sz = alignSize {
        if sz.hasSuffix("%"), let v = Double(sz.dropLast()) { settings.sizeMode = .frameFraction(v / 100) }
        else if sz.lowercased().hasSuffix("x"), let v = Double(sz.dropLast()) { settings.sizeMode = .objectMultiple(v) }
        else { log("--align-size is like 60% or 4x"); exit(1) }
    }
    if let alignLongEdge { settings.outputLongEdge = alignLongEdge }
    if let alignMaxZoom { settings.maxUpscale = alignMaxZoom }

    let t = Date()
    // Shot order (capture time, then name), for the burst prior and the slide numbers.
    let dated: [(URL, Double?)] = files.map { u in (u, EditCache.shared.analysis(for: u)?.captureDate) }
    let ordered = dated.sorted { ($0.1 ?? 0, $0.0.lastPathComponent) < ($1.1 ?? 0, $1.0.lastPathComponent) }.map(\.0)
    let lock = NSLock()
    var results = [ObjectFinder.Result?](repeating: nil, count: ordered.count)
    DispatchQueue.concurrentPerform(iterations: ordered.count) { i in
        let r = ordered[i] == refURL
            ? ImageLoader.thumbnail(url: refURL, maxPixel: 64).map { ObjectFinder.Result(aspect: Double($0.width) / Double($0.height),
                                                                                       detection: .init(box: ref.box, confidence: 1),
                                                                                       nativeLong: ImageLoader.nativeLongEdge(refURL)) }
            : ObjectFinder.find(in: ordered[i], references: [ref])
        lock.withLock { results[i] = r }
    }
    let refAspect = (ordered.firstIndex(of: refURL).flatMap { results[$0]?.aspect }) ?? results.compactMap { $0?.aspect }.first ?? 1.5
    var items: [AlignExporter.Item] = []
    for (u, r) in zip(ordered, results) {
        guard let r else { print("\(u.path)\tunreadable"); continue }
        guard let d = r.detection else { print("\(u.path)\tnot found"); continue }
        let crop = AlignCrop.rect(objectBox: d.box, photoAspect: r.aspect, referenceAspect: refAspect, settings: settings)
        let where_ = String(format: "%.3f,%.3f", d.box.midX, d.box.midY)
        switch crop {
        case .skip(let why): print("\(u.path)\tskipped (\(why.rawValue))\t\(where_)")
        case .crop(let c):
            let zoom = AlignCrop.upscale(crop: c, photoAspect: r.aspect, nativeLong: r.nativeLong ?? 0,
                                         settings: settings, referenceAspect: refAspect)
            if settings.maxUpscale > 0, zoom > settings.maxUpscale {
                print("\(u.path)\tskipped (too far away: needs \(String(format: "%.1f", zoom))× zoom)\t\(where_)"); continue
            }
            let sure = d.confidence >= ObjectFinder.unsureBelow
            print("\(u.path)\t\(sure ? "found" : "not sure")\t\(where_)\t\(String(format: "%.2f", d.confidence))")
            if sure {
                var lock = ref.roundness >= ObjectFinder.roundAccept ? AlignExporter.Lock(settings: settings) : nil
                lock?.required = true
                items.append(.init(url: u, crop: c, recipe: AlignExporter.recipe(for: u, applyEdits: true), lock: lock))
            }
        }
    }
    log(String(format: "found the object in %d of %d photos in %.1fs", items.count, ordered.count, Date().timeIntervalSince(t)))
    guard !items.isEmpty else { exit(2) }
    let size = settings.outputSize(photoAspect: refAspect)
    var o = AlignExporter.Options(width: size.width, height: size.height)
    o.movieName = mp4Seconds == nil ? nil : "Aligned slideshow"
    if let mp4Seconds { o.secondsPerSlide = mp4Seconds }
    let done = DispatchSemaphore(value: 0)
    Task {
        do {
            let s = try await AlignExporter.export(items, to: outDir, options: o) { _, _ in }
            for u in s.unpinned { print("\(u.path)\tleft out (the ball couldn't be pinned exactly)") }
            log("wrote \(s.written) slides to \(outDir.path)" + (s.movie.map { " and \($0.lastPathComponent)" } ?? "")
                + (s.failed.isEmpty ? "" : "; failed: \(s.failed.joined(separator: ", "))"))
        } catch { log("export failed: \(error.localizedDescription)") }
        done.signal()
    }
    done.wait()
    exit(0)
}

let t0 = Date()
let editCache = EditCache.shared
var analyzedSlots = [SceneAnalysis?](repeating: nil, count: files.count)
let slotLock = NSLock()
DispatchQueue.concurrentPerform(iterations: files.count) { i in
    let f = files[i]
    let a = noCache ? SceneAnalyzer.analyze(url: f) : editCache.analyze(f)
    if a == nil {
        slotLock.withLock { log("could not read \(f.path)") }
    } else {
        slotLock.withLock { analyzedSlots[i] = a }
    }
}
if !noCache { editCache.save() }

var urls: [URL] = []
var analyses: [SceneAnalysis] = []
for (f, a) in zip(files, analyzedSlots) {
    if let a { urls.append(f); analyses.append(a) }
}
log(String(format: "analyzed %d photos in %.1fs", urls.count, Date().timeIntervalSince(t0)))

let printOf: (Int) -> Data? = { editCache.featurePrint(for: urls[$0]) }
let groups = SceneGrouper.group(analyses, prints: printOf)
log("\(groups.count) scene groups")

if rank {
    let threshold = 30.0
    let bursts = SceneGrouper.bursts(analyses, prints: printOf)
    var best = Set<Int>()
    for b in bursts { if let m = b.max(by: { QualityScorer.score(analyses[$0]).score < QualityScorer.score(analyses[$1]).score }) { best.insert(m) } }
    struct RankRow: Encodable {
        let rating: Int
        let quality: Double
        let sharpness: Double
        let status: String
        let category: String
        let filename: String
        let path: String
        let reasons: String
    }
    var rankRows: [RankRow] = []
    for (i, a) in analyses.enumerated() {
        let q = QualityScorer.score(a, sharpThreshold: threshold)
        var r = QualityScorer.rating(quality: q.score)
        let problems = QualityScorer.problems(a, sharpThreshold: threshold)
        let status: String
        if a.sharpness < threshold { r = min(r, a.sharpness < threshold * 0.35 ? 1 : a.sharpness < threshold * 0.7 ? 2 : 3); status = "BLURRY" }
        else if !problems.isEmpty || r <= 2 { status = "NOT GOOD" }
        else if best.contains(i) && r >= QualityScorer.topPickRating { status = "TOP" }
        else { status = "good" }
        rankRows.append(RankRow(
            rating: r, quality: q.score, sharpness: (a.sharpness * 10).rounded() / 10,
            status: status, category: a.category.title, filename: urls[i].lastPathComponent,
            path: urls[i].path, reasons: (problems.isEmpty ? q.reasons : problems).prefix(3).joined(separator: ", ")
        ))
    }
    rankRows.sort { ($0.rating, $0.quality) > ($1.rating, $1.quality) }
    if asJSON {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? enc.encode(rankRows), let s = String(data: d, encoding: .utf8) { print(s) }
    } else if asCSV {
        print("rating,quality,sharpness,status,category,filename,reasons")
        for row in rankRows {
            print("\(row.rating),\(Int(row.quality)),\(row.sharpness),\(row.status),\(row.category),\"\(row.filename)\",\"\(row.reasons)\"")
        }
    } else {
        for row in rankRows {
            print(String(format: "%2d/10 q%3.0f  %-8@ %-14@ %@  %@", row.rating, row.quality, row.status, row.category, row.filename, row.reasons))
        }
    }
    exit(0)
}

if let n = picks {
    for p in QualityScorer.topPicks(urls: urls, analyses: analyses, groups: SceneGrouper.bursts(analyses, prints: printOf), count: n) {
        print(String(format: "%3.0f  %@  %@ — %@ [%@]", p.quality.score, p.quality.verdict.title,
                     p.url.lastPathComponent, p.reason, p.analysis.category.title))
    }
    exit(0)
}

var ai: AIEditor?
if let aiPreset {
    guard let preset = ProviderPreset.preset(id: aiPreset) else { log("unknown provider \(aiPreset)"); exit(1) }
    let env = ProcessInfo.processInfo.environment
    var config = preset.config(apiKey: env["RAWMANCE_API_KEY"] ?? env["BLURFINDER_API_KEY"] ?? "")
    if let aiModel { config.model = aiModel }
    if let aiBase, let u = URL(string: aiBase) { config.baseURL = u }
    ai = AIEditor(client: AIClient(config: config))
}

let semaphore = DispatchSemaphore(value: 0)
Task {
    var aiCalls = 0
    for (gi, g) in groups.enumerated() {
        // One decision per group, made from its best-scoring photo.
        let rep = g.max { QualityScorer.score(analyses[$0]).score < QualityScorer.score(analyses[$1]).score }!
        var base = RuleRecipes.recipe(for: analyses[rep], style: style)
        if let ai, aiCalls < maxAICalls {
            do {
                let preview = ImageLoader.thumbnail(url: urls[rep], maxPixel: 768).flatMap { PhotoRenderer.jpegData($0) }
                base = try await ai.suggestRecipe(analysis: analyses[rep], preview: preview, starting: base, shootBrief: shootBrief)
                if let style { RuleRecipes.applyStyle(style, to: &base) }
                aiCalls += 1
            } catch {
                log("AI failed for group \(gi + 1): \(error.localizedDescription) — using rules")
            }
        }
        for i in g {
            var r = base
            if base.source == "Rules" { r = RuleRecipes.recipe(for: analyses[i], style: style) }
            else { r.straighten = RuleRecipes.recipe(for: analyses[i]).straighten }
            if importXMP, let sidecar = XMPReader.read(for: urls[i]), let xmpRecipe = sidecar.recipe {
                r = xmpRecipe
            }
            applyOverrides(&r)
            if let strength { r.lookStrength = strength }
            let target = RuleRecipes.targetBrightness(for: analyses[i].category, style: r.style)
            let name = urls[i].lastPathComponent
            print("[group \(gi + 1)] \(name): \(analyses[i].category.title) — \(r.scene)\n    \(r.source): \(r.summary)")
            if verbose {
                let a = analyses[i], q = QualityScorer.score(a)
                print("    labels: " + a.labels.map { "\($0.name)=\(String(format: "%.2f", $0.confidence))" }.joined(separator: " "))
                print(String(format: "    faces %d (area %.3f, quality %.2f) aesthetics %.2f sharp %.0f EV %.1f horizon %@ clipH %.3f clipL %.3f mean %.2f quality %.0f %@",
                             a.faceCount, a.faceArea, a.faceQuality ?? -1, a.aesthetics ?? -9, a.sharpness, a.lightEV ?? -1,
                             a.horizonAngle.map { String(format: "%.1f", $0) } ?? "-", a.clipHigh, a.clipLow, a.meanLuma, q.score, q.reasons.joined(separator: ", ")))
            }
            if analyzeOnly { continue }
            let out = outDir.appendingPathComponent(urls[i].deletingPathExtension().lastPathComponent + "." + exportOptions.format.fileExtension)
            do {
                let ev = try PhotoRenderer.shared.export(url: urls[i], recipe: r, to: out, options: exportOptions,
                                                         targetBrightness: target)
                print(String(format: "    → %@ (auto exposure %+.2f EV)", out.path, ev))
                sheetItems.append(ContactSheet.Item(image: out, caption: "\(name) · \(r.style.title)"))
                if writeXMP {
                    if PhotoRenderer.isRAW(urls[i]) {
                        print("    XMP: \(XMPWriter.write(r, autoExposure: ev, for: urls[i]))")
                    } else { print("    XMP: skipped (not a RAW file)") }
                }
            } catch { log("    failed: \(error.localizedDescription)") }
        }
    }
    log("AI calls: \(aiCalls) for \(urls.count) photos")
    if let sheetPath, !sheetItems.isEmpty {
        do {
            let pages = try ContactSheet.writePDF(sheetItems, title: "Contact sheet", to: URL(fileURLWithPath: sheetPath))
            print("contact sheet: \(sheetPath) (\(pages) pages)")
        } catch { log("contact sheet failed: \(error.localizedDescription)") }
    }
    semaphore.signal()
}
semaphore.wait()
