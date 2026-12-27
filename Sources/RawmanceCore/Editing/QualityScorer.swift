import Foundation
import CoreGraphics

/// Ranks photos like a photo editor going through a shoot: Apple's on-device aesthetics model,
/// sharpness, exposure, faces and composition, and only the best frame of each burst.
public struct QualityScore: Codable, Sendable, Hashable {
    /// 0…100
    public var score: Double
    public var verdict: Verdict
    public var reasons: [String]
    /// Smaller problems that cost points but don't make the photo useless ("1 of 5 has eyes closed").
    public var flaws: [String] = []

    public enum Verdict: String, Codable, Sendable {
        case competition, strong, good, weak
        public var title: String {
            switch self {
            case .competition: "Competition candidate"
            case .strong: "Strong shot"
            case .good: "Good"
            case .weak: "Weak"
            }
        }
    }
}

public struct TopPick: Sendable, Identifiable, Hashable {
    public var id: URL { url }
    public let url: URL
    public var quality: QualityScore
    /// Number of similar shots this one was chosen from.
    public var groupSize: Int
    public var analysis: SceneAnalysis.Summary

    public var reason: String {
        var r = quality.reasons
        if groupSize > 1 { r.insert("best of \(groupSize) similar shots", at: 0) }
        return r.prefix(4).joined(separator: ", ").capitalizedFirst
    }
}

extension SceneAnalysis {
    /// Lightweight, hashable subset for UI lists.
    public struct Summary: Sendable, Hashable {
        public var category: SceneCategory
        public var labels: [String]
        public var light: String
    }
    public var summary: Summary { .init(category: category, labels: topLabels, light: lightDescription) }
}

public enum QualityScorer {
    public static func score(_ a: SceneAnalysis, sharpThreshold: Double = 30) -> QualityScore {
        var reasons: [(Double, String)] = []
        var total = 0.0, weights = 0.0
        func add(_ value: Double, _ weight: Double) { total += min(max(value, 0), 1) * weight; weights += weight }

        // 1. Aesthetics (Apple's model, −1…1).
        if let ae = a.aesthetics {
            let v = (ae + 0.35) / 0.95
            add(v, 0.50)
            if ae > 0.45 { reasons.append((ae, "excellent overall aesthetics")) }
            else if ae > 0.2 { reasons.append((ae * 0.8, "pleasing composition and light")) }
        }

        // 2. Sharpness on a log scale, relative to the blur threshold.
        let t = max(sharpThreshold, 1)
        let sharp = (log(max(a.sharpness, 1)) - log(t)) / (log(t * 25) - log(t))
        add(sharp, 0.15)
        if sharp > 0.75 { reasons.append((sharp * 0.6, "tack sharp")) }

        // 3. Exposure: no big clipping, mid-tones where they should be.
        var exposure = 1.0
        exposure -= min(0.6, max(0, a.clipHigh - 0.01) * 12)
        exposure -= min(0.4, max(0, a.clipLow - 0.03) * 6)
        // Low-light scenes (concerts, night streets) are meant to be darker.
        let lowLight = (a.lightEV ?? 12) < 7 || a.category == .night
        exposure -= min(0.5, abs(a.meanLuma - (lowLight ? 0.28 : 0.45)) * 1.4)
        add(exposure, 0.15)
        if exposure > 0.85 { reasons.append((0.4, "well exposed")) }

        // 4. People: every face that matters — eyes open, smiling, ready, sharp (see PeopleAnalyzer).
        var flaws: [String] = []
        var capAt: Double?
        if let p = a.people, !p.faces.isEmpty {
            let r = peopleScore(p, analysis: a, sharpThreshold: t)
            // Faces matter most when the photo is about people.
            let weight = [.portrait, .people].contains(a.category) ? 0.3 : 0.15
            add(r.value, weight)
            reasons += r.reasons
            flaws = r.flaws
            capAt = r.cap
        } else if let p = a.people, a.category == .portrait, p.personCount > 0, p.turnedAway >= p.personCount {
            flaws.append("subject facing away")
        } else if a.people == nil, a.faceCount > 0, a.faceArea > 0.01, let fq = a.faceQuality {
            add(fq, 0.12)
            if fq > 0.6 { reasons.append((fq * 0.7, a.faceCount == 1 ? "great face capture" : "faces well captured")) }
        }

        // 5. Composition: a clear subject, sensibly sized, near a third or the centre.
        if let s = a.subject {
            let cx = s.midX, cy = s.midY
            let points: [CGPoint] = [.init(x: 1.0/3, y: 1.0/3), .init(x: 2.0/3, y: 1.0/3), .init(x: 1.0/3, y: 2.0/3),
                                     .init(x: 2.0/3, y: 2.0/3), .init(x: 0.5, y: 0.5)]
            let d = points.map { hypot($0.x - cx, $0.y - cy) }.min() ?? 0.5
            let area = s.width * s.height
            var comp = 1 - min(1, d / 0.3)
            if area < 0.03 || area > 0.85 { comp *= 0.6 }
            add(comp, 0.08)
            if comp > 0.75, area > 0.05, area < 0.6 { reasons.append((0.35, "strong subject placement")) }
        }

        var score = weights > 0 ? total / weights * 100 : 0
        if a.isUtility { score *= 0.4 }
        // A blink keeps a photo out of the Top Picks, however good the rest is.
        if let capAt { score = min(score, capAt) }
        score = score.rounded()
        if [.sports, .wildlife].contains(a.category), sharp > 0.6 {
            reasons.append((0.3, a.category == .sports ? "frozen action" : "crisp wildlife detail"))
        }

        let verdict: QualityScore.Verdict = score >= 84 ? .competition : score >= 72 ? .strong : score >= 55 ? .good : .weak
        return QualityScore(score: score, verdict: verdict,
                            reasons: reasons.sorted { $0.0 > $1.0 }.map(\.1), flaws: flaws)
    }

