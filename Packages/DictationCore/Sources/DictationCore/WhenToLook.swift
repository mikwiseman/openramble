import Foundation

/// Job 0: Decide from mono audio alone whether Ramble should look at the lips.
///
/// Pure Swift (Foundation only, no learned model, no Accelerate/AVFoundation).
/// Matches `when_to_look.py` sample-for-sample in IEEE-754 Double arithmetic.
public struct WhenToLook: Sendable, LipAcousticClassifying {
    /// Default speech-band SNR cutoff (dB).
    public static let defaultMinVoiceOverRoomDB: Double = 11.0

    /// Default pitch-periodicity (voicing) cutoff: 0.45, not 0.55.
    ///
    /// On 141 real webcam films (`REVIEW-1.md`), real quiet voices do not reach
    /// synthetic speech's 0.95 — median is 0.83, 5th percentile is 0.65, and
    /// 1st percentile is 0.47 — while whispers lie at 0.24 to 0.31. Setting the
    /// cutoff at 0.45 avoids false lip-reading triggers on real quiet voices
    /// while still catching whispers.
    public static let defaultMinVoicing: Double = 0.45

    public struct Thresholds: Codable, Equatable, Sendable {
        public var minVoiceOverRoomDB: Double
        public var minVoicing: Double

        public static let `default` = Thresholds(
            minVoiceOverRoomDB: WhenToLook.defaultMinVoiceOverRoomDB,
            minVoicing: WhenToLook.defaultMinVoicing
        )

        public init(
            minVoiceOverRoomDB: Double = WhenToLook.defaultMinVoiceOverRoomDB,
            minVoicing: Double = WhenToLook.defaultMinVoicing
        ) {
            self.minVoiceOverRoomDB = minVoiceOverRoomDB
            self.minVoicing = minVoicing
        }

        enum CodingKeys: String, CodingKey {
            case minVoiceOverRoomDB = "min_voice_over_room_db"
            case minVoicing = "min_voicing"
        }
    }

    public struct Decision: Codable, Equatable, Sendable {
        public let voiceOverRoomDB: Double
        public let voicing: Double
        public let look: Bool
        public let reason: String
        public let hasSignal: Bool

        public init(
            voiceOverRoomDB: Double,
            voicing: Double,
            look: Bool,
            reason: String,
            hasSignal: Bool = true
        ) {
            self.voiceOverRoomDB = voiceOverRoomDB
            self.voicing = voicing
            self.look = look
            self.reason = reason
            self.hasSignal = hasSignal
        }

        /// Maps the sound-only decision into `LipReadingPolicy`'s gate cases:
        /// loud room, whisper, quiet, or unknown (no signal / too short).
        public var acousticCondition: LipReadingPolicy.AcousticCondition {
            guard hasSignal else { return .unknown }
            switch reason {
            case "noisy", "noisy+whisper":
                return .loudRoom
            case "whisper":
                return .whisper
            case "quiet":
                return .quiet
            default:
                return .unknown
            }
        }

        enum CodingKeys: String, CodingKey {
            case voiceOverRoomDB = "voice_over_room_db"
            case voicing
            case look
            case reason
            case hasSignal = "has_signal"
        }
    }

    public var thresholds: Thresholds

    public init(thresholds: Thresholds = .default) {
        self.thresholds = thresholds
    }

    // Constants shared verbatim with when_to_look.py
    private static let minPeak = 1e-7
    private static let minDurationSec = 0.1
    private static let deadFramePowerRatio = 1e-6
    private static let floorRelativeCap = 1e-5
    private static let frameMS = 0.020
    private static let hopMS = 0.010
    private static let localWindowSec = 2.0
    private static let floorStrideFrames = 10
    private static let floorPercentile = 0.15
    private static let activePeakPercentile = 0.98
    private static let activeDynamicRatio = 1e-2
    private static let voicingPercentile = 0.75
    private static let maxVoicingFrames = 100
    private static let f0MinHz = 75.0
    private static let f0MaxHz = 400.0

