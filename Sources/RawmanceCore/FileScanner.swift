import Foundation

public struct FoundFile: Sendable, Hashable {
    public let url: URL
    public let size: Int
    /// Modification date as seconds since 1970.
    public let modified: Double

    public init(url: URL, size: Int, modified: Double) {
        self.url = url
        self.size = size
        self.modified = modified
    }
}

public enum FileScanner {
    public static let rawExtensions: Set<String> = [
        "3fr", "ari", "arw", "bay", "cr2", "cr3", "crw", "dcr", "dng", "erf", "fff", "gpr",
        "iiq", "k25", "kdc", "mef", "mos", "mrw", "nef", "nrw", "orf", "pef", "raf", "raw",
        "rw2", "rwl", "sr2", "srf", "srw", "x3f",
    ]
    public static let otherImageExtensions: Set<String> = ["jpg", "jpeg", "heic", "heif", "png", "tif", "tiff"]

    /// Skip anything absurdly large (e.g. disk images that happen to end in .raw).
    static let maxFileSize = 1_000_000_000

    /// Recursively finds image files under `folder`. Hidden files, macOS "._" AppleDouble files
    /// (common on exFAT external drives) and package contents are skipped.
    public static func findImages(
        in folder: URL,
        extensions: Set<String>,
        skipFolderNames: Set<String> = [],
        isCancelled: () -> Bool = { false },
        progress: (Int) -> Void = { _ in }
    ) -> [FoundFile] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        guard let enumerator = FileManager.default.enumerator(
            at: folder,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { _, _ in true } // keep going past unreadable folders
        ) else { return [] }

        var found: [FoundFile] = []
        for case let url as URL in enumerator {
            if isCancelled() { break }
            if !skipFolderNames.isEmpty, skipFolderNames.contains(url.lastPathComponent),
               (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                enumerator.skipDescendants()
                continue
            }
            guard extensions.contains(url.pathExtension.lowercased()),
                  !url.lastPathComponent.hasPrefix("._") else { continue }
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else { continue }
            let size = values.fileSize ?? 0
            guard size < maxFileSize else { continue }
            found.append(FoundFile(
                url: url.standardizedFileURL, size: size,
                modified: values.contentModificationDate?.timeIntervalSince1970 ?? 0
            ))
            if found.count % 50 == 0 { progress(found.count) }
        }
        progress(found.count)
        return found.sorted { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
    }
}