    /// How good the people look (0…1), what to praise, what's wrong, and an optional score cap.
    static func peopleScore(_ p: PeopleAnalysis, analysis a: SceneAnalysis, sharpThreshold t: Double)
        -> (value: Double, reasons: [(Double, String)], flaws: [String], cap: Double?) {
        let n = p.faces.count
        let performance = a.isPerformance
        var qualities: [Double] = []
        var closed = 0, smiling = 0, notReady = 0, judged = 0
        var issueCounts: [FaceInfo.Issue: Int] = [:]
        for k in 0..<n {
            var iss = p.issues(of: k, blurThreshold: t)
            // On stage, singing and closed eyes are the moment, not a mistake.
            if performance { iss.removeAll { $0 == .midSpeech || $0 == .eyesHalfClosed } }
            var q = p.quality(of: k, blurThreshold: t)
            if performance, iss.contains(.eyesClosed) { q = min(1, q * 2.5) }
            qualities.append(q)
            if iss.contains(.eyesClosed) { closed += 1 }
            if p.faces[k].isSmiling { smiling += 1 }
            if p.faces[k].eyesJudgeable { judged += 1 }
            if !iss.isEmpty { notReady += 1 }
            for i in iss { issueCounts[i, default: 0] += 1 }
        }
        // The main (largest) face counts most; in a group one bad face drags the shot down too.
        let mean = qualities.reduce(0, +) / Double(n)
        let worst = qualities.min() ?? 0
        let value = n == 1 ? qualities[0] : 0.4 * qualities[0] + 0.3 * mean + 0.3 * worst

        var reasons: [(Double, String)] = []
        var flaws: [String] = []
        if n == 1 {
            if closed == 0, judged == 1, notReady == 0 { reasons.append((0.75, p.faces[0].isSmiling ? "natural smile, eyes open" : "great face capture")) }
        } else {
            if closed == 0, judged == n { reasons.append((0.8, "everyone's eyes open")) }
            if smiling == n { reasons.append((0.7, "all \(n) smiling")) }
            else if smiling * 2 > n { reasons.append((0.4, "\(smiling) of \(n) smiling")) }
        }
        // Flaws, most serious first ("eyes closed", "1 of 4: eyes closed").
        for issue in FaceInfo.Issue.allCases.sorted(by: { $0.severity > $1.severity }) {
            guard let c = issueCounts[issue], c > 0, issue != .poorCapture || n == 1 else { continue }
            if issue == .eyesClosed, performance { continue }
            flaws.append(n == 1 ? issue.title : "\(c) of \(n): \(issue.title)")
        }
        let cap: Double? = (closed > 0 && !performance) ? 84 : (notReady > 0 && n > 1 ? 89 : nil)
        return (value, reasons, flaws, cap)
    }

    /// 1…10 rating from the 0…100 quality score. Most decent photos score 65–95, so the steps are
    /// spread over that range: 10 is rare, 5–7 is a normal keeper, 1–3 is a reject.
    public static let ratingSteps: [Double] = [40, 52, 62, 70, 75, 80, 85, 90, 95] // minimum score for 2…10

    public static func rating(quality q: Double) -> Int {
        1 + ratingSteps.filter { q >= $0 }.count
    }

    /// Minimum rating for a Top Pick (it must also be the best frame of its burst).
    public static let topPickRating = 9

