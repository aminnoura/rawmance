import Foundation

/// Writes an edit as an XMP sidecar (Adobe Camera Raw / Lightroom `crs:` settings) next to the
/// original RAW, so the edit opens in Lightroom non-destructively. The mapping is approximate
/// (Rawmance's tools aren't identical to Adobe's) and white balance is left as shot, because
/// Lightroom stores absolute Kelvin values while Rawmance stores a shift.
public enum XMPWriter {
    static let marker = "Rawmance"
    /// Also ours: sidecars written before the app was renamed.
    static let ownMarkers = [marker, "BlurFinder"]
    private static func isOwn(_ xmp: String) -> Bool { ownMarkers.contains { xmp.contains($0) } }

    /// Path of the sidecar for `original` (e.g. IMG_0001.CR3 → IMG_0001.xmp).
    public static func sidecarURL(for original: URL) -> URL {
        original.deletingPathExtension().appendingPathExtension("xmp")
    }

    public enum Outcome { case written, skippedForeign, failed(String) }

    /// Deletes the sidecar of `original` if Rawmance wrote it (sidecars from other apps are kept).
    @discardableResult
    public static func removeOwn(for original: URL) -> Bool {
        let url = sidecarURL(for: original)
        guard let existing = try? String(contentsOf: url, encoding: .utf8), isOwn(existing) else { return false }
        return (try? FileManager.default.removeItem(at: url)) != nil
    }

    /// Writes the sidecar. An existing sidecar made by another app (Lightroom, Capture One, …) is
    /// never overwritten.
    @discardableResult
    public static func write(_ recipe: EditRecipe, autoExposure: Double, for original: URL) -> Outcome {
        let url = sidecarURL(for: original)
        if let existing = try? String(contentsOf: url, encoding: .utf8), !isOwn(existing) {
            return .skippedForeign
        }
        do {
            try xmp(recipe, autoExposure: autoExposure).write(to: url, atomically: true, encoding: .utf8)
            return .written
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    static func xmp(_ r: EditRecipe, autoExposure: Double) -> String {
        var a: [(String, String)] = [
            ("crs:Version", "15.0"), ("crs:ProcessVersion", "11.0"), ("crs:WhiteBalance", "As Shot"),
        ]
        func n(_ key: String, _ v: Double, _ scale: Double = 1, lo: Double = -100, hi: Double = 100) {
            let x = min(max(v * scale, lo), hi)
            let i = Int(x.rounded())
            a.append(("crs:" + key, lo >= 0 ? "\(i)" : i >= 0 ? "+\(i)" : "\(i)"))
        }
        let ev = r.exposure + autoExposure
        a.append(("crs:Exposure2012", String(format: "%+.2f", min(max(ev, -5), 5))))
        n("Contrast2012", r.contrast, 2)
        n("Highlights2012", r.highlights); n("Shadows2012", r.shadows)
        n("Whites2012", r.whites); n("Blacks2012", r.blacks)
        n("Texture", r.texture); n("Clarity2012", r.clarity, 0.8); n("Dehaze", r.dehaze, 0.8)
        n("Vibrance", r.vibrance); n("Saturation", r.saturation)
        n("Sharpness", r.sharpen, 1.2, lo: 0, hi: 150)
        n("LuminanceSmoothing", r.noiseReduction, 0.8, lo: 0, hi: 100)
        if r.vignette > 0 { n("PostCropVignetteAmount", -r.vignette, 0.8) }
        if r.grain > 0 { n("GrainAmount", r.grain, 1, lo: 0, hi: 100); n("GrainSize", r.grainSize, 1, lo: 0, hi: 100) }
        if r.style.isMonochrome { a.append(("crs:ConvertToGrayscale", "True")) }
        let bands = ["Red", "Orange", "Yellow", "Green", "Aqua", "Blue", "Purple", "Magenta"]
        for (k, b) in bands.enumerated() {
            if k < r.hslHue.count { n("HueAdjustment" + b, r.hslHue[k]) }
            if k < r.hslSaturation.count { n("SaturationAdjustment" + b, r.hslSaturation[k]) }
            if k < r.hslLuminance.count { n("LuminanceAdjustment" + b, r.hslLuminance[k]) }
        }
        if r.hasGrading {
            n("ColorGradeShadowHue", r.gradeShadowHue, lo: 0, hi: 359); n("ColorGradeShadowSat", r.gradeShadowSat, lo: 0, hi: 100)
            n("ColorGradeMidtoneHue", r.gradeMidHue, lo: 0, hi: 359); n("ColorGradeMidtoneSat", r.gradeMidSat, lo: 0, hi: 100)
            n("ColorGradeHighlightHue", r.gradeHighlightHue, lo: 0, hi: 359); n("ColorGradeHighlightSat", r.gradeHighlightSat, lo: 0, hi: 100)
            n("ColorGradeBalance", r.gradeBalance)
        }
        // Orientation & Crop: write EXIF/TIFF orientation when rotated or flipped, and transform crop.
        let turns = ((r.quarterTurns % 4) + 4) % 4
        if turns != 0 || r.flipHorizontal || r.flipVertical {
            let orient: Int = switch (turns, r.flipHorizontal, r.flipVertical) {
            case (0, true, false): 2
            case (2, false, false), (0, true, true): 3
            case (0, false, true): 4
            case (1, true, false): 5
            case (1, false, false): 6
            case (3, true, false): 7
            case (3, false, false): 8
            default: 1
            }
            if orient != 1 { a.append(("tiff:Orientation", "\(orient)")) }
        }
        if abs(r.straighten) >= 0.1 { a.append(("crs:CropAngle", String(format: "%.2f", -r.straighten))) }
        if let c = r.crop {
            a += [("crs:HasCrop", "True"), ("crs:CropLeft", String(format: "%.5f", c.minX)),
                  ("crs:CropTop", String(format: "%.5f", c.minY)), ("crs:CropRight", String(format: "%.5f", c.maxX)),
                  ("crs:CropBottom", String(format: "%.5f", c.maxY))]
        }
        let attributes = a.map { "   \($0.0)=\"\($0.1)\"" }.joined(separator: "\n")
        func curve(_ tag: String, _ ys: [Double]?) -> String {
            guard let ys else { return "" }
            let pts = zip(EditRecipe.identityCurve, ys).map { "     <rdf:li>\(Int($0 * 255)), \(Int(($1 * 255).rounded()))</rdf:li>" }
            return "   <crs:\(tag)>\n    <rdf:Seq>\n\(pts.joined(separator: "\n"))\n    </rdf:Seq>\n   </crs:\(tag)>\n"
        }
        let curves = curve("ToneCurvePV2012", r.curve) + curve("ToneCurvePV2012Red", r.curveRed)
            + curve("ToneCurvePV2012Green", r.curveGreen) + curve("ToneCurvePV2012Blue", r.curveBlue)
        return """
        <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="\(marker)">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about=""
           xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
           xmlns:xmp="http://ns.adobe.com/xap/1.0/"
           xmp:CreatorTool="\(marker)"
        \(attributes)>
        \(curves)  </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>

        """
    }
}