    private struct Biquad {
        let b0: Double
        let b1: Double
        let b2: Double
        let a1: Double
        let a2: Double

        static func highPass(fc: Double, q: Double, sr: Double) -> Biquad {
            let w0 = 2.0 * Double.pi * fc / sr
            let c = cos(w0)
            let s = sin(w0)
            let alpha = s / (2.0 * q)
            let a0 = 1.0 + alpha
            return Biquad(
                b0: (1.0 + c) / (2.0 * a0),
                b1: -(1.0 + c) / a0,
                b2: (1.0 + c) / (2.0 * a0),
                a1: (-2.0 * c) / a0,
                a2: (1.0 - alpha) / a0
            )
        }

        static func butterworthHP(fc: Double, sr: Double) -> Biquad {
            let w0 = 2.0 * Double.pi * fc / sr
            let c = cos(w0)
            let s = sin(w0)
            let alpha = s / sqrt(2.0)
            let a0 = 1.0 + alpha
            return Biquad(
                b0: (1.0 + c) / (2.0 * a0),
                b1: -(1.0 + c) / a0,
                b2: (1.0 + c) / (2.0 * a0),
                a1: (-2.0 * c) / a0,
                a2: (1.0 - alpha) / a0
            )
        }

        static func butterworthLP(fc: Double, sr: Double) -> Biquad {
            let w0 = 2.0 * Double.pi * fc / sr
            let c = cos(w0)
            let s = sin(w0)
            let alpha = s / sqrt(2.0)
            let a0 = 1.0 + alpha
            return Biquad(
                b0: (1.0 - c) / (2.0 * a0),
                b1: (1.0 - c) / a0,
                b2: (1.0 - c) / (2.0 * a0),
                a1: (-2.0 * c) / a0,
                a2: (1.0 - alpha) / a0
            )
        }

        func apply(_ x: [Double]) -> [Double] {
            var out = x
            applyInPlace(&out)
            return out
        }

        func applyInPlace(_ x: inout [Double]) {
            var x1 = 0.0
            var x2 = 0.0
            var y1 = 0.0
            var y2 = 0.0
            for i in 0..<x.count {
                let xi = x[i]
                let yi = b0 * xi + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
                x[i] = yi
                x2 = x1
                x1 = xi
                y2 = y1
                y1 = yi
            }
        }
    }

    private static func pyRound(_ v: Double) -> Int {
        Int(v.rounded(.toNearestOrEven))
    }

    private static func percentile(_ values: ArraySlice<Double>, q: Double) -> Double {
        let n = values.count
        if n == 0 { return 0.0 }
        let s = values.sorted()
        if n == 1 { return s[0] }
        let pos = q * Double(n - 1)
        let lo = Int(floor(pos))
        let hi = min(n - 1, lo + 1)
        let frac = pos - Double(lo)
        return s[lo] + frac * (s[hi] - s[lo])
    }

    private static func percentile(_ values: [Double], q: Double) -> Double {
        percentile(values[...], q: q)
    }

    private static func dot(_ a: [Double], _ aStart: Int, _ b: [Double], _ bStart: Int, _ count: Int) -> Double {
        var acc = 0.0
        for i in 0..<count {
            acc += a[aStart + i] * b[bStart + i]
        }
        return acc
    }

