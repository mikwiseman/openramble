import Foundation

/// Coarse category of the focused application for context-gated term disambiguation.
public enum ContextAppCategory: String, Sendable, Equatable, Codable, CaseIterable {
    case general
    case codeEditor
    case terminal
    case aiChat
}

/// Surrounding context that helps disambiguate colliding technical terms and sound-alikes
/// without rewriting ordinary speech.
public struct DictationContext: Sendable, Equatable {
    /// Technical terms visible in the active input field or window title (`FieldContextTerms`).
    public let fieldTerms: [String]
    /// Category of the focused application.
    public let appCategory: ContextAppCategory
    /// Recently confirmed terms from the user's dictation history.
    public let recentTerms: [String]
    /// Whether the built-in AI & developer term pack (`DevTermPack`) participates in resolution.
    public let useBuiltInPack: Bool
    /// The person writes "еще" and not "ещё" (`WritingHabits`).
    public let leavesYoOut: Bool
    /// The person writes "Вы" in the middle of a sentence (`WritingHabits`).
    public let writesYouLarge: Bool
    /// The person's own names, found by `OwnNames`. They only bring a name in
    /// Russian letters to its Latin spelling.
    public let ownNames: [String]

    public static let empty = DictationContext()

    public init(
        fieldTerms: [String] = [],
        appCategory: ContextAppCategory = .general,
        recentTerms: [String] = [],
        useBuiltInPack: Bool = false,
        leavesYoOut: Bool = false,
        writesYouLarge: Bool = false,
        ownNames: [String] = []
    ) {
        self.fieldTerms = fieldTerms
        self.appCategory = appCategory
        self.recentTerms = recentTerms
        self.useBuiltInPack = useBuiltInPack
        self.leavesYoOut = leavesYoOut
        self.writesYouLarge = writesYouLarge
        self.ownNames = ownNames
    }

    var isActive: Bool {
        useBuiltInPack || !fieldTerms.isEmpty || !recentTerms.isEmpty || appCategory != .general
    }
}

/// A recognized word with its time boundaries in milliseconds within the clip.
public struct TimedWordSpan: Sendable, Equatable {
    public let text: String
    public let startMs: Int64
    public let endMs: Int64

    public init(text: String, startMs: Int64, endMs: Int64) {
        self.text = text
        self.startMs = startMs
        self.endMs = endMs
    }
}

/// Scores a text hypothesis against cached acoustic encoder frames covering
/// `[startMs, endMs]`, returning length-normalized acoustic log-likelihood per
/// encoder frame (`<= 0`, higher is better), or `nil` when acoustic scoring is
/// unavailable.
public typealias AcousticSpanScorer = @Sendable (_ text: String, _ startMs: Int64, _ endMs: Int64) -> Float?

/// Calibrated thresholds and latency cap for acoustic span verification.
public struct AcousticVerificationConfig: Sendable, Equatable {
    /// Maximum number of acoustic span candidate checks per take so added
    /// decode latency stays bounded well under 5 ms at p95.
    public static let defaultMaxChecksPerTake = 8
    /// Calibrated acoustic log-likelihood margin per encoder frame for
    /// same-script replacements (`candScore >= heardScore - margin`).
    public static let defaultSameScriptMargin: Float = 2.8
    /// Calibrated margin per encoder frame for cross-script (Cyrillic -> Latin)
    /// replacements, which carry a predictor script-switch cost.
    public static let defaultCrossScriptMargin: Float = 5.0

    public static let `default` = AcousticVerificationConfig()

    public let maxChecksPerTake: Int
    public let sameScriptMargin: Float
    public let crossScriptMargin: Float

    public init(
        maxChecksPerTake: Int = defaultMaxChecksPerTake,
        sameScriptMargin: Float = defaultSameScriptMargin,
        crossScriptMargin: Float = defaultCrossScriptMargin
    ) {
        self.maxChecksPerTake = maxChecksPerTake
        self.sameScriptMargin = sameScriptMargin
        self.crossScriptMargin = crossScriptMargin
    }
}

/// Per-take acoustic span verifier shared across name-replacement stages.
final class AcousticVerifier {
    private struct TimedToken {
        let lower: String
        let startMs: Int64
        let endMs: Int64
    }

    private struct CacheKey: Hashable {
        let text: String
        let startMs: Int64
        let endMs: Int64
    }

