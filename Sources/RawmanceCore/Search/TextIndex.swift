import Foundation
import CoreGraphics
import ImageIO
import Vision

/// One piece of text found in a photo.
public struct RecognizedText: Codable, Sendable, Hashable {
    /// Best reading.
    public var text: String
    /// Other likely readings (Vision's next candidates), searched too.
    public var alternatives: [String]
    /// Where it is, normalised 0…1 with a top-left origin, in the upright photo.
    public var box: CGRect
    public var confidence: Float

    public init(text: String, alternatives: [String] = [], box: CGRect, confidence: Float) {
        self.text = text; self.alternatives = alternatives; self.box = box; self.confidence = confidence
    }
}

/// Text found in one photo.
public struct TextIndexEntry: Codable, Sendable {
    public var size: Int
    public var modified: Double
    public var version: Int
    /// true when read with the slower "small text" pass.
    public var thorough: Bool
    /// Width / height of the upright photo, to place the boxes.
    public var aspect: Double
    public var items: [RecognizedText]
}

/// On-device text recognition (Apple Vision): race bib numbers, signs, shirts, captions…
public enum TextRecognizer {
    /// Bump when recognition changes so photos are read again.
    public static let version = 1

    /// Reads the text in `url`. `thorough` decodes the full image and also reads four overlapping
    /// quarters, which finds small or distant text (bibs in a crowd) at about 5× the time.
    public static func recognize(url: URL, thorough: Bool) -> (aspect: Double, items: [RecognizedText])? {
        guard let image = loadImage(url: url, maxPixel: thorough ? 6000 : 3000, fullDecode: thorough) else { return nil }
        let aspect = Double(image.width) / Double(max(image.height, 1))
        var items = read(image, region: CGRect(x: 0, y: 0, width: 1, height: 1))
        if thorough {
            // 2×2 tiles, each 60 % of the frame so text on a seam is whole in at least one tile.
            let s = 0.6
            for (x, y) in [(0.0, 0.0), (1 - s, 0.0), (0.0, 1 - s), (1 - s, 1 - s)] {
                let r = CGRect(x: x, y: y, width: s, height: s)
                let px = CGRect(x: r.minX * Double(image.width), y: r.minY * Double(image.height),
                                width: r.width * Double(image.width), height: r.height * Double(image.height)).integral
                guard let tile = image.cropping(to: px) else { continue }
                items += read(tile, region: r)
            }
            items = dedupe(items)
        }
        return (aspect, items)
    }

    /// Text in `image`, with boxes mapped from the image into `region` of the whole photo.
    static func read(_ image: CGImage, region: CGRect) -> [RecognizedText] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        // Language correction turns numbers into words ("11584" → "1158 4"); off is better for bibs.
        request.usesLanguageCorrection = false
        request.minimumTextHeight = 0.012
        request.automaticallyDetectsLanguage = true
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        guard (try? handler.perform([request])) != nil, let results = request.results else { return [] }
        return results.compactMap { obs in
            let candidates = obs.topCandidates(3)
            guard let best = candidates.first else { return nil }
            let text = best.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let b = obs.boundingBox // bottom-left origin, normalised to `image`
            let box = CGRect(x: region.minX + b.minX * region.width,
                             y: region.minY + (1 - b.maxY) * region.height,
                             width: b.width * region.width, height: b.height * region.height)
            let alts = candidates.dropFirst().map { $0.string }.filter { $0 != best.string }
            return RecognizedText(text: text, alternatives: Array(alts), box: box, confidence: best.confidence)
        }
    }

    /// Drops repeats of the same text found in overlapping tiles (keeps the most confident).
    static func dedupe(_ items: [RecognizedText]) -> [RecognizedText] {
        var kept: [RecognizedText] = []
        for it in items.sorted(by: { $0.confidence > $1.confidence }) {
            let key = TextSearch.normalize(it.text)
            let dup = kept.contains { k in
                TextSearch.normalize(k.text) == key && k.box.intersects(it.box)
            }
            if !dup { kept.append(it) }
        }
        return kept
    }

    /// Upright image of at most `maxPixel`. `fullDecode` ignores the small preview embedded in RAW files.
    static func loadImage(url: URL, maxPixel: Int, fullDecode: Bool) -> CGImage? {
        guard !fullDecode else {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
            else { return nil }
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
        }
        return ImageLoader.thumbnail(url: url, maxPixel: maxPixel)
    }
}

/// Matching a typed query against recognised text.
public enum TextSearch {
    public struct Match: Sendable, Hashable {
        public var item: RecognizedText
        /// The whole piece of text (or a whole number in it) equals the query, not just contains it.
        public var exact: Bool
    }

