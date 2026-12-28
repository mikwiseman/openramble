import Foundation

/// When an optional English café `ORLORA01` add-on (`second-ear-en-cafe.orlora`)
/// beside Cohere Scribe is switched on.
public enum ScribeCafeAddonMode: String, Sendable, Equatable, CaseIterable {
    case off
    case noisyNonWhisper
    case always
}

/// Pure policy governing optional English café `ORLORA01` sidecar discovery name,
/// noise detection, and per-take activation.
public enum ScribeCafeAddonPolicy {
    public static let fileName = "second-ear-en-cafe.orlora"
    public static let quietSpreadDB: Double = 28.0
    public static let minimumNoiseFloorRMS: Float = 1e-4

    /// Whether `samples` (or Voice Lock's 80 ms energy rows when at least 4 rows
    /// are available) shows steady background / café noise rather than a quiet room.
    ///
    /// Matches `LeadingEar.isQuiet`'s 28 dB `p95 - p10` loudness-spread door:
    /// quiet speech has a wide gap (> 28 dB) between speech peaks and pauses,
    /// while café / room noise lifts `p10` and compresses the spread to <= 28 dB.
    /// Digital silence and clips shorter than 300 ms always return `false`.
    public static func isNoisy(_ samples: [Float], lock: [Float] = []) -> Bool {
        if lock.count >= 16, lock.count.isMultiple(of: 4), lock.allSatisfy(\.isFinite) {
            return !LeadingEar.isQuiet(lock)
        }
        let frameSamples = 320 // 20 ms at 16 kHz
        let frameCount = samples.count / frameSamples
        guard frameCount >= 15 else { return false } // >= 300 ms
        var rms = [Double]()
        rms.reserveCapacity(frameCount)
        for frame in 0..<frameCount {
            let start = frame * frameSamples
            var sumSq = 0.0
            for index in start..<(start + frameSamples) {
                let sample = Double(samples[index])
                if sample.isFinite { sumSq += sample * sample }
            }
            rms.append((sumSq / Double(frameSamples)).squareRoot())
        }
        rms.sort()
        let p95 = percentile(0.95, of: rms)
        guard p95 > Double(minimumNoiseFloorRMS) else { return false }
        let p10 = percentile(0.10, of: rms)
        let spreadDB = 20.0 * log10(max(p95, 1e-5) / max(p10, 1e-5))
        return spreadDB <= quietSpreadDB
    }

    /// Whether the loaded café `ORLORA01` add-on should be active for a single take.
    /// Absent add-ons and whispered takes are always OFF.
    public static func shouldEnable(
        mode: ScribeCafeAddonMode,
        hasAddon: Bool,
        isWhispered: Bool,
        isNoisy: Bool
    ) -> Bool {
        guard hasAddon, !isWhispered else { return false }
        switch mode {
        case .off:
            return false
        case .noisyNonWhisper:
            return isNoisy
        case .always:
            return true
        }
    }

    private static func percentile(_ share: Double, of sorted: [Double]) -> Double {
        guard let last = sorted.indices.last else { return 0 }
        let place = Double(last) * share
        let below = Int(place)
        return sorted[below] + (sorted[min(below + 1, last)] - sorted[below]) * (place - Double(below))
    }
}