    private let scorer: AcousticSpanScorer?
    private let lostSound: Bool
    private let tokens: [TimedToken]
    private let config: AcousticVerificationConfig
    private var checksUsed = 0
    private var heardCache: [CacheKey: Float?] = [:]

    init(
        timedWords: [TimedWordSpan],
        scorer: AcousticSpanScorer?,
        config: AcousticVerificationConfig = .default
    ) {
        self.scorer = scorer
        lostSound = !timedWords.isEmpty && scorer == nil
        self.config = config
        if scorer != nil {
            var flat: [TimedToken] = []
            for word in timedWords {
                let chars = Array(word.text)
                for range in ContextTermResolver.wordRanges(in: chars) {
                    flat.append(TimedToken(
                        lower: String(chars[range]).lowercased(),
                        startMs: word.startMs,
                        endMs: word.endMs
                    ))
                }
            }
            self.tokens = flat
        } else {
            self.tokens = []
        }
    }

    private func locateSpan(heardWords: [String], approxIndex: Int) -> (Int64, Int64)? {
        let size = heardWords.count
        guard size > 0, size <= tokens.count else { return nil }
        var bestDist = Int.max
        var bestSpan: (Int64, Int64)?
        for start in 0...(tokens.count - size) {
            var matched = true
            for offset in 0..<size {
                if tokens[start + offset].lower != heardWords[offset] {
                    matched = false
                    break
                }
            }
            guard matched else { continue }
            let dist = abs(start - approxIndex)
            if dist < bestDist {
                bestDist = dist
                bestSpan = (tokens[start].startMs, tokens[start + size - 1].endMs)
            }
        }
        return bestSpan
    }

    /// A displaced take cannot support a new spelling. Text-only processing
    /// and a missing score for an individual span retain their usual fallback.
    func accepts(
        raw: String,
        candidate: String,
        heardWords: [String],
        approxIndex: Int
    ) -> Bool {
        // Pure capitalization changes on identical letters ("cursor" -> "Cursor",
        // "codex" -> "Codex") carry no acoustic distinction; the context gate and
        // short-name safety rule decide capitalization directly.
        if raw.lowercased() == candidate.lowercased() {
            return true
        }
        guard let scorer, !tokens.isEmpty else { return !lostSound }
        guard let (startMs, endMs) = locateSpan(heardWords: heardWords, approxIndex: approxIndex) else {
            return true
        }
        guard checksUsed < config.maxChecksPerTake else { return false }
        checksUsed += 1

        let key = CacheKey(text: raw, startMs: startMs, endMs: endMs)
        let heardScore: Float?
        if let cached = heardCache[key] {
            heardScore = cached
        } else {
            let computed = scorer(raw, startMs, endMs)
            heardCache[key] = computed
            heardScore = computed
        }
        guard let heardScore else { return true }
        guard let candScore = scorer(candidate, startMs, endMs) else { return true }
        let margin = raw.allSatisfy(\.isASCII) ? config.sameScriptMargin : config.crossScriptMargin
        return candScore >= heardScore - margin
    }
}

/// Stage 4.6: context-gated built-in pack + English phonetic candidate retrieval.
///
/// Rewrites colliding real-word sound-alikes (`Queen -> Qwen`, `codecs -> Codex`,
/// `cloud code -> Claude Code`, `product hand -> Product Hunt`, `test flight -> TestFlight`,
/// `cursor -> Cursor`, `rust -> Rust`, `swift -> Swift`, Russian `питон -> Python`)
/// only when ranked evidence supports the technical reading:
///
/// 1. Active field / screen terms (`+5`)
/// 2. Recently confirmed terms (`+3`)
/// 3. Pack / user-dictionary co-occurrence within ±12 words (`+3` same cluster/user, `+2` other)
/// 4. Per-term specific keywords within ±12 words (`+2` each, cap `+6`)
/// 5. Topic cluster keywords within ±12 words (`+1` each, cap `+2`)
/// 6. Matching active app category (`+1`)
/// 7. Non-initial recognizer capital on multi-word squeezed names (`+2`)
///
/// Ordinary sentences with no technical evidence stay untouched.
enum ContextTermResolver {
    private static let maximumWindow = 3
    private static let minimumPart = 3
    private static let reach = 12

    private struct Candidate {
        let written: String
        let cluster: String
        let colliding: Bool
        let curated: Bool
        let inflectsRu: Bool
        let keywords: Set<String>
        let fromUserDictionary: Bool
    }

