import Foundation
import CoreGraphics
import CryptoKit

/// A boxed object the finder looks for: the user's original choice, or a photo they fixed / confirmed.
public struct AlignReferenceSpec: Codable, Sendable, Hashable {
    public var path: String
    /// Normalised (0…1, top-left origin) in the upright photo.
    public var box: CGRect
    public init(path: String, box: CGRect) { self.path = path; self.box = box }
    public var url: URL { URL(fileURLWithPath: path) }
}

/// What is known about one photo of an Align session.
public struct AlignPhotoState: Codable, Sendable, Hashable {
    public var size: Int
    public var modified: Double
    /// Width / height of the upright photo (0 until it has been looked at).
    public var aspect: Double = 0
    /// The finder has looked at this photo.
    public var searched = false
    public var detection: ObjectFinder.Detection?
    /// Box set (or confirmed) by the user; wins over `detection`.
    public var manual: CGRect?
    public var excluded = false
    /// Use a shifted crop even though the object can't be put exactly on the spot.
    public var includeAnyway = false
    /// Long side of the full photo in pixels (nil until known): how far it can be zoomed.
    public var pixels: Int?
    public init(size: Int, modified: Double) { self.size = size; self.modified = modified }

    /// The box used for cropping.
    public var box: CGRect? { manual ?? detection?.box }
}

/// One Align project: which object, how to crop, and what was found in each photo of a folder.
public struct AlignSession: Codable, Sendable {
    public var folder: String
    /// First = the user's own box; the rest come from fixes and confirmations.
    public var references: [AlignReferenceSpec] = []
    public var settings = AlignSettings()
    public var photos: [String: AlignPhotoState] = [:]
    /// Export choices.
    public var secondsPerSlide = 1.5
    public var crossfade = 0.3
    public var exportJPEG = true
    public var exportMovie = true
    public var applyEdits = true
    /// Which measuring the saved boxes were made with (older sessions: nil). Older boxes of a ball
    /// are measured again by its outline when the session is opened.
    public var measureVersion: Int?
    public static let currentMeasureVersion = 2

    public init(folder: String) { self.folder = folder; measureVersion = Self.currentMeasureVersion }

    /// Width / height of the reference photo (for the "as shot" slide shape).
    public var referenceAspect: Double {
        references.first.flatMap { photos[$0.path]?.aspect }.flatMap { $0 > 0 ? $0 : nil } ?? 1.5
    }

    /// Switches "same framing" to "same object size", keeping the object's own slide as it is.
    public mutating func useSameObjectSize() {
        guard case .frameFraction(let f) = settings.sizeMode, let ref = references.first else { return }
        let R = settings.aspect.ratio(photoAspect: referenceAspect)
        let k = AlignCrop.objectMultiple(matching: f, objectBox: ref.box, photoAspect: referenceAspect, aspectRatio: R)
        settings.sizeMode = .objectMultiple(min(max(k, 2), 40))
    }

    public enum Status: String, Sendable, CaseIterable {
        case pending, ready, unsure, tooCloseToEdge, tooSmall, notFound, excluded
    }

    /// Where a photo stands, and its crop when it has one.
    public func status(_ path: String) -> (Status, CGRect?) {
        guard let p = photos[path] else { return (.pending, nil) }
        if p.excluded { return (.excluded, nil) }
        guard let box = p.box else { return (p.searched ? .notFound : .pending, nil) }
        let aspect = p.aspect > 0 ? p.aspect : referenceAspect
        let r = AlignCrop.rect(objectBox: box, photoAspect: aspect, referenceAspect: referenceAspect,
                               settings: settings, allowShift: p.includeAnyway)
        guard let crop = r.rect else { return (.tooCloseToEdge, nil) }
        if settings.maxUpscale > 0, !p.includeAnyway, let px = p.pixels,
           AlignCrop.upscale(crop: crop, photoAspect: aspect, nativeLong: px, settings: settings,
                             referenceAspect: referenceAspect) > settings.maxUpscale + 1e-9 {
            return (.tooSmall, crop)
        }
        if p.manual == nil, (p.detection?.confidence ?? 0) < ObjectFinder.unsureBelow { return (.unsure, crop) }
        return (.ready, crop)
    }
}

/// Saves Align sessions per folder in ~/Library/Application Support/Rawmance/align/.
public final class AlignStore: @unchecked Sendable {
    public static let shared = AlignStore()
    private let directory: URL

    public init(directory: URL = AppPaths.support.appendingPathComponent("align", isDirectory: true)) {
        self.directory = directory
    }

    func file(for folder: String) -> URL {
        let hash = SHA256.hash(data: Data(folder.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("\(hash).json")
    }

    /// The saved session for `folder`, without photos that changed or disappeared since.
    public func load(folder: URL) -> AlignSession? {
        guard let data = try? Data(contentsOf: file(for: folder.path)),
              var s = try? JSONDecoder().decode(AlignSession.self, from: data), s.folder == folder.path else { return nil }
        s.photos = s.photos.filter { path, state in
            guard let (size, mod) = TextIndex.fileInfo(URL(fileURLWithPath: path)) else { return false }
            return size == state.size && abs(mod - state.modified) < 1
        }
        s.references = s.references.filter { FileManager.default.fileExists(atPath: $0.path) }
        return s
    }

    public func save(_ session: AlignSession) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(session) {
            try? data.write(to: file(for: session.folder), options: .atomic)
        }
    }

    public func delete(folder: URL) {
        try? FileManager.default.removeItem(at: file(for: folder.path))
    }

    /// Fresh state for `url` (file size and date), or nil if it can't be read.
    public static func newState(_ url: URL) -> AlignPhotoState? {
        TextIndex.fileInfo(url).map { info in
            var st = AlignPhotoState(size: info.0, modified: info.1)
            st.pixels = ImageLoader.nativeLongEdge(url)
            return st
        }
    }
}
