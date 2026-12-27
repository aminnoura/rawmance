import Foundation
import Observation
import RawmanceCore

/// A saved set of edit settings. Applying a preset changes the look, light, colour, detail and
/// effects of a photo but never its crop/rotation, which belong to one particular photo.
struct UserPreset: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var recipe: EditRecipe
}

/// User presets, stored as JSON at ~/Library/Application Support/Rawmance/presets.json.
@MainActor @Observable
final class PresetStore {
    static let shared = PresetStore()
    private(set) var presets: [UserPreset] = []

    let fileURL = AppPaths.support.appendingPathComponent("presets.json")

    init() {
        if let data = try? Data(contentsOf: fileURL),
           let list = try? JSONDecoder().decode([UserPreset].self, from: data) {
            presets = list
        }
    }

    func add(name: String, recipe: EditRecipe) {
        var r = recipe
        r.scene = ""; r.source = ""
        r.crop = nil; r.straighten = 0; r.quarterTurns = 0; r.flipHorizontal = false; r.flipVertical = false
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let preset = UserPreset(name: trimmed.isEmpty ? "Preset \(presets.count + 1)" : trimmed, recipe: r)
        if let i = presets.firstIndex(where: { $0.name == preset.name }) { presets[i].recipe = r } else { presets.append(preset) }
        save()
    }

    func delete(_ preset: UserPreset) {
        presets.removeAll { $0.id == preset.id }
        save()
    }

    /// Exports all presets to a JSON file (to share or back up).
    func export(to url: URL) throws {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(presets).write(to: url, options: .atomic)
    }

    /// Imports presets from a JSON file made by `export`; presets with the same name are replaced.
    /// Returns how many were imported.
    @discardableResult
    func importPresets(from url: URL) throws -> Int {
        let list = try JSONDecoder().decode([UserPreset].self, from: Data(contentsOf: url))
        for p in list { add(name: p.name, recipe: p.recipe) }
        return list.count
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try enc.encode(presets).write(to: fileURL, options: .atomic)
        } catch {
            NSLog("Rawmance: couldn't save presets: \(error.localizedDescription)")
        }
    }
}