    /// Short-name safety rule: single-word names of 3 or 4 letters without
    /// mixed case (`iOS`, `macOS`, `gRPC`, `OpenAI`) or digits (`GPT4`, `Q4`)
    /// require a second sign (screen/field context, app category, or nearby
    /// lexical context) before replacing.
    static func requiresSecondSignForShortName(_ written: String) -> Bool {
        if written.contains(" ") { return false }
        if written.contains(where: isDigit) { return false }
        if hasInternalUpper(written) && written.contains(where: { $0.isASCII && $0.isLowercase }) {
            return false
        }
        let letters = written.filter(\.isLetter).count
        return letters >= 3 && letters <= 4
    }

    private struct Overlay {
        var byExactEn: [String: Candidate] = [:]
        var bySqueezed: [String: Candidate] = [:]
        var byEnPhonetic: [String: [Candidate]] = [:]
        var anchorLower: [String: String] = [:]
        var capitalizedAnchor: [String: String] = [:]
        var fieldLower: Set<String> = []
        var fieldSqueezed: Set<String> = []
        var recentLower: Set<String> = []
        var recentSqueezed: Set<String> = []
    }

    static func apply(
        _ replacements: [DictionaryReplacement],
        to text: String,
        protecting spans: [ProtectedSpan],
        context: DictationContext,
        pack: DevTermPack = .shared,
        verifier: AcousticVerifier? = nil
    ) -> String {
        guard !text.isEmpty, context.isActive else { return text }

        let overlay = buildOverlay(replacements: replacements, context: context, pack: pack)
        let characters = Array(text)
        let protected = spans.map(\.range).filter { $0.lowerBound >= 0 && $0.upperBound <= characters.count }
        let words = wordRanges(in: characters)
        guard !words.isEmpty else { return text }
        let open = words.map { word in !protected.contains { $0.overlaps(word) } }

        var result = ""
        var cursor = 0
        var start = 0

        while start < words.count {
            var matched = false
            var size = min(maximumWindow, words.count - start)

            while size >= 1 {
                if let written = resolveWindow(
                    start: start,
                    size: size,
                    words: words,
                    open: open,
                    in: characters,
                    context: context,
                    overlay: overlay,
                    pack: pack,
                    verifier: verifier
                ) {
                    result.append(contentsOf: characters[cursor..<words[start].lowerBound])
                    result.append(written)
                    cursor = words[start + size - 1].upperBound
                    start += size
                    matched = true
                    break
                }
                size -= 1
            }

            if !matched { start += 1 }
        }

        result.append(contentsOf: characters[cursor...])
        return result
    }

    // MARK: - Overlay construction

    private static func buildOverlay(
        replacements: [DictionaryReplacement],
        context: DictationContext,
        pack: DevTermPack
    ) -> Overlay {
        var overlay = Overlay()

        for term in context.fieldTerms {
            let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            overlay.fieldLower.insert(trimmed.lowercased())
            let sq = EnglishPhonetic.compacted(trimmed)
            if !sq.isEmpty { overlay.fieldSqueezed.insert(sq) }
        }
        for term in context.recentTerms {
            let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            overlay.recentLower.insert(trimmed.lowercased())
            let sq = EnglishPhonetic.compacted(trimmed)
            if !sq.isEmpty { overlay.recentSqueezed.insert(sq) }
        }

        var seenWritten: Set<String> = []
        var ambiguousSqueezed: Set<String> = []

        func addNamedTerm(_ written: String, fromUser: Bool) {
            let trimmed = written.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let low = trimmed.lowercased()

            let packEntry: TermPackEntry? = pack.byWrittenLower[low].map { pack.entries[$0] }
            let isColliding = packEntry?.colliding ?? pack.commonWords.contains(low)
            let cluster = packEntry?.cluster ?? "user"
            let keywords = Set(packEntry?.keywords ?? [])

            if !isColliding && !pack.commonWords.contains(low) {
                overlay.anchorLower[low] = cluster
            }
            if trimmed.contains(where: { $0.isASCII && $0.isUppercase }) {
                overlay.capitalizedAnchor[trimmed] = cluster
            }

            guard seenWritten.insert(trimmed).inserted else { return }
            let cand = Candidate(
                written: trimmed,
                cluster: cluster,
                colliding: isColliding,
                curated: true,
                inflectsRu: packEntry?.inflectsRu ?? true,
                keywords: keywords,
                fromUserDictionary: fromUser
            )

            if overlay.byExactEn[low] == nil {
                overlay.byExactEn[low] = cand
            }
            if let packEntry {
                for alias in packEntry.enSpoken where overlay.byExactEn[alias] == nil {
                    overlay.byExactEn[alias] = cand
                }
            }

            if DevTermPack.isSqueezableName(trimmed) {
                let sq = EnglishPhonetic.compacted(trimmed)
                if !sq.isEmpty {
                    if let existing = overlay.bySqueezed[sq], existing.written != trimmed {
                        ambiguousSqueezed.insert(sq)
                    } else {
                        overlay.bySqueezed[sq] = cand
                    }
                }
                let pk = EnglishPhonetic.key(of: trimmed)
                if pk.count >= 3, sq.count >= 4 {
                    overlay.byEnPhonetic[pk, default: []].append(cand)
                }
            }
        }

        // "the it" → "the IT" was weighed by the words around it in the exact
        // pass. As a name here it would be written where that said no.
        for replacement in replacements where replacement.allowsPhoneticMatching && !replacement.needsWordContext {
            addNamedTerm(replacement.written, fromUser: true)
        }
        for term in context.fieldTerms {
            addNamedTerm(term, fromUser: false)
        }
        for term in context.recentTerms {
            addNamedTerm(term, fromUser: false)
        }

        for sq in ambiguousSqueezed {
            overlay.bySqueezed.removeValue(forKey: sq)
        }
        return overlay
    }

