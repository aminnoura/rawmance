import Foundation

/// Where Rawmance keeps its data, and the one-time copy of data saved under the app's old name,
/// Blur Finder.
public enum AppPaths {
    static let folderName = "Rawmance"
    static let oldFolderName = "BlurFinder"
    static let oldBundleID = "local.blurfinder.app"

    /// ~/Library/Application Support/Rawmance. `RAWMANCE_SUPPORT_DIR` overrides it; unit tests get a
    /// temporary folder, so they never touch real data.
    public static let support: URL = {
        if let dir = ProcessInfo.processInfo.environment["RAWMANCE_SUPPORT_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: dir, isDirectory: true)
        }
        if NSClassFromString("XCTestCase") != nil {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("RawmanceTests-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        }
        return prepare(in: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0])
    }()

    /// Returns the data folder inside `base`. If it doesn't exist yet but Blur Finder's does, that is
    /// copied first (a clone on APFS: instant, and it takes no extra space). The old folder is left alone.
    static func prepare(in base: URL) -> URL {
        let fm = FileManager.default
        let new = base.appendingPathComponent(folderName, isDirectory: true)
        let old = base.appendingPathComponent(oldFolderName, isDirectory: true)
        guard !fm.fileExists(atPath: new.path), fm.fileExists(atPath: old.path) else { return new }
        // Copied under a temporary name, so an interrupted copy is never taken for the real folder.
        let partial = base.appendingPathComponent(".\(folderName)-\(UUID().uuidString)", isDirectory: true)
        do {
            // Cloning the folder in one call is much faster than copyItem, which clones file by file
            // (the edit cache can hold 100,000 files). It only works on APFS.
            if clonefile(old.path, partial.path, 0) != 0 { try fm.copyItem(at: old, to: partial) }
            try fm.moveItem(at: partial, to: new)
        } catch {
            try? fm.removeItem(at: partial)
            NSLog("Rawmance: couldn't copy Blur Finder's data: \(error.localizedDescription)")
        }
        return new
    }

    /// Copies Blur Finder's settings once. Settings already made in Rawmance win.
    public static func importOldSettings(into defaults: UserDefaults = .standard,
                                         from old: [String: Any]? = nil) {
        let done = "importedBlurFinderSettings"
        guard !defaults.bool(forKey: done) else { return }
        for (key, value) in old ?? defaults.persistentDomain(forName: oldBundleID) ?? [:]
        where defaults.object(forKey: key) == nil {
            defaults.set(value, forKey: key)
        }
        defaults.set(true, forKey: done)
    }
}
