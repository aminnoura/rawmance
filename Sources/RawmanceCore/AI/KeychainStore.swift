import Foundation

/// API keys, stored in a file only the current user can read
/// (~/Library/Application Support/Rawmance/api-keys.json, permissions 600).
///
/// They used to live in the login Keychain, but macOS ties a Keychain item to the exact build of an
/// app that isn't signed by an Apple Developer team, so every rebuild asked for the login password.
/// The app no longer touches the Keychain at all; a key that was only there is entered again in
/// Settings → AI.
public enum KeychainStore {
    private struct Stored: Codable {
        var keys: [String: String] = [:]
        /// Kept for files written by the previous version (unused).
        var migrated: [String]? = nil
    }

    public static var fileURL: URL {
        AppPaths.support.appendingPathComponent("api-keys.json")
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var loaded: Stored?

    private static func state() -> Stored {
        if let loaded { return loaded }
        let s = (try? Data(contentsOf: fileURL)).flatMap { try? JSONDecoder().decode(Stored.self, from: $0) } ?? Stored()
        loaded = s
        return s
    }

    private static func write(_ s: Stored) {
        loaded = s
        let fm = FileManager.default
        let dir = fileURL.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(s) else { return }
        // Create with owner-only permissions before any secret is written into it.
        if !fm.fileExists(atPath: fileURL.path) {
            fm.createFile(atPath: fileURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        try? data.write(to: fileURL, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    public static func key(for provider: String) -> String {
        lock.withLock {
            state().keys[provider] ?? ""
        }
    }

    public static func setKey(_ key: String, for provider: String) {
        let key = clean(key)
        lock.withLock {
            var s = state()
            guard s.keys[provider, default: ""] != key else { return } // unchanged: no write
            if key.isEmpty { s.keys.removeValue(forKey: provider) } else { s.keys[provider] = key }
            write(s)
        }
    }

    /// Pasted keys often carry a trailing newline, spaces or invisible characters; any of them
    /// makes the Authorization header invalid (some providers then fail the request outright).
    public static func clean(_ key: String) -> String {
        let invisible = CharacterSet.whitespacesAndNewlines
            .union(.controlCharacters)
            .union(CharacterSet(charactersIn: "\u{200B}\u{200C}\u{200D}\u{2060}\u{FEFF}\"'“”‘’"))
        return String(key.unicodeScalars.filter { !invisible.contains($0) })
    }
}