    // MARK: - Window resolution

    private static func resolveWindow(
        start: Int,
        size: Int,
        words: [Range<Int>],
        open: [Bool],
        in characters: [Character],
        context: DictationContext,
        overlay: Overlay,
        pack: DevTermPack,
        verifier: AcousticVerifier?
    ) -> String? {
        let window = words[start..<(start + size)]
        guard open[start..<(start + size)].allSatisfy({ $0 }) else { return nil }
        guard standTogether(window, in: characters) else { return nil }

        let slice = characters[words[start].lowerBound..<words[start + size - 1].upperBound]
        guard !slice.isEmpty else { return nil }

        let raw = String(slice)
        if slice.allSatisfy(\.isASCII) {
            return resolveASCII(
                raw: raw,
                slice: slice,
                start: start,
                size: size,
                words: words,
                in: characters,
                context: context,
                overlay: overlay,
                pack: pack,
                verifier: verifier
            )
        }
        if context.useBuiltInPack && isCyrillicWindow(slice) {
            return resolveCyrillic(
                raw: raw,
                start: start,
                size: size,
                words: words,
                in: characters,
                context: context,
                overlay: overlay,
                pack: pack,
                verifier: verifier
            )
        }
        return nil
    }

    private static func heardWindowTokens(
        start: Int,
        size: Int,
        words: [Range<Int>],
        in characters: [Character]
    ) -> [String] {
        words[start..<(start + size)].map { String(characters[$0]).lowercased() }
    }

    private static func candidate(from packIndex: Int, pack: DevTermPack) -> Candidate {
        let e = pack.entries[packIndex]
        return Candidate(
            written: e.written,
            cluster: e.cluster,
            colliding: e.colliding,
            curated: e.boostEligible || !e.keywords.isEmpty,
            inflectsRu: e.inflectsRu,
            keywords: Set(e.keywords),
            fromUserDictionary: false
        )
    }

