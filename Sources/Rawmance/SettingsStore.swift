import Foundation
import Observation
import RawmanceCore

/// All user settings, persisted in UserDefaults (API keys go to a private file, see KeychainStore).
@MainActor @Observable
final class SettingsStore {
    static let shared = SettingsStore()
    private let d = UserDefaults.standard

    // MARK: General
    var includeNonRaw: Bool { didSet { d.set(includeNonRaw, forKey: "includeNonRaw") } }
    var trashSidecars: Bool { didSet { d.set(trashSidecars, forKey: "trashSidecars") } }
    var deletePermanently: Bool { didSet { d.set(deletePermanently, forKey: "deletePermanently") } }
    /// Parallel file reads. Keep low for spinning external hard drives, higher for SSDs.
    var parallelReads: Int { didSet { d.set(parallelReads, forKey: "parallelReads") } }
    /// Photos per page in the grids (100, 200, 500 or 1000).
    var pageSize: Int { didSet { d.set(pageSize, forKey: "pageSize") } }
    /// Automatically sync status / colour labels to macOS Finder tags.
    var syncFinderTags: Bool { didSet { d.set(syncFinderTags, forKey: "syncFinderTags") } }
    /// Recently scanned folder paths (most recent first, max 10).
    var recentFolders: [String] { didSet { d.set(recentFolders, forKey: "recentFolders") } }
    /// User's starred/favourite look rawValues.
    var favoriteLooks: [String] { didSet { d.set(favoriteLooks, forKey: "favoriteLooks") } }

    // MARK: Export
    enum OutputLocation: String, CaseIterable, Identifiable {
        case editedSubfolder, customFolder
        var id: String { rawValue }
    }
    var outputLocation: OutputLocation { didSet { d.set(outputLocation.rawValue, forKey: "outputLocation") } }
    var customOutputFolder: String { didSet { d.set(customOutputFolder, forKey: "customOutputFolder") } }
    var jpegQuality: Double { didSet { d.set(jpegQuality, forKey: "jpegQuality") } }
    var exportFormat: ExportOptions.Format { didSet { d.set(exportFormat.rawValue, forKey: "exportFormat") } }
    /// A ready-made destination preset; `.custom` uses the individual settings.
    var exportPreset: ExportPreset { didSet { d.set(exportPreset.rawValue, forKey: "exportPreset") } }
    /// 0 = full size.
    var longEdge: Int { didSet { d.set(longEdge, forKey: "longEdge") } }
    var colorSpace: ExportOptions.ColorSpace { didSet { d.set(colorSpace.rawValue, forKey: "colorSpace") } }
    var keepMetadata: Bool { didSet { d.set(keepMetadata, forKey: "keepMetadata") } }
    var skipAlreadyExported: Bool { didSet { d.set(skipAlreadyExported, forKey: "skipAlreadyExported") } }
    /// File name template, e.g. "{name}" or "{date}_{scene}_{seq}".
    var renameTemplate: String { didSet { d.set(renameTemplate, forKey: "renameTemplate") } }
    /// Also write a Lightroom XMP sidecar next to RAW originals.
    var writeXMP: Bool { didSet { d.set(writeXMP, forKey: "writeXMP") } }
    var watermarkText: String { didSet { d.set(watermarkText, forKey: "watermarkText") } }
    var watermarkImagePath: String { didSet { d.set(watermarkImagePath, forKey: "watermarkImagePath") } }
    var watermarkPosition: ExportOptions.WatermarkPosition { didSet { d.set(watermarkPosition.rawValue, forKey: "watermarkPosition") } }
    var watermarkOpacity: Double { didSet { d.set(watermarkOpacity, forKey: "watermarkOpacity") } }
    var watermarkSize: Double { didSet { d.set(watermarkSize, forKey: "watermarkSize") } }
    var autoStraighten: Bool { didSet { d.set(autoStraighten, forKey: "autoStraighten") } }
    /// nil = let the editor choose per scene.
    var defaultStyle: EditStyle? { didSet { d.set(defaultStyle?.rawValue ?? "auto", forKey: "defaultStyle") } }
    /// PDF contact sheet options.
    var pdfColumns: Int { didSet { d.set(pdfColumns, forKey: "pdfColumns") } }
    var pdfDarkTheme: Bool { didSet { d.set(pdfDarkTheme, forKey: "pdfDarkTheme") } }
    var pdfIncludeEXIF: Bool { didSet { d.set(pdfIncludeEXIF, forKey: "pdfIncludeEXIF") } }

