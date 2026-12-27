import Foundation
import Vision

/// Splits photos into groups of "the same scene" (bursts, the same play of a match, the same
/// sunset) so one AI decision can be reused for the whole group, and only the best shot of a
/// burst is suggested as a Top Pick.
public enum SceneGrouper {
    /// Feature-print distance above which two photos are considered different scenes.
    public static let defaultMaxDistance: Float = 0.62

    /// Tighter grouping for Top Picks: only true bursts (a few seconds apart, near-identical frames),
    /// so different moments of the same scene can each be suggested.
    /// `prints` supplies feature prints the analyses don't carry (e.g. `EditCache.featurePrint(for:)`).
    public static func bursts(_ analyses: [SceneAnalysis], enabled: Bool = true,
                              prints: ((Int) -> Data?)? = nil) -> [[Int]] {
        group(analyses, enabled: enabled, maxGap: 4, maxDistance: 0.5, maxGroupSize: 40, prints: prints)
    }

    /// Returns groups of indices into `analyses`. Photos are ordered by capture time; a new group
    /// starts when the time gap exceeds `maxGap` seconds or the picture changes too much.
    ///
    /// Feature prints are loaded only when needed and only a few are held at a time (the group's
    /// first photo, the previous one and the current one), so tens of thousands of photos can be
    /// grouped without loading every print into memory.
    public static func group(_ analyses: [SceneAnalysis], enabled: Bool = true, maxGap: Double = 60,
                             maxDistance: Float = defaultMaxDistance, maxGroupSize: Int = 80,
                             prints: ((Int) -> Data?)? = nil) -> [[Int]] {
        let order = analyses.indices.sorted {
            (analyses[$0].captureDate ?? Double($0)) < (analyses[$1].captureDate ?? Double($1))
        }
        guard enabled else { return order.map { [$0] } }

        var loaded: [Int: VNFeaturePrintObservation?] = [:]
        func print(_ i: Int) -> VNFeaturePrintObservation? {
            if let p = loaded[i] { return p }
            let p: VNFeaturePrintObservation? = autoreleasepool {
                (analyses[i].featurePrint ?? prints?(i)).flatMap {
                    try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: $0)
                }
            }
            loaded[i] = .some(p)
            return p
        }
        var groups: [[Int]] = []
        var current: [Int] = []
        for i in order {
            guard let anchor = current.first, let last = current.last else { current = [i]; continue }
            var same = current.count < maxGroupSize
            if same, let t0 = analyses[last].captureDate, let t1 = analyses[i].captureDate, t1 - t0 > maxGap { same = false }
            if same {
                // Compare with the group's first photo and the previous one (handles slow pans).
                let dA = distance(print(anchor), print(i)), dL = distance(print(last), print(i))
                if let dA, let dL { same = min(dA, dL) <= maxDistance && dA <= maxDistance * 1.35 }
                else { same = analyses[i].category == analyses[anchor].category }
            }
            if same { current.append(i) } else { groups.append(current); current = [i] }
            // Only the new group's first photo and the latest one are compared again.
            let a = current[0]
            loaded = loaded.filter { $0.key == a || $0.key == i }
        }
        if !current.isEmpty { groups.append(current) }
        return groups
    }

    static func distance(_ a: VNFeaturePrintObservation?, _ b: VNFeaturePrintObservation?) -> Float? {
        guard let a, let b else { return nil }
        var d: Float = 0
        do { try a.computeDistance(&d, to: b) } catch { return nil }
        return d
    }
}
