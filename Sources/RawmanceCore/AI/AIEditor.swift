import Foundation
import CoreGraphics

/// AI judgement from a competition-judge point of view, for a Top Pick.
public struct AICritique: Codable, Sendable, Hashable {
    public var verdict: QualityScore.Verdict
    public var score: Double?
    public var category: String
    public var reason: String
    public var style: EditStyle?
    public var crop: CGRect?
    public var source: String
}

/// Turns the on-device analysis (+ a small preview, if the provider can see images) into an
/// `EditRecipe` or a critique. Prompts are short and the reply is a small JSON object, so a call
/// costs a few hundred tokens. Any bad value is clamped; any failure throws so the caller can
/// fall back to the local rules.
public struct AIEditor: Sendable {
    public let client: AIClient
    public init(client: AIClient) { self.client = client }

    static let editorSystem = """
    You are an award-winning professional photo editor. You decide the global adjustments a top \
    professional would make in Lightroom so the photo looks its best for its scene and light, while \
    staying realistic (no over-processing, natural skin tones). Reply with ONLY one JSON object.
    """

    static let recipeSchema = """
    {
      "scene": "short description, e.g. 'football match, harsh midday sun'",
      "style": "\(EditStyle.allCases.map(\.rawValue).joined(separator: " | "))",
      "exposure": "EV bias -1..1 (brightness is auto-normalised already; use only for mood)",
      "temperature": "Kelvin shift -1500..1500, + is warmer",
      "tint": "-40..40, + is magenta",
      "highlights": "-100..100, negative recovers bright areas",
      "shadows": "-100..100, positive lifts dark areas",
      "contrast": "-50..50",
      "vibrance": "-50..80",
      "saturation": "-50..50",
      "clarity": "0..100 local contrast",
      "skyRecovery": "0..100 recover bright sky/clouds without darkening the ground (use 40-80 for blown-out skies in sun)",
      "sharpen": "0..100",
      "noiseReduction": "0..100",
      "vignette": "0..100"
    }
    """

    public func suggestRecipe(analysis: SceneAnalysis, preview: Data?, starting base: EditRecipe,
                              shootBrief: String = "") async throws -> EditRecipe {
        let seesImage = preview != nil && client.config.supportsVision
        let briefLine = shootBrief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? ""
            : "\nPhotographer's global shoot brief / creative direction: \"\(shootBrief.trimmingCharacters(in: .whitespacesAndNewlines))\"\n"
        let user = """
        \(seesImage ? "Here is the photo (small preview of the camera rendering)." : "You cannot see the photo; rely on this on-device analysis.")
        \(analysis.promptDescription)
        \(briefLine)
        A rule-based editor proposed: \(base.summary)
        Improve on it as a professional would for this exact scene. Return JSON with these keys:
        \(Self.recipeSchema)
        """
        let text = try await client.complete(system: Self.editorSystem, user: user, imageJPEG: preview)
        let obj = try Self.json(from: text)
        var r = base
        r.scene = (obj["scene"] as? String).map { String($0.prefix(80)) } ?? base.scene
        if let s = (obj["style"] as? String)?.lowercased(),
           let st = EditStyle(rawValue: s) ?? EditStyle.allCases.first(where: { s.contains($0.rawValue) }) { r.style = st; r.lookStrength = 1 }
        func set(_ key: String, _ kp: WritableKeyPath<EditRecipe, Double>) { if let v = Self.number(obj[key]) { r[keyPath: kp] = v } }
        set("exposure", \.exposure); set("temperature", \.temperature); set("tint", \.tint)
        set("highlights", \.highlights); set("shadows", \.shadows); set("contrast", \.contrast)
        set("vibrance", \.vibrance); set("saturation", \.saturation); set("clarity", \.clarity)
        set("sharpen", \.sharpen); set("vignette", \.vignette); set("skyRecovery", \.skyRecovery)
        if let nr = Self.number(obj["noiseReduction"] ?? obj["noise_reduction"]) { r.noiseReduction = max(nr, base.noiseReduction * 0.7) }
        // Keep AI choices within a sane band around the measured corrections.
        r.exposure = min(max(r.exposure, -1), 1)
        r.source = client.config.displayName
        return r.clamped()
    }

