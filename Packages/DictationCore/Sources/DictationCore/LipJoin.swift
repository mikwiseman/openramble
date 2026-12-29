import Foundation

/// Combines ear and lip-reader n-best hypotheses over a shared word lattice.
///
/// Direct Swift port of `files/scripts/graph.py` (`k_`, `slots`, `say`, `choose`),
/// `files/scripts/fuse.py` (`spoken`, `write`), and `research/camera-2026-12/macbook/join.py`
/// (`trusted`), preserving the fixed weights (`0.7` and `2.1`) chosen on the
/// choosing half of MOSI.
///
/// Placed in `DictationCore` (rather than C inside `engine/`) because:
/// 1. It follows the repository's boundary (`SecondEar` in `DictationCore`,
///    neural networks in `engine/`).
/// 2. `k_`, `slots`, and `tokens` rely on full Unicode letter/digit
///    classification, lowercasing, `ё -> е`, and scalar Levenshtein distance,
///    which Swift provides natively without adding tables or dependencies to
///    `engine/`.
/// 3. Each beam step evaluates the acoustic joint (~8,000 logits per active
///    hypothesis and frame) and runs log-softmax and pruning over them; actual
///    joining latency must be measured on real Mac takes before relying on a
///    budget.
public enum LipJoin {
    /// Weight on lip-reader log-probability (`lam` in `graph.py`).
    public static let lipWeight: Double = 0.7
    /// Additive per-word bonus (`bonus` in `graph.py`).
    public static let wordBonus: Double = 2.1

    /// One word entry inside a lattice slot. An empty `key` represents the skip
    /// (epsilon) transition `""` in `graph.py`.
    public struct Entry: Sendable, Equatable {
        public let key: String
        public let word: String

        public init(key: String, word: String) {
            self.key = key
            self.word = word
        }
    }

    /// One position in the word lattice, preserving exact insertion order.
    public struct Slot: Sendable, Equatable {
        public let entries: [Entry]

        public init(entries: [Entry]) {
            self.entries = entries
        }

        public var allowsSkip: Bool {
            entries.contains { $0.key.isEmpty }
        }
    }

    /// One vocabulary piece of the acoustic model.
    public struct Piece: Sendable, Equatable {
        public let text: String
        public let startsWord: Bool

        public init(text: String, startsWord: Bool) {
            self.text = text
            self.startsWord = startsWord
        }
    }

    /// One decoded candidate returned by `choose`.
    public struct Candidate: Sendable, Equatable {
        public let text: String
        public let acousticScore: Double
        public let lipScore: Double
        public let wordCount: Int

        public init(text: String, acousticScore: Double, lipScore: Double, wordCount: Int) {
            self.text = text
            self.acousticScore = acousticScore
            self.lipScore = lipScore
            self.wordCount = wordCount
        }
    }

    /// One decoded sentence returned by `say`.
    public struct LipSentence: Sendable, Equatable {
        public let text: String
        public let score: Double
        /// `score` for each of its pieces, the end counted, too. It isn't rounded.
        public let sureness: Double

        public init(text: String, score: Double, sureness: Double = -.infinity) {
            self.text = text
            self.score = score
            self.sureness = sureness
        }

        public static func == (one: Self, other: Self) -> Bool { one.text == other.text && one.score == other.score }
    }

    /// Precomputed vocabulary piece index built once per acoustic model so
    /// `ear.piece` and `key()` do not scan the entire vocabulary on every take.
    public struct AcousticIndex: Sendable, Equatable {
        public let insideWord: [String: [Int]]
        public let startsWord: [String: [Int]]
        public let punctuation: [Int]

        public init<R: AcousticScoring>(ear: R) {
            var by0: [String: [Int]] = [:]
            var by1: [String: [Int]] = [:]
            let nt = ear.tokenCount
            let blank = ear.blankToken
            for id in 0..<nt {
                if id == blank { continue }
                let piece = ear.piece(id)
                if piece.text.contains("<") { continue }
                let k = LipJoin.key(piece.text)
                if piece.startsWord {
                    by1[k, default: []].append(id)
                } else {
                    by0[k, default: []].append(id)
                }
            }
            self.insideWord = by0
            self.startsWord = by1
            self.punctuation = by0[""] ?? []
        }
    }

    /// Ear model interface required by `choose` and `write` (`Ramble` in `graph.py` / `fuse.py`).
    public protocol AcousticScoring {
        associatedtype State
        associatedtype Prediction

        var tokenCount: Int { get }
        var blankToken: Int { get }
        var durations: [Int] { get }

        func piece(_ id: Int) -> Piece
        func step(state: State?, lastToken: Int?) -> (state: State, prediction: Prediction)
        func joint(frameIndex: Int, predictions: [Prediction]) -> [[Double]]
        func text(for tokenIDs: [Int]) -> String
    }

    /// Lip-reader word-level scorer required by `choose` (`Lips.word` / `Lips.end`).
    public protocol LipWordScoring {
        associatedtype Prefix: Hashable

        var initialPrefix: Prefix { get }
        /// A reader that can't answer returns a score that isn't finite. The
        /// search then ends without a sentence, because a word nobody looked
        /// at must not count as a word that didn't fit.
        func word(after prefix: Prefix, word: String) -> (score: Double, next: Prefix)
        func end(after prefix: Prefix) -> Double
    }