    // MARK: AI
    var aiEnabled: Bool { didSet { d.set(aiEnabled, forKey: "aiEnabled") } }
    var providerID: String { didSet { d.set(providerID, forKey: "aiProvider") } }
    var maxAICallsPerBatch: Int { didSet { d.set(maxAICallsPerBatch, forKey: "maxAICalls") } }
    var groupSimilar: Bool { didSet { d.set(groupSimilar, forKey: "groupSimilar") } }
    var groupGapSeconds: Double { didSet { d.set(groupGapSeconds, forKey: "groupGap") } }
    var reviewPass: Bool { didSet { d.set(reviewPass, forKey: "reviewPass") } }
    var sendImages: Bool { didSet { d.set(sendImages, forKey: "sendImages") } }
    var critiqueTopPicks: Bool { didSet { d.set(critiqueTopPicks, forKey: "critiqueTopPicks") } }
    var topPicksCount: Int { didSet { d.set(topPicksCount, forKey: "topPicksCount") } }
    /// Optional global creative direction injected into AI Auto Edit prompts.
    var aiShootBrief: String { didSet { d.set(aiShootBrief, forKey: "aiShootBrief") } }

    init() {
        includeNonRaw = d.object(forKey: "includeNonRaw") as? Bool ?? false
        trashSidecars = d.object(forKey: "trashSidecars") as? Bool ?? true
        deletePermanently = d.object(forKey: "deletePermanently") as? Bool ?? false
        parallelReads = d.object(forKey: "parallelReads") as? Int ?? 4
        pageSize = d.object(forKey: "pageSize") != nil && Pagination.pageSizes.contains(d.integer(forKey: "pageSize")) ? d.integer(forKey: "pageSize") : 100
        syncFinderTags = d.object(forKey: "syncFinderTags") as? Bool ?? false
        recentFolders = d.stringArray(forKey: "recentFolders") ?? []
        favoriteLooks = d.stringArray(forKey: "favoriteLooks") ?? ["vivid", "cinematic", "portra", "golden", "bw"]
        outputLocation = OutputLocation(rawValue: d.string(forKey: "outputLocation") ?? "") ?? .editedSubfolder
        customOutputFolder = d.string(forKey: "customOutputFolder") ?? ""
        jpegQuality = d.object(forKey: "jpegQuality") as? Double ?? 0.9
        exportFormat = ExportOptions.Format(rawValue: d.string(forKey: "exportFormat") ?? "") ?? .jpeg
        exportPreset = ExportPreset(rawValue: d.string(forKey: "exportPreset") ?? "") ?? .custom
        longEdge = d.object(forKey: "longEdge") as? Int ?? 0
        colorSpace = ExportOptions.ColorSpace(rawValue: d.string(forKey: "colorSpace") ?? "") ?? .sRGB
        keepMetadata = d.object(forKey: "keepMetadata") as? Bool ?? true
        skipAlreadyExported = d.object(forKey: "skipAlreadyExported") as? Bool ?? true
        renameTemplate = d.string(forKey: "renameTemplate") ?? "{name}"
        writeXMP = d.object(forKey: "writeXMP") as? Bool ?? false
        watermarkText = d.string(forKey: "watermarkText") ?? ""
        watermarkImagePath = d.string(forKey: "watermarkImagePath") ?? ""
        watermarkPosition = ExportOptions.WatermarkPosition(rawValue: d.string(forKey: "watermarkPosition") ?? "") ?? .bottomRight
        watermarkOpacity = d.object(forKey: "watermarkOpacity") as? Double ?? 0.7
        watermarkSize = d.object(forKey: "watermarkSize") as? Double ?? 2.5
        autoStraighten = d.object(forKey: "autoStraighten") as? Bool ?? true
        defaultStyle = EditStyle(rawValue: d.string(forKey: "defaultStyle") ?? "auto")
        pdfColumns = max(2, min(6, d.object(forKey: "pdfColumns") as? Int ?? 4))
        pdfDarkTheme = d.object(forKey: "pdfDarkTheme") as? Bool ?? false
        pdfIncludeEXIF = d.object(forKey: "pdfIncludeEXIF") as? Bool ?? true
        aiEnabled = d.object(forKey: "aiEnabled") as? Bool ?? false
        providerID = d.string(forKey: "aiProvider") ?? "ollama"
        maxAICallsPerBatch = d.object(forKey: "maxAICalls") as? Int ?? 30
        groupSimilar = d.object(forKey: "groupSimilar") as? Bool ?? true
        groupGapSeconds = d.object(forKey: "groupGap") as? Double ?? 60
        reviewPass = d.object(forKey: "reviewPass") as? Bool ?? false
        sendImages = d.object(forKey: "sendImages") as? Bool ?? true
        critiqueTopPicks = d.object(forKey: "critiqueTopPicks") as? Bool ?? true
        topPicksCount = d.object(forKey: "topPicksCount") as? Int ?? 10
        aiShootBrief = d.string(forKey: "aiShootBrief") ?? ""
    }

    func addRecentFolder(_ url: URL) {
        let p = url.standardizedFileURL.path
        var list = recentFolders.filter { $0 != p && FileManager.default.fileExists(atPath: $0) }
        list.insert(p, at: 0)
        if list.count > 10 { list = Array(list.prefix(10)) }
        recentFolders = list
    }