    /// Reasons a (sharp) photo is probably useless: accidental, black/white frames, documents,
    /// failed faces, or missed focus on the subject. Empty = nothing obviously wrong.
    public static func problems(_ a: SceneAnalysis, sharpThreshold: Double = 30) -> [String] {
        var p: [String] = []
        // Exposure problems only count when the picture doesn't work anyway — dark, moody or
        // high-key photos the aesthetics model likes are intentional.
        let looksGood = (a.aesthetics ?? 0) > 0.3
        if !looksGood {
            if a.meanLuma < 0.06 && a.p99 < 0.35 { p.append("almost black") }
            else if a.meanLuma > 0.92 || a.clipHigh > 0.35 { p.append("blown out") }
            else if a.meanLuma < 0.15 && a.clipLow > 0.4 { p.append("far too dark") }
        }
        if a.isUtility { p.append("looks like a document / screenshot / utility shot") }
        if let ae = a.aesthetics, ae < -0.2 { p.append("probably accidental (very low visual appeal)") }
        if let people = a.people, let main = people.faces.first {
            // The main subject (a single person, or a clearly dominant face) blinked or is blurred.
            let iss = people.issues(of: 0, blurThreshold: sharpThreshold)
            let dominant = people.faces.count == 1 || main.area > 2.5 * (people.faces.dropFirst().map(\.area).max() ?? 0)
            if dominant, main.area > 0.008, !a.isPerformance, iss.contains(.eyesClosed) { p.append("eyes closed") }
            if dominant, main.area > 0.02, iss.contains(.blurred) { p.append("face blurred") }
            // Everyone in a group blinked or looks away.
            if people.faces.count >= 3, !a.isPerformance,
               people.faces.indices.filter({ people.issues(of: $0, blurThreshold: sharpThreshold).contains(.eyesClosed) }).count * 2 > people.faces.count {
                p.append("most people have their eyes closed")
            }
        } else if a.faceArea > 0.03, let fq = a.faceQuality, fq < 0.15 { p.append("main face not captured well (eyes closed / motion)") }
        if a.sharpness >= sharpThreshold, a.blurKind(threshold: sharpThreshold) == .softSubject {
            p.append("subject out of focus (background sharp)")
        }
        if a.subject == nil, let ae = a.aesthetics, ae < 0.05 { p.append("no clear subject") }
        return p
    }

    /// On-device smart composition crop (normalised 0…1, top-left origin) that aligns the main
    /// subject or face toward the nearest rule-of-thirds intersection while trimming excess dead space.
    /// Returns nil when the full frame is already well-balanced.
    public static func suggestedCrop(for a: SceneAnalysis) -> CGRect? {
        guard let box = a.faceBox ?? a.subject else { return nil }
        let area = box.width * box.height
        guard area >= 0.015, area <= 0.65 else { return nil }
        let thirds: [CGPoint] = [
            CGPoint(x: 1.0 / 3, y: 1.0 / 3), CGPoint(x: 2.0 / 3, y: 1.0 / 3),
            CGPoint(x: 1.0 / 3, y: 2.0 / 3), CGPoint(x: 2.0 / 3, y: 2.0 / 3),
        ]
        let center = CGPoint(x: box.midX, y: box.midY)
        guard let target = thirds.min(by: { hypot($0.x - center.x, $0.y - center.y) < hypot($1.x - center.x, $1.y - center.y) }) else {
            return nil
        }
        // Ideal crop scale keeps the subject comfortably framed with breathing room.
        let idealScale = min(0.92, max(0.68, (area / 0.18).squareRoot()))
        let w = idealScale, h = idealScale
        // Position the crop so `center` lands near `target` within the crop frame.
        var x = center.x - target.x * w
        var y = center.y - target.y * h
        // Keep the entire subject box inside the crop with a 6 % margin.
        let pad = 0.06
        x = min(max(x, 0), min(1 - w, max(0, box.minX - pad)))
        if x + w < min(1, box.maxX + pad) { x = min(1 - w, box.maxX + pad - w) }
        y = min(max(y, 0), min(1 - h, max(0, box.minY - pad)))
        if y + h < min(1, box.maxY + pad) { y = min(1 - h, box.maxY + pad - h) }
        x = min(max(x, 0), 1 - w)
        y = min(max(y, 0), 1 - h)
        let rect = CGRect(x: x, y: y, width: w, height: h)
        return (rect.width * rect.height > 0.94) ? nil : rect
    }

    /// Picks the best photo of each group and returns the top `count`, best first.
    public static func topPicks(urls: [URL], analyses: [SceneAnalysis], groups: [[Int]],
                                count: Int, minScore: Double = 50, sharpThreshold: Double = 30) -> [TopPick] {
        var picks: [TopPick] = []
        for g in groups {
            let scored = g.map { ($0, score(analyses[$0], sharpThreshold: sharpThreshold)) }
            guard let best = scored.max(by: { $0.1.score < $1.1.score }), best.1.score >= minScore else { continue }
            picks.append(TopPick(url: urls[best.0], quality: best.1, groupSize: g.count, analysis: analyses[best.0].summary))
        }
        return Array(picks.sorted { $0.quality.score > $1.quality.score }.prefix(count))
    }
}

extension String {
    public var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