    private static func resolveCyrillic(
        raw: String,
        start: Int,
        size: Int,
        words: [Range<Int>],
        in characters: [Character],
        context: DictationContext,
        overlay: Overlay,
        pack: DevTermPack,
        verifier: AcousticVerifier?
    ) -> String? {
        let rawLower = raw.lowercased()
        let isCommon = pack.commonWords.contains(rawLower)

        var matchedEntryIndex: Int?
        var exactHit = false

        if let idx = pack.byExactRu[rawLower] {
            matchedEntryIndex = idx
            exactHit = true
        } else {
            let parts = words[start..<(start + size)].map {
                String(characters[$0]).filter { $0 != " " && $0 != "-" }.lowercased()
            }
            if parts.allSatisfy({ !$0.isEmpty && isCyrillicWord($0) }),
               let tail = parts.last {
                let head = parts.dropLast().joined()
                let whole = head + tail
                if whole.count >= PhoneticMatching.minimumLetters,
                   let idx = pack.byRuPhonetic[PhoneticKey.of(whole)] {
                    matchedEntryIndex = idx
                } else {
                    for stem in ruStems(of: tail) {
                        let cand = head + stem
                        guard cand.count >= PhoneticMatching.minimumLetters else { continue }
                        if let idx = pack.byRuPhoneticInflected[PhoneticKey.of(cand)] {
                            matchedEntryIndex = idx
                            break
                        }
                    }
                }
            }
        }

        guard let idx = matchedEntryIndex else { return nil }
        let cand = candidate(from: idx, pack: pack)
        guard cand.written != raw else { return nil }

        let compacted = rawLower.filter { $0 != " " && $0 != "-" }
        let collidingWord = cand.colliding || isCommon || (size == 1 && pack.commonWords.contains(compacted))
        var threshold: Int
        if !collidingWord {
            threshold = 0
        } else if isCommon || (size == 1 && pack.commonWords.contains(compacted)) {
            threshold = 3
        } else {
            threshold = exactHit ? 2 : 3
        }
        if !cand.curated {
            threshold = max(threshold, 2)
        }
        if requiresSecondSignForShortName(cand.written) {
            threshold = max(threshold, 1)
        }

        if threshold > 0 {
            let score = evidenceScore(
                for: cand,
                start: start,
                size: size,
                words: words,
                in: characters,
                context: context,
                overlay: overlay,
                pack: pack,
                allowCapitalBonus: false
            )
            guard score >= threshold else { return nil }
        }
        let heardTokens = heardWindowTokens(start: start, size: size, words: words, in: characters)
        guard verifier?.accepts(raw: raw, candidate: cand.written, heardWords: heardTokens, approxIndex: start) ?? true else {
            return nil
        }
        return cand.written
    }