    /// Uppercase letters and digits only ("No. 11 584" → "NO11584").
    public static func normalize(_ s: String) -> String {
        String(s.uppercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    /// Letters text recognition often reads in place of digits on bibs and shirts.
    static let digitLookalikes: [Character: Character] = [
        "O": "0", "D": "0", "Q": "0", "I": "1", "L": "1", "|": "1", "Z": "2", "S": "5", "B": "8", "G": "6",
    ]

    /// Every number in `s`, reading look-alike letters as digits when they sit in a run with a real
    /// digit ("11S84" → "11584"), plus neighbouring numbers joined across one space, dash or dot,
    /// since bibs are often printed or read in two groups ("115 84" → "115", "84", "11584").
    static func numbers(in s: String) -> [String] {
        var runs: [(digits: String, gapBefore: Bool)] = []
        var cur = "", curHasDigit = false, gap = 0
        func flush() {
            if curHasDigit {
                runs.append((String(cur.compactMap { $0.isNumber ? $0 : digitLookalikes[$0] }), gap == 1))
            } else if !cur.isEmpty { runs.append(("", false)) }
            cur = ""; curHasDigit = false; gap = 0
        }
        for c in s.uppercased() {
            if c.isASCII && c.isNumber { cur.append(c); curHasDigit = true }
            else if digitLookalikes[c] != nil { cur.append(c) }
            else {
                if !cur.isEmpty { flush() }
                gap += (c == " " || c == "-" || c == ".") ? 1 : 2
            }
        }
        flush()
        var out = runs.map(\.digits).filter { !$0.isEmpty }
        for (a, b) in zip(runs, runs.dropFirst()) where !a.digits.isEmpty && !b.digits.isEmpty && b.gapBefore {
            out.append(a.digits + b.digits)
        }
        return out
    }

    /// Queries typed as "11584, 2033 ; finish" → ["11584", "2033", "finish"].
    public static func terms(_ query: String) -> [String] {
        query.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !normalize($0).isEmpty }
    }

    /// Matches of one search term in a photo's text (any one of `terms` per call site).
    public static func matches(_ term: String, in items: [RecognizedText]) -> [Match] {
        let q = normalize(term)
        guard !q.isEmpty else { return [] }
        let numeric = q.allSatisfy(\.isNumber)
        var out: [Match] = []
        for it in items {
            let readings = [it.text] + it.alternatives
            var hit = false, exact = false
            for r in readings {
                if numeric {
                    let nums = numbers(in: r)
                    if nums.contains(q) { hit = true; exact = true; break }
                    if nums.contains(where: { $0.contains(q) }) || normalize(r).contains(q) { hit = true }
                } else {
                    let n = normalize(r)
                    if n == q { hit = true; exact = true; break }
                    if n.contains(q) { hit = true }
                }
            }
            if hit { out.append(Match(item: it, exact: exact)) }
        }
        // Text split over two lines ("115" above "84"): join neighbours, numbers only.
        if numeric && out.isEmpty {
            let sorted = items.sorted { ($0.box.minY, $0.box.minX) < ($1.box.minY, $1.box.minX) }
            for (a, b) in zip(sorted, sorted.dropFirst()) where abs(a.box.midX - b.box.midX) < max(a.box.width, b.box.width)
                && b.box.minY - a.box.maxY < a.box.height * 1.5 {
                if (numbers(in: a.text).first ?? "") + (numbers(in: b.text).first ?? "") == q {
                    out.append(Match(item: RecognizedText(text: a.text + " " + b.text, box: a.box.union(b.box),
                                                          confidence: min(a.confidence, b.confidence)), exact: true))
                }
            }
        }
        return out
    }
}

/// Persistent store of the text found in each photo, in
/// ~/Library/Application Support/Rawmance/text-index.plist. An entry is valid while the file's
/// size and modification date are unchanged.
public final class TextIndex: @unchecked Sendable {
    public static let shared = TextIndex()
    private let file: URL
    private let lock = NSLock()
    private var entries: [String: TextIndexEntry] = [:]
    private var dirty = false
    private var saveScheduled = false
    private let saveQueue = DispatchQueue(label: "Rawmance.TextIndex.save", qos: .utility)

    public init(file: URL = AppPaths.support.appendingPathComponent("text-index.plist")) {
        self.file = file
        if let data = try? Data(contentsOf: file),
           let e = try? PropertyListDecoder().decode([String: TextIndexEntry].self, from: data) {
            entries = e
        }
    }

    static func fileInfo(_ url: URL) -> (Int, Double)? {
        guard let v = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else { return nil }
        return (v.fileSize ?? 0, v.contentModificationDate?.timeIntervalSince1970 ?? 0)
    }

    /// Valid entry for `url`; with `thorough`, only one made by the thorough pass counts.
    public func entry(for url: URL, thorough: Bool = false) -> TextIndexEntry? {
        guard let (size, mod) = Self.fileInfo(url) else { return nil }
        return lock.withLock {
            guard let e = entries[url.path], e.size == size, abs(e.modified - mod) < 1,
                  e.version == TextRecognizer.version, !thorough || e.thorough else { return nil }
            return e
        }
    }

    /// Cached text, or read it now (and cache). nil if the image can't be read.
    public func text(for url: URL, thorough: Bool) -> TextIndexEntry? {
        if let e = entry(for: url, thorough: thorough) { return e }
        guard let (size, mod) = Self.fileInfo(url),
              let r = TextRecognizer.recognize(url: url, thorough: thorough) else { return nil }
        let e = TextIndexEntry(size: size, modified: mod, version: TextRecognizer.version,
                               thorough: thorough, aspect: r.aspect, items: r.items)
        lock.withLock {
            entries[url.path] = e
            dirty = true
            if !saveScheduled {
                saveScheduled = true
                saveQueue.asyncAfter(deadline: .now() + 5) { [weak self] in self?.save() }
            }
        }
        return e
    }

    public var count: Int { lock.withLock { entries.count } }

    public func clear() {
        lock.withLock { entries.removeAll(); dirty = true }
        save()
    }

    public func save() {
        let snapshot: [String: TextIndexEntry]? = lock.withLock {
            saveScheduled = false
            guard dirty else { return nil }
            dirty = false
            return entries
        }
        guard let snapshot else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = PropertyListEncoder(); enc.outputFormat = .binary
        if let data = try? enc.encode(snapshot) { try? data.write(to: file, options: .atomic) }
    }
}