    /// Lip-reader token decoder required by `say`.
    public protocol LipDecoding {
        var vocabSize: Int { get }
        func reset()
        func step(parentNode: Int, token: Int) -> (node: Int, logProbs: [Double])
        /// The same for several sentences at once, in their order. A reader that
        /// computes them together must give the very numbers `step` gives.
        func steps(_ asked: [(parentNode: Int, token: Int)]) -> [(node: Int, logProbs: [Double])]
        func piece(_ id: Int) -> String
    }

    /// Placeholder scorer used when choosing without lips (`L = None` in `graph.py`).
    public struct NoLipScorer: LipWordScoring, Sendable {
        public init() {}
        public var initialPrefix: Int { 0 }
        public func word(after prefix: Int, word: String) -> (score: Double, next: Int) { (0, 0) }
        public func end(after prefix: Int) -> Double { 0 }
    }

    // MARK: - Normalization (`k_` and `spoken`)

    /// Lowercased Unicode word key matching `graph.py`'s `k_(w)`:
    /// strips everything outside Unicode `\w` (and `_`), and maps `ё` to `е`.
    public static func key(_ word: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in lowercasedKey(word).unicodeScalars {
            let mapped: Unicode.Scalar = scalar == "\u{0451}" ? "\u{0435}" : scalar
            if isWordScalar(mapped) {
                out.append(mapped)
            }
        }
        return String(out)
    }

    /// Python lowercases before removing punctuation. Swift's scalar mapping
    /// misses Unicode Final_Sigma, which depends on the surrounding cased
    /// letters, ignoring marks and other case-ignorable scalars.
    private static func lowercasedKey(_ word: String) -> String {
        let scalars = word.unicodeScalars
        guard scalars.contains("Σ") else { return word.lowercased() }
        var out = String.UnicodeScalarView()
        var precededByCased = false
        for i in scalars.indices {
            let scalar = scalars[i]
            if scalar == "Σ", precededByCased {
                let rest = scalars[scalars.index(after: i)...]
                let next = rest.first { !$0.properties.isCaseIgnorable }
                out.append(next?.properties.isCased == true ? "σ" : "ς")
            } else {
                out.append(scalar)
            }
            if !scalar.properties.isCaseIgnorable { precededByCased = scalar.properties.isCased }
        }
        return String(out).lowercased()
    }