    private static func resolveASCII(
        raw: String,
        slice: ArraySlice<Character>,
        start: Int,
        size: Int,
        words: [Range<Int>],
        in characters: [Character],
        context: DictationContext,
        overlay: Overlay,
        pack: DevTermPack,
        verifier: AcousticVerifier?
    ) -> String? {
        guard !slice.allSatisfy(isDigit) else { return nil }
        let rawLower = raw.lowercased()
        let rawCompacted = EnglishPhonetic.compacted(raw)
        let isCommon = pack.commonWords.contains(rawLower)

        // 1. Exact English written form or explicit spoken alias.
        let exactCandidate: Candidate? = overlay.byExactEn[rawLower]
            ?? (context.useBuiltInPack ? pack.byExactEn[rawLower].map { candidate(from: $0, pack: pack) } : nil)

        if let cand = exactCandidate {
            guard raw != cand.written else { return nil }
            let isCaseOnly = (rawLower == cand.written.lowercased())
            // Package names are small in code. In prose the capitals the
            // recognizer wrote stay: "HTTPS", "Prisma".
            if rawLower == cand.written, context.appCategory == .general, overlay.byExactEn[rawLower] == nil {
                return nil
            }
            let isSqueezedSame = (rawCompacted == EnglishPhonetic.compacted(cand.written))

            var threshold: Int
            if isCaseOnly {
                if rawLower.count <= 2 {
                    threshold = 2
                } else if !cand.colliding && !isCommon {
                    threshold = 0
                } else {
                    threshold = 2
                }
            } else {
                // Explicit spoken alias.
                if !isCommon {
                    threshold = 0
                } else if isSqueezedSame {
                    threshold = 2
                } else {
                    threshold = 3
                }
            }
            if requiresSecondSignForShortName(cand.written) {
                threshold = max(threshold, 1)
            }

            let passed: Bool
            if threshold == 0 {
                passed = true
            } else {
                let score = evidenceScore(
                    for: cand,
                    start: start,
                    size: size,
                    words: words,
                    in: characters,
                    context: context,
                    overlay: overlay,
                    pack: pack,
                    allowCapitalBonus: isSqueezedSame && size > 1
                )
                passed = score >= threshold
            }
            if passed {
                let heardTokens = heardWindowTokens(start: start, size: size, words: words, in: characters)
                if verifier?.accepts(raw: raw, candidate: cand.written, heardWords: heardTokens, approxIndex: start) ?? true {
                    return cand.written
                }
                return nil
            }
            // If an explicit exact/alias match was rejected by the gate, do not fall through
            // to phonetic guessing for the same ordinary phrase.
            if isCommon { return nil }
        }

        // 2. Squeezed spelling match ("swift ui" -> "SwiftUI", "type script" -> "TypeScript").
        if !rawCompacted.isEmpty {
            let squeezedCandidate: Candidate? = overlay.bySqueezed[rawCompacted]
                ?? (context.useBuiltInPack ? pack.bySqueezed[rawCompacted].map { candidate(from: $0, pack: pack) } : nil)

            if let cand = squeezedCandidate,
               rawLower != cand.written.lowercased() {
                var shapeOK = true
                if size == 1 {
                    if cand.written.contains(" ") && !raw.contains("-") { shapeOK = false }
                } else {
                    for word in words[start..<(start + size)] {
                        let part = characters[word]
                        if part.count < minimumPart && !part.allSatisfy(isDigit) {
                            shapeOK = false
                            break
                        }
                    }
                }
                if shapeOK {
                    var threshold = (size == 1 && !isCommon && !cand.colliding) ? 0 : 2
                    if requiresSecondSignForShortName(cand.written) {
                        threshold = max(threshold, 1)
                    }
                    let passed: Bool
                    if threshold == 0 {
                        passed = true
                    } else {
                        let score = evidenceScore(
                            for: cand,
                            start: start,
                            size: size,
                            words: words,
                            in: characters,
                            context: context,
                            overlay: overlay,
                            pack: pack,
                            allowCapitalBonus: size > 1
                        )
                        passed = score >= threshold
                    }
                    if passed {
                        let heardTokens = heardWindowTokens(start: start, size: size, words: words, in: characters)
                        if verifier?.accepts(raw: raw, candidate: cand.written, heardWords: heardTokens, approxIndex: start) ?? true {
                            return cand.written
                        }
                        return nil
                    }
                }
            }
        }

        // 3. English phonetic candidate retrieval (context-gated).
        guard size <= 2, rawCompacted.count >= 4 else { return nil }
        for (offset, word) in words[start..<(start + size)].enumerated() {
            let part = characters[word]
            let digitTail = (size == 2 && offset == 1 && part.allSatisfy(isDigit))
            if part.count < minimumPart && !digitTail { return nil }
        }

        // A word that English knows is what was said: "open" is no OpenAI, "course"
        // no CORS. Who means the name teaches Ramble how it is heard.
        if size == 1, EnglishWords.common.contains(rawLower) { return nil }

        let pk = EnglishPhonetic.key(of: raw)
        guard pk.count >= 3 else { return nil }

        var pool: [Candidate] = []
        var seenWritten: Set<String> = []
        if let userCands = overlay.byEnPhonetic[pk] {
            for c in userCands where seenWritten.insert(c.written).inserted {
                pool.append(c)
            }
        }
        if context.useBuiltInPack, let packIndices = pack.byEnPhonetic[pk] {
            for idx in packIndices {
                let c = candidate(from: idx, pack: pack)
                if seenWritten.insert(c.written).inserted {
                    pool.append(c)
                }
            }
        }
        guard !pool.isEmpty else { return nil }

        var bestWritten: String?
        var bestScore = -1
        var bestNegDist = Int.min
        var tied = false

        for cand in pool {
            if cand.written.lowercased() == rawLower { continue }
            if size == 1 && cand.written.contains(" ") && !raw.contains("-") { continue }
            if size == 2 && !cand.written.contains(" ") && !hasInternalUpper(cand.written) { continue }

            let candCompacted = EnglishPhonetic.compacted(cand.written)
            let dist = EnglishPhonetic.editDistance(rawCompacted, candCompacted)
            let maxDist = min(3, max(2, candCompacted.count / 3))
            guard dist >= 1 && dist <= maxDist else { continue }

            let grounded = cand.fromUserDictionary
                || isInSet(cand.written, lowerSet: overlay.fieldLower, squeezedSet: overlay.fieldSqueezed)
                || isInSet(cand.written, lowerSet: overlay.recentLower, squeezedSet: overlay.recentSqueezed)

            var threshold: Int
            if isCommon {
                // Never rewrite an ordinary English word via phonetic drift unless the
                // target term is explicitly grounded in user dictionary, field, or recent history.
                guard grounded else { continue }
                threshold = 4
            } else {
                threshold = (dist == 1) ? 2 : 3
            }
            if requiresSecondSignForShortName(cand.written) {
                threshold = max(threshold, 1)
            }

            let score = evidenceScore(
                for: cand,
                start: start,
                size: size,
                words: words,
                in: characters,
                context: context,
                overlay: overlay,
                pack: pack,
                allowCapitalBonus: false
            )
            guard score >= threshold else { continue }

            let negDist = -dist
            if score > bestScore || (score == bestScore && negDist > bestNegDist) {
                bestWritten = cand.written
                bestScore = score
                bestNegDist = negDist
                tied = false
            } else if score == bestScore && negDist == bestNegDist {
                tied = true
            }
        }

        guard !tied, let written = bestWritten else { return nil }
        let heardTokens = heardWindowTokens(start: start, size: size, words: words, in: characters)
        guard verifier?.accepts(raw: raw, candidate: written, heardWords: heardTokens, approxIndex: start) ?? true else {
            return nil
        }
        return written
    }

