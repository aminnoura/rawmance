import Foundation
import CoreGraphics

/// Reads Adobe Camera Raw / Lightroom `.xmp` sidecar files so edits, ratings, flags and crops
/// created in Lightroom, Bridge or darktable (or written earlier by Rawmance) can be imported.
public enum XMPReader {
    public struct ImportedSidecar: Sendable {
        public var recipe: EditRecipe?
        public var rating: Int?
        public var flag: TriageFlag?
        public var colorLabel: ColorLabel?
    }

    /// Reads an `.xmp` sidecar for `original` (checks `IMG_0001.xmp`, `IMG_0001.XMP`, `IMG_0001.CR3.xmp`).
    public static func read(for original: URL) -> ImportedSidecar? {
        let base = original.deletingPathExtension()
        let candidates = [
            base.appendingPathExtension("xmp"),
            base.appendingPathExtension("XMP"),
            original.appendingPathExtension("xmp"),
            original.appendingPathExtension("XMP"),
        ]
        for url in candidates where FileManager.default.fileExists(atPath: url.path) {
            if let text = try? String(contentsOf: url, encoding: .utf8) {
                return parse(xmp: text)
            }
        }
        return nil
    }

    public static func parse(xmp text: String) -> ImportedSidecar? {
        guard text.contains("xmpmeta") || text.contains("rdf:Description") else { return nil }
        func attr(_ key: String) -> String? {
            for pattern in [
                #"\#(key)\s*=\s*"([^"]*)""#,
                #"<\#(key)>([^<]*)</\#(key)>"#,
            ] {
                if let r = text.range(of: pattern, options: .regularExpression) {
                    let sub = String(text[r])
                    if let q1 = sub.firstIndex(of: "\""), let q2 = sub.lastIndex(of: "\""), q1 < q2 {
                        return String(sub[sub.index(after: q1)..<q2])
                    }
                    if let c1 = sub.firstIndex(of: ">"), let c2 = sub.lastIndex(of: "<"), c1 < c2 {
                        return String(sub[sub.index(after: c1)..<c2])
                    }
                }
            }
            return nil
        }
        func num(_ key: String) -> Double? {
            attr(key).flatMap { Double($0.trimmingCharacters(in: CharacterSet(charactersIn: " +"))) }
        }

        var result = ImportedSidecar()
        if let xmpRating = num("xmp:Rating").map({ Int($0.rounded()) }) {
            if xmpRating == -1 {
                result.flag = .reject
            } else if xmpRating >= 1 && xmpRating <= 5 {
                // Convert 1–5 star Lightroom rating to Rawmance's 1–10 scale (2×).
                result.rating = min(10, max(1, xmpRating * 2))
            } else if xmpRating > 5 && xmpRating <= 10 {
                result.rating = xmpRating
            }
        }
        if let label = attr("xmp:Label")?.lowercased() {
            result.colorLabel = ColorLabel.allCases.first { label.contains($0.rawValue) }
        }

        var r = EditRecipe()
        var hasEdit = false
        if let ev = num("crs:Exposure2012") { r.exposure = ev; r.autoExposure = false; hasEdit = true }
        if let c = num("crs:Contrast2012") { r.contrast = c / 2; hasEdit = true }
        if let h = num("crs:Highlights2012") { r.highlights = h; hasEdit = true }
        if let s = num("crs:Shadows2012") { r.shadows = s; hasEdit = true }
        if let w = num("crs:Whites2012") { r.whites = w; hasEdit = true }
        if let b = num("crs:Blacks2012") { r.blacks = b; hasEdit = true }
        if let t = num("crs:Texture") { r.texture = t; hasEdit = true }
        if let cl = num("crs:Clarity2012") { r.clarity = cl / 0.8; hasEdit = true }
        if let dh = num("crs:Dehaze") { r.dehaze = dh / 0.8; hasEdit = true }
        if let v = num("crs:Vibrance") { r.vibrance = v; hasEdit = true }
        if let sat = num("crs:Saturation") { r.saturation = sat; hasEdit = true }
        if let sh = num("crs:Sharpness") { r.sharpen = sh / 1.2; hasEdit = true }
        if let nr = num("crs:LuminanceSmoothing") { r.noiseReduction = nr / 0.8; hasEdit = true }
        if let vig = num("crs:PostCropVignetteAmount") { r.vignette = max(0, -vig / 0.8); hasEdit = true }
        if let gr = num("crs:GrainAmount") { r.grain = gr; hasEdit = true }
        if let gs = num("crs:GrainSize") { r.grainSize = gs; hasEdit = true }
        if attr("crs:ConvertToGrayscale")?.lowercased() == "true" { r.style = .bw; hasEdit = true }
        if let ang = num("crs:CropAngle") { r.straighten = -ang; hasEdit = true }
        if attr("crs:HasCrop")?.lowercased() == "true",
           let l = num("crs:CropLeft"), let top = num("crs:CropTop"),
           let right = num("crs:CropRight"), let bot = num("crs:CropBottom"),
           right > l, bot > top {
            r.crop = CGRect(x: l, y: top, width: right - l, height: bot - top)
            hasEdit = true
        }
        if hasEdit {
            r.source = "XMP"
            result.recipe = r.clamped()
        }
        return (result.recipe != nil || result.rating != nil || result.flag != nil || result.colorLabel != nil) ? result : nil
    }
}