    /// Changes a recipe according to a plain-language instruction ("warmer and moodier",
    /// "brighten the subject", "make it look like film"). One call; values are clamped.
    public func adjust(recipe: EditRecipe, instruction: String, analysis: SceneAnalysis, preview: Data?) async throws -> EditRecipe {
        let seesImage = preview != nil && client.config.supportsVision
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
        var current = recipe
        current.scene = ""; current.source = ""
        let currentJSON = String(data: (try? enc.encode(current)) ?? Data(), encoding: .utf8) ?? "{}"
        let user = """
        \(seesImage ? "Here is the photo as currently edited." : "You cannot see the photo; rely on this analysis.")
        \(analysis.promptDescription)

        Current settings (JSON): \(currentJSON)

        The photographer asks: "\(instruction)"

        Return ONLY a JSON object with the settings you change (same keys as above; omit unchanged ones).
        Ranges: exposure -2..2, temperature -2000..2000, tint -50..50, highlights/shadows/whites/blacks/dehaze/texture -100..100,
        contrast -50..50, vibrance -50..80, saturation -50..50, clarity/sharpen/noiseReduction/vignette/grain/skyRecovery 0..100,
        lookStrength 0..1.5, style one of: \(EditStyle.allCases.map(\.rawValue).joined(separator: ", ")),
        hslHue/hslSaturation/hslLuminance: 8 numbers -100..100 for red, orange, yellow, green, aqua, blue, purple, magenta,
        gradeShadowHue/gradeMidHue/gradeHighlightHue 0..360 with gradeShadowSat/gradeMidSat/gradeHighlightSat 0..100, gradeBalance -100..100,
        subjectExposure/backgroundExposure/skyExposure -2..2, subjectSaturation/backgroundSaturation/skySaturation -100..100,
        backgroundBlur 0..100, skinSmoothing 0..100. Be subtle and realistic unless asked otherwise.
        """
        let text = try await client.complete(system: Self.editorSystem, user: user, imageJPEG: preview, maxTokens: 600)
        let obj = try Self.json(from: text)
        // Merge the changed keys into the current recipe through JSON, so every field is supported.
        var merged = (try? JSONSerialization.jsonObject(with: enc.encode(recipe))) as? [String: Any] ?? [:]
        for (k, v) in obj where merged.keys.contains(k) || k.hasPrefix("hsl") || k.hasPrefix("curve") {
            if k == "style", let st = (v as? String)?.lowercased() {
                if let style = EditStyle(rawValue: st) ?? EditStyle.allCases.first(where: { st.contains($0.rawValue) }) {
                    merged[k] = style.rawValue
                }
            } else if let n = Self.number(v) {
                merged[k] = n
            } else if let arr = v as? [Any] {
                merged[k] = arr.compactMap(Self.number)
            }
        }
        let data = try JSONSerialization.data(withJSONObject: merged)
        var r = try JSONDecoder().decode(EditRecipe.self, from: data)
        r.source = "Manual"
        r.scene = recipe.scene
        return r.clamped()
    }

    /// Optional second look: the AI sees its own edit and returns a corrected recipe.
    public func reviewRecipe(analysis: SceneAnalysis, edited: Data, recipe: EditRecipe) async throws -> EditRecipe {
        let user = """
        This is the photo AFTER applying these settings: \(recipe.summary)
        \(analysis.promptDescription)
        If anything looks off (too dark/bright, colour cast, over-saturated, flat), return the corrected FULL \
        set of settings as JSON with the same keys; otherwise return the same values.
        \(Self.recipeSchema)
        """
        let text = try await client.complete(system: Self.editorSystem, user: user, imageJPEG: edited)
        let obj = try Self.json(from: text)
        var r = recipe
        func set(_ key: String, _ kp: WritableKeyPath<EditRecipe, Double>) { if let v = Self.number(obj[key]) { r[keyPath: kp] = v } }
        set("exposure", \.exposure); set("temperature", \.temperature); set("tint", \.tint)
        set("highlights", \.highlights); set("shadows", \.shadows); set("contrast", \.contrast)
        set("vibrance", \.vibrance); set("saturation", \.saturation); set("clarity", \.clarity)
        set("sharpen", \.sharpen); set("vignette", \.vignette); set("skyRecovery", \.skyRecovery)
        r.source = client.config.displayName + " (reviewed)"
        return r.clamped()
    }

    static let judgeSystem = """
    You are a judge at an international photography competition. You assess photos honestly on \
    impact, composition, light, timing, technical quality and storytelling. Reply with ONLY one JSON object.
    """