    // MARK: - Ranked context gate

    private static func evidenceScore(
        for cand: Candidate,
        start: Int,
        size: Int,
        words: [Range<Int>],
        in characters: [Character],
        context: DictationContext,
        overlay: Overlay,
        pack: DevTermPack,
        allowCapitalBonus: Bool
    ) -> Int {
        var score = 0

        // 1. Active field / screen term (+5)
        if isInSet(cand.written, lowerSet: overlay.fieldLower, squeezedSet: overlay.fieldSqueezed) {
            score += 5
        }
        // 2. Recent user history (+3)
        if isInSet(cand.written, lowerSet: overlay.recentLower, squeezedSet: overlay.recentSqueezed) {
            score += 3
        }
        // 3. Matching active app category (+1)
        if appMatchesCluster(context.appCategory, cluster: cand.cluster) {
            score += 1
        }
        // 4. Non-initial recognizer capital on multi-word squeezed names (+2)
        if allowCapitalBonus && size > 1 {
            let hasCap = words[(start + 1)..<(start + size)].contains {
                characters[$0.lowerBound].isASCII && characters[$0.lowerBound].isUppercase
            }
            if hasCap { score += 2 }
        }

        // 5. Nearby evidence within ±12 words
        let before = max(0, start - reach)..<start
        let after = (start + size)..<min(words.count, start + size + reach)
        let selfLower = cand.written.lowercased()
        let clusterKws = pack.clusterKeywords[cand.cluster]

        var anchorScore = 0
        var keywordScore = 0
        var clusterScore = 0
        var seenAnchors: Set<String> = []
        var seenKeywords: Set<String> = []
        var seenClusterKws: Set<String> = []

        for side in [before, after] {
            for pos in side {
                let rawWord = String(characters[words[pos]])
                let lowWord = rawWord.lowercased()

                if lowWord != selfLower {
                    if cand.keywords.contains(lowWord), seenKeywords.insert(lowWord).inserted {
                        keywordScore = min(6, keywordScore + 2)
                    }
                    if let clusterKws, clusterKws.contains(lowWord), seenClusterKws.insert(lowWord).inserted {
                        clusterScore = min(2, clusterScore + 1)
                    }
                }

                // 1-word and 2-word co-occurrence anchors from overlay & pack.
                var phraseRaw = rawWord
                var phraseLow = lowWord
                let maxEnd = min(side.upperBound, pos + 2)
                for last in pos..<maxEnd {
                    if last > pos {
                        guard standTogether(words[(last - 1)...last], in: characters) else { break }
                        let nextRaw = String(characters[words[last]])
                        phraseRaw += " " + nextRaw
                        phraseLow += " " + nextRaw.lowercased()
                    }
                    if phraseLow == selfLower { continue }

                    if let anchorCluster = lookupAnchor(
                        raw: phraseRaw,
                        lower: phraseLow,
                        overlay: overlay,
                        pack: pack,
                        useBuiltInPack: context.useBuiltInPack
                    ), seenAnchors.insert(phraseLow).inserted {
                        let pts = (anchorCluster == cand.cluster || anchorCluster == "user") ? 3 : 2
                        anchorScore = min(6, anchorScore + pts)
                    }
                }
            }
        }

        score += anchorScore + keywordScore + clusterScore
        return score
    }