    private static func isWordScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber:
            return true
        default:
            return false
        }
    }

    private static let numberOnes = [
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine",
        "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen",
    ]
    private static let numberTens = [
        "x", "x", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety",
    ]
    private static let fillerDrop: Set<String> = [
        "um", "uh", "umm", "uhh", "uhm", "hmm", "mm", "mhm", "er", "erm", "ah", "eh", "hm", "mmm",
    ]

    /// Expands a non-negative integer string into English words (`words.py`'s `num`).
    private static func spokenNumber(_ digits: String) -> [String] {
        let trimmed = digits.drop { $0 == "0" }
        let normalized = trimmed.isEmpty ? "0" : String(trimmed)
        guard let value = Int(normalized), value < 1_000_000 else {
            return normalized.map(String.init)
        }
        return spokenNumberInt(value)
    }

    private static func spokenNumberInt(_ n: Int) -> [String] {
        if n < 20 { return [numberOnes[n]] }
        if n < 100 {
            let rem = n % 10
            return rem == 0 ? [numberTens[n / 10]] : [numberTens[n / 10], numberOnes[rem]]
        }
        if n < 1000 {
            let rem = n % 100
            return [numberOnes[n / 100], "hundred"] + (rem == 0 ? [] : spokenNumberInt(rem))
        }
        if n >= 1900 && n < 2000 {
            let rem = n % 100
            let tail: [String]
            if rem > 9 {
                tail = spokenNumberInt(rem)
            } else if rem > 0 {
                tail = ["oh", numberOnes[rem]]
            } else {
                tail = ["hundred"]
            }
            return spokenNumberInt(n / 100) + tail
        }
        if n >= 2000 && n < 2100 {
            let rem = n % 100
            return ["two", "thousand"] + (rem == 0 ? [] : spokenNumberInt(rem))
        }
        if n < 1_000_000 {
            let rem = n % 1000
            return spokenNumberInt(n / 1000) + ["thousand"] + (rem == 0 ? [] : spokenNumberInt(rem))
        }
        return String(n).map(String.init)
    }

    /// Turns a written word into the lip-reader words matching `fuse.py`'s `spoken(w)`.
    public static func spoken(_ word: String) -> [String] {
        let lower = word.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        let scalars = Array(lower.unicodeScalars)
        var out: [String] = []
        var i = 0
        while i < scalars.count {
            let s = scalars[i]
            if (s >= "a" && s <= "z") || s == "'" {
                let start = i
                i += 1
                while i < scalars.count && ((scalars[i] >= "a" && scalars[i] <= "z") || scalars[i] == "'") {
                    i += 1
                }
                var a = start
                var b = i
                while a < b && scalars[a] == "'" { a += 1 }
                while b > a && scalars[b - 1] == "'" { b -= 1 }
                if a < b {
                    let token = String(String.UnicodeScalarView(scalars[a..<b]))
                    if !fillerDrop.contains(token) {
                        out.append(token)
                    }
                }
            } else if s >= "0" && s <= "9" {
                let start = i
                i += 1
                while i < scalars.count && scalars[i] >= "0" && scalars[i] <= "9" {
                    i += 1
                }
                let digits = String(String.UnicodeScalarView(scalars[start..<i]))
                out.append(contentsOf: spokenNumber(digits))
            } else {
                i += 1
            }
        }
        return out
    }

    /// Normalizes a Russian written word into lip-reader words (Answer 2 of
    /// REVIEW-1.md): lowercase, `ё` -> `е`, runs of letters and digits separated
    /// by whitespace or punctuation. English `spoken(_:)` stays the default until
    /// Russian lip reading is proven.
    public static func russianSpoken(_ word: String) -> [String] {
        var out: [String] = []
        var cur = String.UnicodeScalarView()
        for scalar in word.lowercased().unicodeScalars {
            let mapped: Unicode.Scalar = scalar == "\u{0451}" ? "\u{0435}" : scalar
            if isWordScalar(mapped) {
                cur.append(mapped)
            } else if [.nonspacingMark, .format].contains(mapped.properties.generalCategory) {
                // A stress mark or a soft hyphen stands inside a word.
                continue
            } else if !cur.isEmpty {
                out.append(String(cur))
                cur.removeAll(keepingCapacity: true)
            }
        }
        if !cur.isEmpty {
            out.append(String(cur))
        }
        return out
    }

    // MARK: - Word lattice (`slots`)

    /// Lays n-best sentences over each other into a confusion network (`graph.py`'s `slots`).
    public static func slots(_ sentences: [String]) -> [Slot] {
        var result: [Slot] = []
        var first = true
        for sentence in sentences {
            let words: [(key: String, word: String)] = sentence
                .split(whereSeparator: \.isWhitespace)
                .compactMap { part in
                    let raw = String(part)
                    let k = key(raw)
                    return k.isEmpty ? nil : (k, raw)
                }
            if first {
                result = words.map { Slot(entries: [Entry(key: $0.key, word: $0.word)]) }
                first = false
                continue
            }
            let n = result.count
            let m = words.count
            let skipCosts = result.map { $0.allowsSkip ? 0.0 : 1.0 }
            let cols = m + 1
            var dp = Array(repeating: 0.0, count: (n + 1) * cols)
            for i in 1..<(n + 1) {
                dp[i * cols] = dp[(i - 1) * cols] + skipCosts[i - 1]
            }
            for j in 1..<(m + 1) {
                dp[j] = Double(j)
            }
            let wordScalars = words.map { Array($0.key.unicodeScalars) }
            let slotScalars = result.map { slot in
                slot.entries.filter { !$0.key.isEmpty }.map { ($0.key, Array($0.key.unicodeScalars)) }
            }
            func subCost(_ i: Int, _ j: Int) -> Double {
                let a = words[j - 1].key
                let entries = slotScalars[i - 1]
                if entries.isEmpty { return 1.0 }
                for (bKey, _) in entries where bKey == a {
                    return 0.0
                }
                let aS = wordScalars[j - 1]
                var bestDist = Double.infinity
                for (_, bS) in entries {
                    let d = 1.0 - normalizedLevenshteinSimilarity(aS, bS)
                    if d < bestDist { bestDist = d }
                }
                return 0.6 + 0.6 * bestDist
            }

            if n > 0 && m > 0 {
                for i in 1...n {
                    for j in 1...m {
                        let sub = dp[(i - 1) * cols + (j - 1)] + subCost(i, j)
                        let del = dp[(i - 1) * cols + j] + skipCosts[i - 1]
                        let ins = dp[i * cols + (j - 1)] + 1.0
                        dp[i * cols + j] = min(sub, min(del, ins))
                    }
                }
            }

            var i = n
            var j = m
            var aligned: [Slot] = []
            aligned.reserveCapacity(n + m)
            while i > 0 || j > 0 {
                if i > 0 && j > 0 {
                    let sub = subCost(i, j)
                    if abs(dp[i * cols + j] - dp[(i - 1) * cols + (j - 1)] - sub) < 1e-9 {
                        var entries = result[i - 1].entries
                        let a = words[j - 1].key
                        if !entries.contains(where: { $0.key == a }) {
                            entries.append(Entry(key: a, word: words[j - 1].word))
                        }
                        aligned.append(Slot(entries: entries))
                        i -= 1
                        j -= 1
                        continue
                    }
                }
                if i > 0 && abs(dp[i * cols + j] - dp[(i - 1) * cols + j] - skipCosts[i - 1]) < 1e-9 {
                    var entries = result[i - 1].entries
                    if !entries.contains(where: { $0.key.isEmpty }) {
                        entries.append(Entry(key: "", word: ""))
                    }
                    aligned.append(Slot(entries: entries))
                    i -= 1
                    continue
                }
                aligned.append(Slot(entries: [
                    Entry(key: words[j - 1].key, word: words[j - 1].word),
                    Entry(key: "", word: ""),
                ]))
                j -= 1
            }
            result = aligned.reversed()
        }
        return result
    }

    static func normalizedLevenshteinSimilarity(_ a: [Unicode.Scalar], _ b: [Unicode.Scalar]) -> Double {
        let m = max(a.count, b.count)
        if m == 0 { return 1.0 }
        let dist = levenshteinDistance(a, b)
        return 1.0 - Double(dist) / Double(m)
    }

    private static func levenshteinDistance(_ a: [Unicode.Scalar], _ b: [Unicode.Scalar]) -> Int {
        if a == b { return 0 }
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var prev = Array(0...b.count)
        var curr = Array(repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            curr[0] = i
            let ca = a[i - 1]
            for j in 1...b.count {
                let cost = ca == b[j - 1] ? 0 : 1
                let del = prev[j] + 1
                let ins = curr[j - 1] + 1
                let sub = prev[j - 1] + cost
                curr[j] = min(del, min(ins, sub))
            }
            swap(&prev, &curr)
        }
        return prev[b.count]
    }

    // MARK: - Lip-reader n-best decoding (`say`)

    /// Beam-searches the lip reader's decoder for its top `beam` sentences (`graph.py`'s `say`).
    public static func say<D: LipDecoding>(
        decoder: D,
        frameCount: Int,
        beam: Int = 10
    ) -> [LipSentence] {
        guard frameCount >= 0, beam > 0, decoder.vocabSize > 2 else { return [] }
        decoder.reset()
        let root = decoder.step(parentNode: -1, token: 2)
        guard root.node >= 0, isUsable(root.logProbs) else { return [] }

        // What each sentence was made of: the node it goes on from, and its newest piece.
        var active: [(ids: [Int], score: Double, parent: Int)] = [([], 0.0, -1)]
        var finished: [(norm: Double, score: Double, ids: [Int])] = []
        let limit = min(110, frameCount / 3 + 8)
        let topK = min(2 * beam, decoder.vocabSize)

        for stepLen in 1...limit {
            var candidates: [(score: Double, prefix: [Int], token: Int, node: Int)] = []
            // All of them in one go: that is where nearly all of the time goes.
            let stepped = stepLen == 1 ? [root] : decoder.steps(active.map { ($0.parent, $0.ids.last!) })
            guard stepped.count == active.count,
                  stepped.allSatisfy({ $0.node >= 0 && isUsable($0.logProbs) }) else { return [] }
            for ((prefix, score, _), said) in zip(active, stepped) {
                var lp = said.logProbs
                if lp.count > 0 { lp[0] = -99.0 }
                if lp.count > 1 { lp[1] = -99.0 }
                if lp.count > 3 { lp[3] = -99.0 }

                for tok in highest(topK, of: lp) {
                    candidates.append((score + lp[tok], prefix, tok, said.node))
                }
            }

            let sorted = stableSortDescending(candidates) { $0.score }
            active = []
            for cand in sorted.prefix(2 * beam) {
                if cand.token == 2 {
                    finished.append((cand.score / Double(stepLen), cand.score, cand.prefix))
                } else {
                    active.append((cand.prefix + [cand.token], cand.score, cand.node))
                }
                if active.count == beam { break }
            }
            if finished.count >= beam || active.isEmpty { break }
        }

        let bestFinished = stableSortDescending(finished) { $0.norm }
        return bestFinished.prefix(beam).map { item in
            let raw = item.ids.map { decoder.piece($0) }.joined()
            let text = raw
                .replacingOccurrences(of: "\u{2581}", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return LipSentence(text: text, score: roundHalfToEven(item.score, places: 2), sureness: item.norm)
        }
    }

    /// Where the `count` highest values stand, the highest first; of equal ones
    /// the earlier first.
    static func highest(_ count: Int, of values: [Double]) -> [Int] {
        guard count > 0 else { return [] }
        var kept: [Int] = []
        kept.reserveCapacity(count + 1)
        for index in values.indices {
            let value = values[index]
            if kept.count == count, value <= values[kept[count - 1]] { continue }
            var place = kept.count
            while place > 0, value > values[kept[place - 1]] { place -= 1 }
            kept.insert(index, at: place)
            if kept.count > count { kept.removeLast() }
        }
        return kept
    }

    // MARK: - Ear n-best beam search (`write`)

    private struct WriteHypothesis<S, P, LP: Hashable> {
        var a: Double
        var l: Double
        var n: Int
        var st: S
        var last: Int?
        var p: P?
        var ids: [Int]
        var cur: String
        var pre: LP?
        var tot: Double
    }

    /// Runs the ear's frame-synchronous TDT beam search (`files/scripts/fuse.py`'s
    /// `write`), optionally scoring finished words with `lips`.
    ///
    /// Called with `lips: nil`, `lipWeight: 0`, `wordBonus: 0`, `nbest: 8` to
    /// produce the ear's 8 best sentences for `slots(...)`.
    public static func write<R: AcousticScoring, L: LipWordScoring>(
        ear: R,
        frameCount: Int,
        lips: L?,
        lipWeight: Double = 0.0,
        wordBonus: Double = 0.0,
        beam: Int = 12,
        margin: Double = 9.0,
        top: Int = 8,
        tokenDrop: Double = 9.0,
        nbest: Int = 8,
        endWeight: Double = 1.0,
        spokenWords: (String) -> [String] = spoken
    ) -> [Candidate] {
        guard frameCount > 0, beam > 0, ear.tokenCount > 0,
              ear.blankToken >= 0, ear.blankToken < ear.tokenCount,
              !ear.durations.isEmpty else { return [] }
        let nt = ear.tokenCount
        let blank = ear.blankToken
        let durs = ear.durations
        let durOneIndex = durs.firstIndex(of: 1) ?? 0
        let kTop = min(top, nt)
        let useLips = lips != nil && lipWeight != 0.0

        var lipsAnswer = true
        // Asked through a function: read directly inside the loop, the compiler takes
        // it for a constant and leaves the way out away.
        func isAnswering() -> Bool { lipsAnswer }

        typealias WHyp = WriteHypothesis<R.State, R.Prediction, L.Prefix>

        func score(_ h: inout WHyp) {
            h.tot = h.a + lipWeight * h.l + wordBonus * Double(h.n)
        }

        func close(_ h: inout WHyp) {
            if !h.cur.isEmpty {
                for w in spokenWords(h.cur) {
                    h.n += 1
                    if useLips, let lips, let pre = h.pre {
                        let (q, nextPre) = lips.word(after: pre, word: w)
                        if !q.isFinite { lipsAnswer = false }
                        h.pre = nextPre
                        h.l += q
                    }
                }
                h.cur = ""
            }
        }

        func put(_ bucket: inout OrderedBucket<[Int], WHyp>, _ hyp: WHyp) {
            if var existing = bucket[hyp.ids] {
                let merged = logAddExp(hyp.a, existing.a)
                if hyp.a > existing.a {
                    var winner = hyp
                    winner.a = merged
                    score(&winner)
                    bucket[hyp.ids] = winner
                } else {
                    existing.a = merged
                    score(&existing)
                    bucket[hyp.ids] = existing
                }
            } else {
                bucket[hyp.ids] = hyp
            }
        }

        func prune(_ bucket: OrderedBucket<[Int], WHyp>) -> [WHyp] {
            if bucket.isEmpty { return [] }
            let ranked = stableSortDescending(bucket.values) { $0.tot }
            let kept = Array(ranked.prefix(beam))
            guard let best = kept.first?.tot else { return [] }
            return kept.filter { $0.tot > best - margin }
        }

        let initialStep = ear.step(state: nil, lastToken: nil)
        var start = WHyp(
            a: 0.0,
            l: 0.0,
            n: 0,
            st: initialStep.state,
            last: nil,
            p: initialStep.prediction,
            ids: [],
            cur: "",
            pre: lips?.initialPrefix,
            tot: 0.0
        )
        score(&start)

        var buckets = Array(repeating: OrderedBucket<[Int], WHyp>(), count: frameCount + 6)
        var done = OrderedBucket<[Int], WHyp>()
        var predMemo: [[Int]: (state: R.State, prediction: R.Prediction)] = [:]
        var pieceCache: [Int: Piece] = [:]
        buckets[0][[]] = start

        for t in 0..<frameCount {
            var active = prune(buckets[t])
            buckets[t] = OrderedBucket()
            var same = 0
            while !active.isEmpty {
                var preds: [R.Prediction] = []
                preds.reserveCapacity(active.count)
                for idx in active.indices {
                    if active[idx].p == nil {
                        let keyIDs = active[idx].ids
                        let stepped: (state: R.State, prediction: R.Prediction)
                        if let cached = predMemo[keyIDs] {
                            stepped = cached
                        } else {
                            stepped = ear.step(state: active[idx].st, lastToken: active[idx].last)
                            predMemo[keyIDs] = stepped
                        }
                        active[idx].st = stepped.state
                        active[idx].p = stepped.prediction
                    }
                    preds.append(active[idx].p!)
                }

                let rawJoint = ear.joint(frameIndex: t, predictions: preds)
                guard rawJoint.count == active.count else { return [] }
                var nx = OrderedBucket<[Int], WHyp>()

                for (i, h) in active.enumerated() {
                    let row = rawJoint[i]
                    guard row.count == nt + durs.count else { return [] }
                    let q = logSoftmax(row[0..<nt])
                    let du = logSoftmax(row[nt..<row.count])
                    guard !q.isEmpty, !du.isEmpty else { return [] }

                    let durOrder = du.indices.sorted { lhs, rhs in
                        if du[lhs] != du[rhs] { return du[lhs] > du[rhs] }
                        return lhs < rhs
                    }
                    let top2 = Array(durOrder.prefix(2))
                    let dd = top2.filter { du[$0] > du[top2[0]] - 3.0 }

                    // Blank transition (always advances at least 1 frame).
                    var blankHyp = h
                    var bkIdx = dd[0]
                    var bd = durs[bkIdx]
                    if bd == 0 {
                        bd = 1
                        bkIdx = durOneIndex
                    }
                    blankHyp.a += q[blank] + du[bkIdx]
                    score(&blankHyp)
                    if t + bd < frameCount {
                        put(&buckets[t + bd], blankHyp)
                    } else {
                        put(&done, blankHyp)
                    }

                    if same >= 8 { continue }

                    var nb = q
                    nb[blank] = -99.0
                    let topTokens = nb.indices.sorted { lhs, rhs in
                        if nb[lhs] != nb[rhs] { return nb[lhs] > nb[rhs] }
                        return lhs < rhs
                    }.prefix(kTop)
                    guard let bestNonBlank = topTokens.first.map({ nb[$0] }) else { continue }
                    let best = max(bestNonBlank, q[blank])

                    for c in topTokens {
                        if nb[c] < best - tokenDrop { continue }
                        let pc: Piece
                        if let cached = pieceCache[c] {
                            pc = cached
                        } else {
                            pc = ear.piece(c)
                            pieceCache[c] = pc
                        }
                        var base = h
                        if pc.startsWord {
                            close(&base)
                        }
                        base.cur += pc.text
                        base.ids = h.ids + [c]
                        base.last = c
                        base.p = nil
                        for k in dd {
                            var g = base
                            g.a += nb[c] + du[k]
                            score(&g)
                            let d = durs[k]
                            if d == 0 {
                                put(&nx, g)
                            } else if t + d < frameCount {
                                put(&buckets[t + d], g)
                            } else {
                                put(&done, g)
                            }
                        }
                    }
                }
                guard isAnswering() else { return [] }
                active = nx.isEmpty ? [] : prune(nx)
                same += 1
            }
        }

        var finished = done.values
        for idx in finished.indices {
            close(&finished[idx])
            if useLips, let lips, let pre = finished[idx].pre {
                let q = lips.end(after: pre)
                if !q.isFinite { lipsAnswer = false }
                finished[idx].l += endWeight * q
            }
            score(&finished[idx])
        }
        guard lipsAnswer else { return [] }
        let best = stableSortDescending(finished) { $0.tot }
        return best.prefix(max(1, nbest)).map { h in
            Candidate(
                text: ear.text(for: h.ids).trimmingCharacters(in: .whitespacesAndNewlines),
                acousticScore: roundHalfToEven(h.a, places: 3),
                lipScore: roundHalfToEven(h.l, places: 3),
                wordCount: h.n
            )
        }
    }

    /// Ear-only specialization of `write` (`L = None`, `lam = 0`, `bonus = 0`).
    public static func writeWithoutLips<R: AcousticScoring>(
        ear: R,
        frameCount: Int,
        beam: Int = 12,
        margin: Double = 9.0,
        top: Int = 8,
        tokenDrop: Double = 9.0,
        nbest: Int = 8,
        spokenWords: (String) -> [String] = spoken
    ) -> [Candidate] {
        write(
            ear: ear,
            frameCount: frameCount,
            lips: Optional<NoLipScorer>.none,
            lipWeight: 0.0,
            wordBonus: 0.0,
            beam: beam,
            margin: margin,
            top: top,
            tokenDrop: tokenDrop,
            nbest: nbest,
            spokenWords: spokenWords
        )
    }

    /// Returns the ear's non-empty n-best sentences (`graph.py` line 118:
    /// `[z[0] for z in write(R, E, None, 0., 0., nbest=8) if z[0]]`).
    public static func earSentences<R: AcousticScoring>(
        ear: R,
        frameCount: Int,
        nbest: Int = 8,
        beam: Int = 12,
        margin: Double = 9.0,
        top: Int = 8,
        tokenDrop: Double = 9.0
    ) -> [String] {
        writeWithoutLips(
            ear: ear,
            frameCount: frameCount,
            beam: beam,
            margin: margin,
            top: top,
            tokenDrop: tokenDrop,
            nbest: nbest
        ).map(\.text).filter { !$0.isEmpty }
    }

    // MARK: - Joint lattice decoding (`choose`)

    /// Insertion-ordered map preserving Python `dict` iteration order on score ties.
    private struct OrderedBucket<Key: Hashable, Value> {
        var keys: [Key] = []
        var values: [Value] = []
        var indexByKey: [Key: Int] = [:]

        var isEmpty: Bool { values.isEmpty }

        subscript(key: Key) -> Value? {
            get { indexByKey[key].map { values[$0] } }
            set {
                if let val = newValue {
                    if let idx = indexByKey[key] {
                        values[idx] = val
                    } else {
                        indexByKey[key] = values.count
                        keys.append(key)
                        values.append(val)
                    }
                }
            }
        }
    }

    private struct StateKey: Hashable {
        let ids: [Int]
        let at: Int
        let rem: String
    }

    private struct Hypothesis<S, P, LP: Hashable> {
        var a: Double
        var l: Double
        var n: Int
        var st: S
        var last: Int?
        var p: P?
        var ids: [Int]
        var at: Int
        var rem: String
        var pre: LP?
        var tot: Double
    }

    /// Searches all paths through `slots`, scoring each by
    /// `acoustic + lipWeight * lip + wordBonus * words` (`graph.py`'s `choose`).
    ///
    /// Pass a prebuilt `AcousticIndex` (constructed once per loaded acoustic
    /// model) to avoid rescanning `ear.piece` and `key()` on every take.
    public static func choose<R: AcousticScoring, L: LipWordScoring>(
        ear: R,
        frameCount: Int,
        lips: L?,
        slots: [Slot],
        lipWeight: Double = lipWeight,
        wordBonus: Double = wordBonus,
        beam: Int = 16,
        margin: Double = 12.0,
        spokenWords: (String) -> [String] = spoken,
        index: AcousticIndex? = nil
    ) -> [Candidate] {
        guard frameCount > 0, !slots.isEmpty, beam > 0,
              ear.tokenCount > 0, ear.blankToken >= 0, ear.blankToken < ear.tokenCount,
              !ear.durations.isEmpty else { return [] }
        let nt = ear.tokenCount
        let blank = ear.blankToken
        let durs = ear.durations
        let kCount = slots.count

        let pieceIndex = index ?? AcousticIndex(ear: ear)
        let by0 = pieceIndex.insideWord
        let by1 = pieceIndex.startsWord

        // Precompute reachable words and endability from every slot index.
        var nxtTransitions: [[(nextAt: Int, key: String, word: String)]] = Array(repeating: [], count: kCount + 1)
        var nxtCanEnd: [Bool] = Array(repeating: false, count: kCount + 1)
        for i in stride(from: kCount, through: 0, by: -1) {
            var outs: [(Int, String, String)] = []
            var j = i
            while j < kCount {
                for entry in slots[j].entries where !entry.key.isEmpty {
                    outs.append((j + 1, entry.key, entry.word))
                }
                if !slots[j].allowsSkip { break }
                j += 1
            }
            nxtTransitions[i] = outs
            nxtCanEnd[i] = (j == kCount)
        }

        var lipsAnswer = true
        // Asked through a function: read directly inside the loop, the compiler takes
        // it for a constant and leaves the way out away.
        func isAnswering() -> Bool { lipsAnswer }

        typealias Hyp = Hypothesis<R.State, R.Prediction, L.Prefix>

        func score(_ h: inout Hyp) {
            h.tot = h.a + lipWeight * h.l + wordBonus * Double(h.n)
        }

        func put(_ bucket: inout OrderedBucket<StateKey, Hyp>, _ hyp: Hyp) {
            let k = StateKey(ids: hyp.ids, at: hyp.at, rem: hyp.rem)
            if var existing = bucket[k] {
                let merged = logAddExp(hyp.a, existing.a)
                if hyp.a > existing.a {
                    var winner = hyp
                    winner.a = merged
                    score(&winner)
                    bucket[k] = winner
                } else {
                    existing.a = merged
                    score(&existing)
                    bucket[k] = existing
                }
            } else {
                bucket[k] = hyp
            }
        }

        func prune(_ bucket: OrderedBucket<StateKey, Hyp>) -> [Hyp] {
            if bucket.isEmpty { return [] }
            let ranked = stableSortDescending(bucket.values) { $0.tot }
            let top = Array(ranked.prefix(beam))
            guard let best = top.first?.tot else { return [] }
            return top.filter { $0.tot > best - margin }
        }

        let initialStep = ear.step(state: nil, lastToken: nil)
        let initialLipPrefix = lips?.initialPrefix

        var buckets = Array(repeating: OrderedBucket<StateKey, Hyp>(), count: frameCount + 6)
        var done = OrderedBucket<StateKey, Hyp>()
        var predMemo: [[Int]: (state: R.State, prediction: R.Prediction)] = [:]

        var start = Hyp(
            a: 0.0,
            l: 0.0,
            n: 0,
            st: initialStep.state,
            last: nil,
            p: initialStep.prediction,
            ids: [],
            at: 0,
            rem: "",
            pre: initialLipPrefix,
            tot: 0.0
        )
        score(&start)
        buckets[0][StateKey(ids: [], at: 0, rem: "")] = start

        func enter(_ h: Hyp, nextAt: Int, key: String, word: String) -> Hyp {
            var g = h
            g.at = nextAt
            g.rem = key
            for w in spokenWords(word) {
                g.n += 1
                if let lips, let pre = g.pre {
                    let (q, nextPre) = lips.word(after: pre, word: w)
                    if !q.isFinite { lipsAnswer = false }
                    g.pre = nextPre
                    g.l += q
                }
            }
            // Note: matches files/scripts/graph.py line 69-74, which does not
            // refresh g.tot inside enter() before sorting `go`.
            return g
        }

        let pun = pieceIndex.punctuation
        let durOneIndex = durs.firstIndex(of: 1) ?? 0

        for t in 0..<frameCount {
            var active = prune(buckets[t])
            buckets[t] = OrderedBucket()
            var same = 0
            while !active.isEmpty {
                var preds: [R.Prediction] = []
                preds.reserveCapacity(active.count)
                for idx in active.indices {
                    if active[idx].p == nil {
                        let keyIDs = active[idx].ids
                        let stepped: (state: R.State, prediction: R.Prediction)
                        if let cached = predMemo[keyIDs] {
                            stepped = cached
                        } else {
                            stepped = ear.step(state: active[idx].st, lastToken: active[idx].last)
                            predMemo[keyIDs] = stepped
                        }
                        active[idx].st = stepped.state
                        active[idx].p = stepped.prediction
                    }
                    preds.append(active[idx].p!)
                }

                let rawJoint = ear.joint(frameIndex: t, predictions: preds)
                guard rawJoint.count == active.count else { return [] }
                var nx = OrderedBucket<StateKey, Hyp>()

                for (i, h) in active.enumerated() {
                    let row = rawJoint[i]
                    guard row.count == nt + durs.count else { return [] }
                    let q = logSoftmax(row[0..<nt])
                    let du = logSoftmax(row[nt..<row.count])
                    guard !q.isEmpty, !du.isEmpty else { return [] }

                    let durOrder = du.indices.sorted { lhs, rhs in
                        if du[lhs] != du[rhs] { return du[lhs] > du[rhs] }
                        return lhs < rhs
                    }
                    let top2 = Array(durOrder.prefix(2))
                    let dd = top2.filter { du[$0] > du[top2[0]] - 3.0 }

                    // Blank transition (always advances at least 1 frame).
                    var blankHyp = h
                    var bkIdx = dd[0]
                    var bd = durs[bkIdx]
                    if bd == 0 {
                        bd = 1
                        bkIdx = durOneIndex
                    }
                    blankHyp.a += q[blank] + du[bkIdx]
                    score(&blankHyp)
                    if t + bd < frameCount {
                        put(&buckets[t + bd], blankHyp)
                    } else {
                        put(&done, blankHyp)
                    }

                    if same >= 8 { continue }

                    var go: [(c: Int, base: Hyp, rem: String)] = []
                    if !h.rem.isEmpty {
                        let remScalars = Array(h.rem.unicodeScalars)
                        let maxN = min(remScalars.count, 14)
                        for n in 0...maxN {
                            let prefix = String(String.UnicodeScalarView(remScalars[0..<n]))
                            if let toks = by0[prefix] {
                                let suffix = String(String.UnicodeScalarView(remScalars[n..<remScalars.count]))
                                for c in toks where n > 0 || q[c] > -4.0 {
                                    go.append((c, h, suffix))
                                }
                            }
                        }
                    } else {
                        if !pun.isEmpty {
                            var bestPun = pun[0]
                            var bestScore = q[bestPun]
                            for c in pun.dropFirst() where q[c] > bestScore {
                                bestScore = q[c]
                                bestPun = c
                            }
                            if bestScore > -6.0 {
                                go.append((bestPun, h, ""))
                            }
                        }
                        for (j, k, w) in nxtTransitions[h.at] {
                            let kScalars = Array(k.unicodeScalars)
                            let maxN = min(kScalars.count, 14)
                            var z: [(c: Int, n: Int)] = []
                            if maxN >= 1 {
                                for n in 1...maxN {
                                    let prefix = String(String.UnicodeScalarView(kScalars[0..<n]))
                                    if let toks = by1[prefix] {
                                        for c in toks where q[c] > -16.0 {
                                            z.append((c, n))
                                        }
                                    }
                                }
                            }
                            if let emptyToks = by1[""] {
                                for c in emptyToks where q[c] > -6.0 && q[c] > -16.0 {
                                    z.append((c, 0))
                                }
                            }
                            if !z.isEmpty {
                                let entered = enter(h, nextAt: j, key: k, word: w)
                                for (c, n) in z {
                                    let suffix = String(String.UnicodeScalarView(kScalars[n..<kScalars.count]))
                                    go.append((c, entered, suffix))
                                }
                            }
                        }
                    }

                    let rankedGo = stableSortDescending(go) { q[$0.c] + $0.base.tot }
                    for (c, base, rem) in rankedGo.prefix(10) {
                        for k in dd {
                            var g = base
                            g.rem = rem
                            g.a += q[c] + du[k]
                            g.ids = h.ids + [c]
                            g.last = c
                            g.p = nil
                            score(&g)
                            let d = durs[k]
                            if d == 0 {
                                put(&nx, g)
                            } else if t + d < frameCount {
                                put(&buckets[t + d], g)
                            } else {
                                put(&done, g)
                            }
                        }
                    }
                }
                guard isAnswering() else { return [] }
                active = nx.isEmpty ? [] : prune(nx)
                same += 1
            }
        }

        var finished = done.values.filter { $0.rem.isEmpty && nxtCanEnd[$0.at] }
        if let lips {
            for idx in finished.indices {
                if let pre = finished[idx].pre {
                    let q = lips.end(after: pre)
                    if !q.isFinite { lipsAnswer = false }
                    finished[idx].l += q
                    score(&finished[idx])
                }
            }
        }
        guard lipsAnswer else { return [] }
        let best = stableSortDescending(finished) { $0.tot }
        return best.prefix(4).map { h in
            Candidate(
                text: ear.text(for: h.ids).trimmingCharacters(in: .whitespacesAndNewlines),
                acousticScore: roundHalfToEven(h.a, places: 3),
                lipScore: roundHalfToEven(h.l, places: 3),
                wordCount: h.n
            )
        }
    }

    public static func chooseWithoutLips<R: AcousticScoring>(
        ear: R,
        frameCount: Int,
        slots: [Slot],
        lipWeight: Double = lipWeight,
        wordBonus: Double = wordBonus,
        beam: Int = 16,
        margin: Double = 12.0,
        spokenWords: (String) -> [String] = spoken,
        index: AcousticIndex? = nil
    ) -> [Candidate] {
        choose(
            ear: ear,
            frameCount: frameCount,
            lips: Optional<NoLipScorer>.none,
            slots: slots,
            lipWeight: lipWeight,
            wordBonus: wordBonus,
            beam: beam,
            margin: margin,
            spokenWords: spokenWords,
            index: index
        )
    }

    /// Falls back to the lips' own best sentence when the ear heard fewer than
    /// a third as many words (`macbook/join.py`'s `trusted`).
    public static func trusted(heard: String, joined: String, seen: String) -> String {
        let heardCount = heard.split(whereSeparator: \.isWhitespace).count
        let seenCount = seen.split(whereSeparator: \.isWhitespace).count
        return 3 * heardCount < seenCount ? seen : joined
    }

    // MARK: - Math helpers

    private static func isUsable(_ logProbs: [Double]) -> Bool {
        !logProbs.isEmpty && logProbs.allSatisfy { $0 < .infinity }
    }

    private static func logAddExp(_ a: Double, _ b: Double) -> Double {
        if a == b { return a + log(2.0) }
        let hi = max(a, b)
        let lo = min(a, b)
        return hi + log1p(exp(lo - hi))
    }

    /// Empty when the row holds a number that is none: a damaged model gives
    /// such rows, and no sentence may come out of one.
    private static func logSoftmax(_ slice: ArraySlice<Double>) -> [Double] {
        guard let maxVal = slice.max() else { return [] }
        var sumExp = 0.0
        for v in slice {
            sumExp += exp(v - maxVal)
        }
        guard sumExp.isFinite else { return [] }
        let logSum = log(sumExp)
        return slice.map { ($0 - maxVal) - logSum }
    }

    private static func stableSortDescending<T>(_ items: [T], by key: (T) -> Double) -> [T] {
        items.enumerated().sorted { lhs, rhs in
            let lk = key(lhs.element)
            let rk = key(rhs.element)
            if lk != rk { return lk > rk }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    private static func roundHalfToEven(_ value: Double, places: Int) -> Double {
        let scale = pow(10.0, Double(places))
        let rounded = (value * scale).rounded(.toNearestOrEven) / scale
        return rounded == 0.0 ? 0.0 : rounded
    }
}

public extension LipJoin.LipDecoding {
    func steps(_ asked: [(parentNode: Int, token: Int)]) -> [(node: Int, logProbs: [Double])] {
        asked.map { step(parentNode: $0.parentNode, token: $0.token) }
    }
}