    private static func nacfTwoPeriod(
        _ xp: [Double],
        start: Int,
        segLen: Int,
        lagMin: Int,
        lagMax: Int,
        extMax: Int
    ) -> Double {
        let w = segLen - extMax
        if w < 16 { return 0.0 }
        var sumVal = 0.0
        for i in 0..<segLen {
            sumVal += xp[start + i]
        }
        let mean = sumVal / Double(segLen)
        var s = [Double](repeating: 0.0, count: segLen)
        for i in 0..<segLen {
            s[i] = xp[start + i] - mean
        }
        let e0 = dot(s, 0, s, 0, w)
        if e0 <= 1e-18 { return 0.0 }

        var r = [Double](repeating: 0.0, count: extMax + 1)
        var et = dot(s, lagMin, s, lagMin, w)
        for tau in lagMin...extMax {
            if tau > lagMin {
                let oldV = s[tau - 1]
                let newV = s[tau - 1 + w]
                et = et - oldV * oldV + newV * newV
                if et < 0.0 {
                    et = dot(s, tau, s, tau, w)
                }
            }
            if et > 1e-18 {
                r[tau] = dot(s, 0, s, tau, w) / sqrt(e0 * et)
            }
        }

        var best = 0.0
        for tau in lagMin...lagMax {
            var eff = r[tau]
            let t2 = 2 * tau
            if t2 <= extMax - 1 {
                var v2 = r[t2 - 1]
                if r[t2] > v2 { v2 = r[t2] }
                if r[t2 + 1] > v2 { v2 = r[t2 + 1] }
                if v2 < eff { eff = v2 }
            }
            let t3 = 3 * tau
            if t3 <= extMax - 1 {
                var v3 = r[t3 - 1]
                if r[t3] > v3 { v3 = r[t3] }
                if r[t3 + 1] > v3 { v3 = r[t3 + 1] }
                if v3 < eff { eff = v3 }
            }
            if eff > best { best = eff }
        }

        if best < 0.0 { return 0.0 }
        if best > 1.0 { return 1.0 }
        return best
    }

    public static func measure(
        samples: [Float],
        sampleRate: Int = 16_000
    ) -> (voiceOverRoomDB: Double, voicing: Double, hasSignal: Bool) {
        measure(samples: samples.map(Double.init), sampleRate: sampleRate)
    }

    public static func measure(
        samples: [Double],
        sampleRate: Int = 16_000
    ) -> (voiceOverRoomDB: Double, voicing: Double, hasSignal: Bool) {
        let all = measureAll(samples: samples, sampleRate: sampleRate, besidesRoom: false)
        return (all.voiceOverRoomDB, all.voicing, all.hasSignal)
    }