    private static func lookupAnchor(
        raw: String,
        lower: String,
        overlay: Overlay,
        pack: DevTermPack,
        useBuiltInPack: Bool
    ) -> String? {
        if let c = overlay.anchorLower[lower] { return c }
        if let c = overlay.capitalizedAnchor[raw] { return c }
        if useBuiltInPack {
            if let c = pack.anchorLower[lower] { return c }
            if let c = pack.capitalizedAnchor[raw] { return c }
        }
        return nil
    }

    private static func appMatchesCluster(_ app: ContextAppCategory, cluster: String) -> Bool {
        switch app {
        case .general:
            return false
        case .codeEditor, .terminal:
            return cluster == "dev" || cluster == "lang" || cluster == "web"
                || cluster == "cloud" || cluster == "data" || cluster == "ai" || cluster == "user"
        case .aiChat:
            return cluster == "ai" || cluster == "dev" || cluster == "audio"
                || cluster == "lang" || cluster == "data" || cluster == "user"
        }
    }

    private static func isInSet(_ written: String, lowerSet: Set<String>, squeezedSet: Set<String>) -> Bool {
        if lowerSet.contains(written.lowercased()) { return true }
        let sq = EnglishPhonetic.compacted(written)
        return !sq.isEmpty && squeezedSet.contains(sq)
    }

    private static func hasInternalUpper(_ text: String) -> Bool {
        var sawFirst = false
        for ch in text {
            if !sawFirst {
                sawFirst = true
                continue
            }
            if ch.isASCII && ch.isUppercase { return true }
        }
        return false
    }

    // MARK: - Tokenization & helpers

    private static func isDigit(_ ch: Character) -> Bool {
        ch >= "0" && ch <= "9"
    }

    private static func isWordCharacter(_ ch: Character) -> Bool {
        ch.isLetter || ch.isNumber
    }

    static func wordRanges(in characters: [Character]) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        var index = 0
        while index < characters.count {
            guard isWordCharacter(characters[index]) else {
                index += 1
                continue
            }
            var end = index
            while true {
                while end < characters.count, isWordCharacter(characters[end]) { end += 1 }
                guard end + 1 < characters.count,
                      (characters[end] == "-" || characters[end] == "."),
                      isWordCharacter(characters[end + 1]) else { break }
                end += 1
            }
            ranges.append(index..<end)
            index = end
        }
        return ranges
    }

    private static func standTogether(_ window: ArraySlice<Range<Int>>, in characters: [Character]) -> Bool {
        for (left, right) in zip(window, window.dropFirst()) {
            let gap = characters[left.upperBound..<right.lowerBound]
            guard !gap.isEmpty, gap.allSatisfy({ $0 == " " }) else { return false }
        }
        return true
    }

    private static func isCyrillicScalar(_ value: UInt32) -> Bool {
        (0x0400...0x04FF).contains(value)
    }

    private static func isCyrillicWord(_ word: String) -> Bool {
        !word.isEmpty && word.unicodeScalars.allSatisfy { isCyrillicScalar($0.value) }
    }

    private static func isCyrillicWindow(_ slice: ArraySlice<Character>) -> Bool {
        var hasCyrillic = false
        for ch in slice {
            if ch == " " || ch == "-" { continue }
            if ch.unicodeScalars.allSatisfy({ isCyrillicScalar($0.value) }) {
                hasCyrillic = true
            } else {
                return false
            }
        }
        return hasCyrillic
    }

    private static let ruInflectionEndings = [
        "\u{0430}\u{043C}\u{0438}", "\u{044F}\u{043C}\u{0438}",
        "\u{043E}\u{0439}", "\u{0435}\u{0439}", "\u{043E}\u{043C}", "\u{0435}\u{043C}",
        "\u{043E}\u{0432}", "\u{0435}\u{0432}", "\u{0430}\u{043C}", "\u{044F}\u{043C}",
        "\u{0430}\u{0445}", "\u{044F}\u{0445}",
        "\u{0430}", "\u{0435}", "\u{0438}", "\u{044B}", "\u{0443}", "\u{044E}", "\u{044F}",
    ]

    private static func ruStems(of word: String) -> [String] {
        var found: [String] = []
        for ending in ruInflectionEndings where word.hasSuffix(ending) {
            let stem = String(word.dropLast(ending.count))
            guard stem.count >= 3 else { continue }
            found.append(stem)
            found.append(stem + "\u{0439}")
        }
        return found
    }
}