    func clearRecentFolders() { recentFolders = [] }

    func isFavoriteLook(_ style: EditStyle) -> Bool { favoriteLooks.contains(style.rawValue) }

    func toggleFavoriteLook(_ style: EditStyle) {
        if let idx = favoriteLooks.firstIndex(of: style.rawValue) {
            favoriteLooks.remove(at: idx)
        } else {
            favoriteLooks.append(style.rawValue)
        }
    }

    var favoriteStyles: [EditStyle] {
        favoriteLooks.compactMap(EditStyle.init(rawValue:))
    }

    // MARK: Per-provider model / URL (remembered separately for each provider)

    var preset: ProviderPreset { ProviderPreset.preset(id: providerID) ?? ProviderPreset.all[0] }

    func model(for id: String) -> String { d.string(forKey: "aiModel.\(id)") ?? "" }
    func setModel(_ m: String, for id: String) { d.set(m, forKey: "aiModel.\(id)"); revision += 1 }
    func baseURL(for id: String) -> String { d.string(forKey: "aiBaseURL.\(id)") ?? "" }
    func setBaseURL(_ u: String, for id: String) { d.set(u, forKey: "aiBaseURL.\(id)"); revision += 1 }
    /// Bumped when per-provider values change, so views depending on them refresh.
    var revision = 0

    /// The active AI configuration, or nil when AI is off.
    /// `withKey: false` skips reading the API key: for labels and cache keys that only need the name.
    func aiConfig(withKey: Bool = true) -> AIConfig? {
        guard aiEnabled else { return nil }
        let p = preset
        let wantsKey = withKey && (p.needsKey || p.id == "custom")
        var c = p.config(model: model(for: p.id), baseURL: baseURL(for: p.id),
                         apiKey: wantsKey ? KeychainStore.key(for: p.id) : "")
        if !sendImages { c.supportsVision = false }
        return c
    }

    var exportOptions: ExportOptions {
        var o = ExportOptions()
        o.format = exportFormat
        o.quality = jpegQuality
        o.longEdge = longEdge
        o.colorSpace = colorSpace
        o.keepMetadata = keepMetadata
        o.watermarkText = watermarkText
        o.watermarkImagePath = watermarkImagePath
        o.watermarkPosition = watermarkPosition
        o.watermarkOpacity = watermarkOpacity
        o.watermarkSize = watermarkSize
        return exportPreset.options(base: o)
    }

    static let templateTokens = ["{name}", "{date}", "{time}", "{seq}", "{scene}", "{look}", "{camera}", "{rating}"]

    /// File name (without extension) from the template. Unsafe characters are replaced.
    func fileName(for source: URL, analysis: SceneAnalysis?, recipe: EditRecipe?, seq: Int, rating: Int?) -> String {
        let base = source.deletingPathExtension().lastPathComponent
        var t = renameTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { t = "{name}" }
        let date: Date = analysis?.captureDate.map { Date(timeIntervalSince1970: $0) }
            ?? (try? source.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
        let df = DateFormatter(); df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd"; let ds = df.string(from: date)
        df.dateFormat = "HHmmss"; let ts = df.string(from: date)
        let values: [String: String] = [
            "{name}": base, "{date}": ds, "{time}": ts, "{seq}": String(format: "%04d", seq),
            "{scene}": analysis?.category.title ?? "Photo", "{look}": recipe?.style.title ?? "Natural",
            "{camera}": analysis?.camera ?? "Camera", "{rating}": rating.map(String.init) ?? "",
        ]
        for (k, v) in values { t = t.replacingOccurrences(of: k, with: v) }
        let bad = CharacterSet(charactersIn: "/:\\?%*|\"<>").union(.newlines).union(.controlCharacters)
        t = t.components(separatedBy: bad).joined(separator: "-").trimmingCharacters(in: .whitespaces)
        if t.hasPrefix(".") { t = "_" + t.dropFirst() }
        return t.isEmpty ? base : String(t.prefix(200))
    }

    /// Where the edited file of `source` goes: mirrors the folder structure below `root`.
    func outputURL(for source: URL, root: URL?, name fileBase: String? = nil) -> URL {
        let name = (fileBase ?? source.deletingPathExtension().lastPathComponent) + "." + exportOptions.format.fileExtension
        let base: URL
        switch outputLocation {
        case .customFolder where !customOutputFolder.isEmpty:
            base = URL(fileURLWithPath: customOutputFolder, isDirectory: true)
        default:
            base = (root ?? source.deletingLastPathComponent()).appendingPathComponent("Edited", isDirectory: true)
        }
        if let root, source.path.hasPrefix(root.path + "/") {
            let rel = source.deletingLastPathComponent().path.dropFirst(root.path.count).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return rel.isEmpty ? base.appendingPathComponent(name) : base.appendingPathComponent(rel, isDirectory: true).appendingPathComponent(name)
        }
        return base.appendingPathComponent(name)
    }
}