    /// Pitch periodicity (`voicing` in `0...1`) without computing the rolling room
    /// floor, optionally after a 4th-order Butterworth high-pass at `cutBelowHz`.
    /// Returns `nil` when the clip is too short, silent, or contains non-finite samples.
    /// Mirrors `when_to_look_voicing` in `core/ramble-core/src/voice_lock.rs`.
    public static func voicing(
        samples: [Float],
        sampleRate: Int = 16_000,
        cutBelowHz: Double? = nil
    ) -> Double? {
        guard sampleRate >= 8000 else { return nil }
        let sr = Double(sampleRate)
        let n = samples.count
        let minSamples = max(32, pyRound(minDurationSec * sr))
        if n < minSamples { return nil }

        var x = [Double](repeating: 0.0, count: n)
        var sumRaw = 0.0
        for i in 0..<n {
            let v = Double(samples[i])
            guard v.isFinite else { return nil }
            x[i] = v
            sumRaw += v
        }

        if let fc = cutBelowHz, fc.isFinite, fc > 0.0, fc < 0.5 * sr {
            let rawMean = sumRaw / Double(n)
            for i in 0..<n { x[i] -= rawMean }
            let q1 = 1.0 / (2.0 * cos(Double.pi / 8.0))
            let q2 = 1.0 / (2.0 * cos(3.0 * Double.pi / 8.0))
            Biquad.highPass(fc: fc, q: q1, sr: sr).applyInPlace(&x)
            Biquad.highPass(fc: fc, q: q2, sr: sr).applyInPlace(&x)
        }

        var sumX = 0.0
        for v in x { sumX += v }
        let clipMean = sumX / Double(n)
        var peak = 0.0
        for i in 0..<n {
            let v = x[i] - clipMean
            x[i] = v
            let av = abs(v)
            if av > peak { peak = av }
        }
        guard peak.isFinite, peak >= minPeak else { return nil }
        let invPeak = 1.0 / peak
        for i in 0..<n { x[i] *= invPeak }

        let hop = max(8, pyRound(hopMS * sr))
        let frameLen = max(16, pyRound(frameMS * sr))
        let nRaw = n / hop
        if nRaw < 5 { return nil }

        var rawPow = [Double](repeating: 0.0, count: nRaw)
        let invHop = 1.0 / Double(hop)
        var rawMax = 0.0
        for i in 0..<nRaw {
            let p = dot(x, i * hop, x, i * hop, hop) * invHop
            rawPow[i] = p
            if p > rawMax { rawMax = p }
        }
        if rawMax <= 0.0 { return nil }

        let deadThr = rawMax * deadFramePowerRatio
        var firstNZ = 0
        while firstNZ < nRaw && rawPow[firstNZ] < deadThr { firstNZ += 1 }
        var lastNZ = nRaw - 1
        while lastNZ >= firstNZ && rawPow[lastNZ] < deadThr { lastNZ -= 1 }
        if lastNZ < firstNZ { return nil }

        let sStart = firstNZ * hop
        let sEnd = min(n, (lastNZ + 1) * hop)
        var xTrim = Array(x[sStart..<sEnd])
        if xTrim.count < frameLen { return nil }

        let lpSpeech = min(5000.0, 0.45 * sr)
        var xb = xTrim
        Biquad.butterworthHP(fc: 200.0, sr: sr).applyInPlace(&xb)
        Biquad.butterworthLP(fc: lpSpeech, sr: sr).applyInPlace(&xb)

        let nFrames = 1 + (xb.count - frameLen) / hop
        if nFrames < 3 { return nil }

        let invFlen = 1.0 / Double(frameLen)
        var sm = [Double](repeating: 0.0, count: nFrames)
        var smMax = 0.0
        for i in 0..<nFrames {
            let val = dot(xb, i * hop, xb, i * hop, frameLen) * invFlen
            sm[i] = val
            if val > smMax { smMax = val }
        }
        if smMax <= 1e-18 { return nil }

        let p98 = percentile(sm, q: activePeakPercentile)
        let actThr = p98 * activeDynamicRatio
        var activeIdx: [Int] = []
        activeIdx.reserveCapacity(nFrames)
        for i in 0..<nFrames where sm[i] >= actThr {
            activeIdx.append(i)
        }
        if activeIdx.isEmpty {
            activeIdx = Array(0..<nFrames)
        }

        let decim = max(1, pyRound(sr / 8000.0))
        let srP = sr / Double(decim)
        let lpPitch = min(3200.0, 0.40 * srP)
        Biquad.butterworthHP(fc: 65.0, sr: sr).applyInPlace(&xTrim)
        let lpCoef = Biquad.butterworthLP(fc: lpPitch, sr: sr)
        lpCoef.applyInPlace(&xTrim)
        lpCoef.applyInPlace(&xTrim)

        var xp: [Double] = []
        xp.reserveCapacity((xTrim.count + decim - 1) / decim)
        var idxP = 0
        while idxP < xTrim.count {
            xp.append(xTrim[idxP])
            idxP += decim
        }

        let lagMin = max(4, pyRound(srP / f0MaxHz))
        let lagMax = max(lagMin + 2, pyRound(srP / f0MinHz))
        let extMax = max(lagMax + 2, pyRound(srP * 0.020))
        let corrWin = max(16, pyRound(srP * 0.030))
        let segLen = corrWin + extMax

        let stride = max(2, activeIdx.count / maxVoicingFrames)
        var voicingScores: [Double] = []
        var j = 0
        while j < activeIdx.count {
            let s0 = (activeIdx[j] * hop) / decim
            if s0 + segLen <= xp.count {
                voicingScores.append(
                    nacfTwoPeriod(xp, start: s0, segLen: segLen, lagMin: lagMin, lagMax: lagMax, extMax: extMax)
                )
            }
            j += stride
        }
        if voicingScores.isEmpty && xp.count >= segLen {
            voicingScores.append(
                nacfTwoPeriod(xp, start: 0, segLen: segLen, lagMin: lagMin, lagMax: lagMax, extMax: extMax)
            )
        }
        if voicingScores.isEmpty { return nil }
        return percentile(voicingScores, q: voicingPercentile)
    }