    public func critique(analysis: SceneAnalysis, preview: Data?, localScore: QualityScore) async throws -> AICritique {
        let seesImage = preview != nil && client.config.supportsVision
        let user = """
        \(seesImage ? "Judge this photo." : "You cannot see the photo; judge from this on-device analysis.")
        \(analysis.promptDescription)
        On-device quality score: \(Int(localScore.score))/100 (\(localScore.reasons.joined(separator: ", "))).

        Return JSON:
        {
          "verdict": "competition | strong | good | weak",
          "score": 0-100,
          "category": "competition category, e.g. Sports, Portrait, Street, Landscape, Wildlife, Nature",
          "reason": "1-2 sentences: why it stands out or what holds it back",
          "style": "best edit style: \(EditStyle.allCases.map(\.rawValue).joined(separator: " | "))",
          "crop": [x, y, width, height] as fractions 0-1 from the top-left, ONLY if a crop clearly improves it, else null
        }
        """
        let text = try await client.complete(system: Self.judgeSystem, user: user, imageJPEG: preview, maxTokens: 500)
        let obj = try Self.json(from: text)
        let v = (obj["verdict"] as? String)?.lowercased() ?? ""
        let verdict: QualityScore.Verdict = v.contains("compet") ? .competition : v.contains("strong") ? .strong
            : v.contains("weak") ? .weak : .good
        var crop: CGRect?
        if let arr = obj["crop"] as? [Any], arr.count == 4 {
            let n = arr.compactMap(Self.number)
            if n.count == 4 { crop = CGRect(x: n[0], y: n[1], width: n[2], height: n[3]) }
        }
        return AICritique(verdict: verdict, score: Self.number(obj["score"]).map { min(max($0, 0), 100) },
                          category: (obj["category"] as? String) ?? analysis.category.title,
                          reason: (obj["reason"] as? String).map { String($0.prefix(400)) } ?? "",
                          style: (obj["style"] as? String).flatMap { EditStyle(rawValue: $0.lowercased()) },
                          crop: crop, source: client.config.displayName)
    }

    /// Quick end-to-end check used by Settings → Test connection.
    public func testConnection() async throws -> String {
        let text = try await client.complete(system: "Reply with ONLY one JSON object.",
                                             user: #"Return {"ok": true}"#, imageJPEG: nil,
                                             // Local reasoning models (qwen3, deepseek-r1, …) think first.
                                             maxTokens: client.config.isLocal ? 1024 : 60)
        _ = try Self.json(from: text)
        return "Connected to \(client.config.displayName)"
    }

    // MARK: - Parsing

    /// Extracts the first valid JSON object from a reply (tolerates `<think>...</think>` blocks,
    /// ```json fences and extra prose containing braces).
    public static func json(from text: String) throws -> [String: Any] {
        // Strip <think>...</think> blocks emitted by reasoning models.
        let cleaned = text.replacingOccurrences(of: #"<think>[\s\S]*?</think>"#, with: "", options: .regularExpression)
        for candidate in candidateJSONObjects(in: cleaned) + candidateJSONObjects(in: text) {
            if let data = candidate.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                return obj
            }
        }
        throw AIError.noJSON(text)
    }

    /// Finds balanced `{ ... }` top-level substrings in `s` (respecting JSON string quoting).
    static func candidateJSONObjects(in s: String) -> [String] {
        var results: [String] = []
        var depth = 0
        var inString = false
        var escape = false
        var startIdx: String.Index?
        var i = s.startIndex
        while i < s.endIndex {
            let ch = s[i]
            if escape {
                escape = false
            } else if ch == "\\" && inString {
                escape = true
            } else if ch == "\"" {
                inString.toggle()
            } else if !inString {
                if ch == "{" {
                    if depth == 0 { startIdx = i }
                    depth += 1
                } else if ch == "}" && depth > 0 {
                    depth -= 1
                    if depth == 0, let start = startIdx {
                        results.append(String(s[start...i]))
                        startIdx = nil
                    }
                }
            }
            i = s.index(after: i)
        }
        if results.isEmpty, let first = s.firstIndex(of: "{"), let last = s.lastIndex(of: "}"), first < last {
            results.append(String(s[first...last]))
        }
        return results.reversed() // prefer the final concluded JSON block
    }

    static func number(_ v: Any?) -> Double? {
        switch v {
        case let n as NSNumber: return n.doubleValue
        case let s as String: return Double(s.trimmingCharacters(in: CharacterSet(charactersIn: " +%K")))
        default: return nil
        }
    }
}