    /// The same, and with `besidesRoom` how much more of a pitch the loudest quarter has than the
    /// quietest one. A fan or the mains has a pitch, too. Whoever talks has more of it than the
    /// room behind them, and a whisper has less.
    static func measureAll(
        samples x: [Double],
        sampleRate: Int = 16_000,
        besidesRoom: Bool
    ) -> (voiceOverRoomDB: Double, voicing: Double, hasSignal: Bool, voicingOverRoom: Double?) {
        // Never trap on unexpected sample rates; treat as unknown/no-signal.
        guard sampleRate >= 8000 else {
            return (0.0, 0.0, false, nil)
        }
        let n = x.count
        let minSamples = max(32, pyRound(minDurationSec * Double(sampleRate)))
        if n < minSamples {
            return (0.0, 0.0, false, nil)
        }

        var sumX = 0.0
        for v in x {
            guard v.isFinite else { return (0.0, 0.0, false, nil) }
            sumX += v
        }
        let clipMean = sumX / Double(n)
        var xc = [Double](repeating: 0.0, count: n)
        var peak = 0.0
        for i in 0..<n {
            let v = x[i] - clipMean
            xc[i] = v
            let av = abs(v)
            if av > peak { peak = av }
        }
        if !peak.isFinite || peak < minPeak {
            return (0.0, 0.0, false, nil)
        }

        let invPeak = 1.0 / peak
        var xn = [Double](repeating: 0.0, count: n)
        for i in 0..<n { xn[i] = xc[i] * invPeak }

        let hop = max(8, pyRound(hopMS * Double(sampleRate)))
        let frameLen = max(16, pyRound(frameMS * Double(sampleRate)))
        let nRaw = n / hop
        if nRaw < 5 {
            return (0.0, 0.0, false, nil)
        }

        var rawPow = [Double](repeating: 0.0, count: nRaw)
        let invHop = 1.0 / Double(hop)
        var rawMax = 0.0
        for i in 0..<nRaw {
            let p = dot(xn, i * hop, xn, i * hop, hop) * invHop
            rawPow[i] = p
            if p > rawMax { rawMax = p }
        }
        if rawMax <= 0.0 {
            return (0.0, 0.0, false, nil)
        }

        let deadThr = rawMax * deadFramePowerRatio
        var firstNZ = 0
        while firstNZ < nRaw && rawPow[firstNZ] < deadThr { firstNZ += 1 }
        var lastNZ = nRaw - 1
        while lastNZ >= firstNZ && rawPow[lastNZ] < deadThr { lastNZ -= 1 }
        if lastNZ < firstNZ {
            return (0.0, 0.0, false, nil)
        }

        let sStart = firstNZ * hop
        let sEnd = min(n, (lastNZ + 1) * hop)
        let xTrim = Array(xn[sStart..<sEnd])
        if xTrim.count < frameLen {
            return (0.0, 0.0, false, nil)
        }

        // Measure 1: voice_over_room_db in speech band (200-5000 Hz)
        let sr = Double(sampleRate)
        let lpSpeech = min(5000.0, 0.45 * sr)
        var xb = Biquad.butterworthHP(fc: 200.0, sr: sr).apply(xTrim)
        xb = Biquad.butterworthLP(fc: lpSpeech, sr: sr).apply(xb)

        let nFrames = 1 + (xb.count - frameLen) / hop
        if nFrames < 3 {
            return (0.0, 0.0, false, nil)
        }

        let invFlen = 1.0 / Double(frameLen)
        var sm = [Double](repeating: 0.0, count: nFrames)
        var smMax = 0.0
        for i in 0..<nFrames {
            let val = dot(xb, i * hop, xb, i * hop, frameLen) * invFlen
            sm[i] = val
            if val > smMax { smMax = val }
        }
        if smMax <= 1e-18 {
            return (0.0, 0.0, false, nil)
        }

        let winFrames = min(nFrames, max(5, pyRound(localWindowSec / hopMS)))
        let halfWin = winFrames / 2
        var centers: [Int] = []
        var c = 0
        while c < nFrames {
            centers.append(c)
            c += floorStrideFrames
        }
        if centers.last != nFrames - 1 {
            centers.append(nFrames - 1)
        }

        var anchorFloors = [Double](repeating: 0.0, count: centers.count)
        for (idx, center) in centers.enumerated() {
            var a = center - halfWin
            if a < 0 { a = 0 }
            if a + winFrames > nFrames { a = nFrames - winFrames }
            anchorFloors[idx] = percentile(sm[a..<(a + winFrames)], q: floorPercentile)
        }

        var localFloor = [Double](repeating: 0.0, count: nFrames)
        if centers.count == 1 {
            for i in 0..<nFrames { localFloor[i] = anchorFloors[0] }
        } else {
            for k in 0..<(centers.count - 1) {
                let c0 = centers[k]
                let c1 = centers[k + 1]
                let v0 = anchorFloors[k]
                let v1 = anchorFloors[k + 1]
                let span = Double(c1 - c0)
                for t in c0...c1 {
                    let alpha = Double(t - c0) / span
                    localFloor[t] = v0 + alpha * (v1 - v0)
                }
            }
        }

        let p98 = percentile(sm, q: activePeakPercentile)
        let actThr = p98 * activeDynamicRatio
        var activeIdx: [Int] = []
        activeIdx.reserveCapacity(nFrames)
        for i in 0..<nFrames where sm[i] >= actThr {
            activeIdx.append(i)
        }
        if activeIdx.isEmpty {
            activeIdx = Array(0..<nFrames)
        }

        var sigSum = 0.0
        var floorSum = 0.0
        for i in activeIdx {
            sigSum += sm[i]
            floorSum += localFloor[i]
        }
        let sigMean = sigSum / Double(activeIdx.count)
        let rawFloorMean = floorSum / Double(activeIdx.count)
        let floorMean = max(rawFloorMean, sigMean * floorRelativeCap)
        let ratio = floorMean > 0.0 ? (sigMean / floorMean) : 1.0
        let voiceOverRoomDB = ratio > 1.0 ? max(0.0, 10.0 * log10(ratio)) : 0.0

        // Measure 2: voicing (pitch periodicity via 2-period NACF at ~8 kHz)
        let decim = max(1, pyRound(sr / 8000.0))
        let srP = sr / Double(decim)
        let lpPitch = min(3200.0, 0.40 * srP)
        var xpFull = Biquad.butterworthHP(fc: 65.0, sr: sr).apply(xTrim)
        let lpCoef = Biquad.butterworthLP(fc: lpPitch, sr: sr)
        xpFull = lpCoef.apply(xpFull)
        xpFull = lpCoef.apply(xpFull)

        var xp: [Double] = []
        xp.reserveCapacity((xpFull.count + decim - 1) / decim)
        var idxP = 0
        while idxP < xpFull.count {
            xp.append(xpFull[idxP])
            idxP += decim
        }

        let lagMin = max(4, pyRound(srP / f0MaxHz))
        let lagMax = max(lagMin + 2, pyRound(srP / f0MinHz))
        let extMax = max(lagMax + 2, pyRound(srP * 0.020))
        let corrWin = max(16, pyRound(srP * 0.030))
        let segLen = corrWin + extMax

        let stride = max(2, activeIdx.count / maxVoicingFrames)
        var voicingScores: [Double] = []
        var j = 0
        while j < activeIdx.count {
            let tIdx = activeIdx[j]
            let s0 = (tIdx * hop) / decim
            if s0 + segLen <= xp.count {
                voicingScores.append(
                    nacfTwoPeriod(xp, start: s0, segLen: segLen, lagMin: lagMin, lagMax: lagMax, extMax: extMax)
                )
            }
            j += stride
        }
        if voicingScores.isEmpty && xp.count >= segLen {
            voicingScores.append(
                nacfTwoPeriod(xp, start: 0, segLen: segLen, lagMin: lagMin, lagMax: lagMax, extMax: extMax)
            )
        }

        // Trimmed active audio shorter than one 50 ms voicing window cannot
        // distinguish voiced speech from a whisper; treat it as too short.
        if voicingScores.isEmpty {
            return (0.0, 0.0, false, nil)
        }

        let voicing = percentile(voicingScores, q: voicingPercentile)
        var voicingOverRoom: Double?
        if besidesRoom {
            let order = (0..<nFrames).sorted { (sm[$0], $0) < (sm[$1], $1) }, quarter = nFrames / 4
            func pitch(of frames: ArraySlice<Int>) -> Double? {
                let every = max(1, frames.count / (maxVoicingFrames / 2)), last = xp.count - segLen
                let scores = Swift.stride(from: frames.startIndex, to: frames.endIndex, by: every).compactMap { at -> Double? in
                    let start = (frames[at] * hop) / decim
                    guard start <= last else { return nil }
                    return nacfTwoPeriod(xp, start: start, segLen: segLen, lagMin: lagMin, lagMax: lagMax, extMax: extMax)
                }
                return scores.isEmpty ? nil : percentile(scores, q: voicingPercentile)
            }
            if let loud = pitch(of: order.suffix(quarter)), let quiet = pitch(of: order.prefix(quarter)) {
                voicingOverRoom = loud - quiet
            }
        }
        return (voiceOverRoomDB, voicing, true, voicingOverRoom)
    }

    public static func decide(
        voiceOverRoomDB: Double,
        voicing: Double,
        hasSignal: Bool = true,
        thresholds: Thresholds = .default
    ) -> Decision {
        guard hasSignal else {
            return Decision(
                voiceOverRoomDB: 0.0,
                voicing: 0.0,
                look: false,
                reason: "silent",
                hasSignal: false
            )
        }
        let isNoisy = voiceOverRoomDB < thresholds.minVoiceOverRoomDB
        let isWhisper = voicing < thresholds.minVoicing
        let reason: String
        if isNoisy && isWhisper {
            reason = "noisy+whisper"
        } else if isNoisy {
            reason = "noisy"
        } else if isWhisper {
            reason = "whisper"
        } else {
            reason = "quiet"
        }
        return Decision(
            voiceOverRoomDB: voiceOverRoomDB,
            voicing: voicing,
            look: isNoisy || isWhisper,
            reason: reason,
            hasSignal: true
        )
    }

    public static func evaluate(
        samples: [Float],
        sampleRate: Int = 16_000,
        thresholds: Thresholds = .default
    ) -> Decision {
        let m = measure(samples: samples, sampleRate: sampleRate)
        return decide(
            voiceOverRoomDB: m.voiceOverRoomDB,
            voicing: m.voicing,
            hasSignal: m.hasSignal,
            thresholds: thresholds
        )
    }

    public static func evaluate(
        samples: [Double],
        sampleRate: Int = 16_000,
        thresholds: Thresholds = .default
    ) -> Decision {
        let m = measure(samples: samples, sampleRate: sampleRate)
        return decide(
            voiceOverRoomDB: m.voiceOverRoomDB,
            voicing: m.voicing,
            hasSignal: m.hasSignal,
            thresholds: thresholds
        )
    }

    public func evaluate(samples: [Float], sampleRate: Int = 16_000) -> Decision {
        Self.evaluate(samples: samples, sampleRate: sampleRate, thresholds: thresholds)
    }

    public func evaluate(samples: [Double], sampleRate: Int = 16_000) -> Decision {
        Self.evaluate(samples: samples, sampleRate: sampleRate, thresholds: thresholds)
    }

    public func classify(samples: [Float], sampleRate: Int) -> LipReadingPolicy.AcousticCondition {
        evaluate(samples: samples, sampleRate: sampleRate).acousticCondition
    }
}
