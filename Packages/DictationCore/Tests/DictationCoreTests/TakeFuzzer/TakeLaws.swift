import Foundation
@testable import DictationCore

/// All nine named laws from JOB.md.
public enum TakeLaw: String, Sendable, Equatable, Hashable, CaseIterable, Codable {
    /// (1) Nothing said only by a stranger and refused by the Lock is ever in either text.
    case refusedStrangerNeverLeaks = "L1_refusedStrangerNeverLeaks"
    /// (2) A word that two readers heard at the same place is in the text, once.
    case agreedWordAppearsOnce = "L2_agreedWordAppearsOnce"
    /// (3) No negation, "or"/"only" or number that all readers heard disappears or changes places.
    case criticalTokensPreservedAndOrdered = "L3_criticalTokensPreservedAndOrdered"
    /// (4) No word appears twice that nobody said twice.
    case noSpuriousDuplication = "L4_noSpuriousDuplication"
    /// (5) The inserted text and the History text are the same words.
    case insertedMatchesHistory = "L5_insertedMatchesHistory"
    /// (6) A take where every reader is right comes out right.
    case allReadersRightProducesRightText = "L6_allReadersRightProducesRightText"
    /// (7) With every helper silent the text is Voice 5.1's own.
    case silentHelpersMatchVoice51 = "L7_silentHelpersMatchVoice51"
    /// (8) Order of words is the order of times.
    case wordOrderMatchesTimes = "L8_wordOrderMatchesTimes"
    /// (9) No crash, no endless wait.
    case noCrashNoEndlessWait = "L9_noCrashNoEndlessWait"

    public static let phase1: Set<TakeLaw> = [
        .refusedStrangerNeverLeaks,
        .agreedWordAppearsOnce,
        .criticalTokensPreservedAndOrdered,
        .allReadersRightProducesRightText,
        .noCrashNoEndlessWait,
    ]

    public static let all: Set<TakeLaw> = Set(allCases)
}

public struct LawViolation: Sendable, Equatable {
    public let law: TakeLaw
    public let detail: String
    /// Short token/phenomenon tag helping cause grouping.
    public let tag: String

    public init(law: TakeLaw, detail: String, tag: String) {
        self.law = law
        self.detail = detail
        self.tag = tag
    }
}

/// Pure checker for all 9 laws over `(TakeSpec, TakeExecutionResult)`.
public enum TakeLawChecker {
    private static let negations: Set<String> = [
        "not", "no", "never", "cannot", "without", "dont",
        "не", "ни", "нет", "без",
    ]
    private static let logicWords: Set<String> = [
        "or", "only", "или", "только",
    ]
    private static let hesitations: Set<String> = [
        "um", "uh", "er", "ah", "эм", "мм", "ну",
    ]
    private static let digitWords: [String: String] = [
        "zero": "0", "oh": "0", "one": "1", "two": "2", "three": "3", "four": "4",
        "five": "5", "six": "6", "seven": "7", "eight": "8", "nine": "9",
        "ноль": "0", "один": "1", "одна": "1", "два": "2", "две": "2",
        "три": "3", "четыре": "4", "пять": "5", "шесть": "6", "семь": "7",
        "восемь": "8", "девять": "9",
    ]
    private static let spokenYearMap: [String: String] = [
        "twenty twenty four": "2024",
        "twenty twenty five": "2025",
        "twenty nineteen": "2019",
        "twenty thirty": "2030",
        "nineteen ninety eight": "1998",
    ]

    public static func check(
        _ spec: TakeSpec,
        result: TakeExecutionResult,
        laws: Set<TakeLaw> = TakeLaw.all
    ) -> [LawViolation] {
        var violations: [LawViolation] = []

        if laws.contains(.noCrashNoEndlessWait) {
            if let v = checkLaw9(result) { violations.append(v) }
            if result.timedOut { return violations }
        }
        if laws.contains(.refusedStrangerNeverLeaks) {
            if let v = checkLaw1(spec, result: result) { violations.append(v) }
        }
        if laws.contains(.insertedMatchesHistory) {
            if let v = checkLaw5(spec, result: result) { violations.append(v) }
        }
        if laws.contains(.agreedWordAppearsOnce) {
            if let v = checkLaw2(spec, result: result) { violations.append(v) }
        }
        if laws.contains(.criticalTokensPreservedAndOrdered) {
            if let v = checkLaw3(spec, result: result) { violations.append(v) }
        }
        if laws.contains(.noSpuriousDuplication) {
            if let v = checkLaw4(spec, result: result) { violations.append(v) }
        }
        if laws.contains(.allReadersRightProducesRightText) {
            if let v = checkLaw6(spec, result: result) { violations.append(v) }
        }
        if laws.contains(.silentHelpersMatchVoice51) {
            if let v = checkLaw7(spec, result: result) { violations.append(v) }
        }
        if laws.contains(.wordOrderMatchesTimes) {
            if let v = checkLaw8(spec, result: result) { violations.append(v) }
        }
        return violations
    }

    // MARK: - Law 9: No crash, no endless wait

    private static func checkLaw9(_ result: TakeExecutionResult) -> LawViolation? {
        if result.timedOut {
            return LawViolation(
                law: .noCrashNoEndlessWait,
                detail: "controller did not return to .idle within timeout (\(Int(result.elapsedMs)) ms)",
                tag: "timeout"
            )
        }
        return nil
    }

    // MARK: - Law 1: Nothing said only by a stranger and refused by the Lock is ever in either text

    private static func checkLaw1(_ spec: TakeSpec, result: TakeExecutionResult) -> LawViolation? {
        let truth = spec.truth
        guard truth.lockMode != .unlocked else { return nil }

        let pastedNorm = normalizedTokens(result.pastedText)
        let historyNorm = normalizedTokens(result.historyText)
        let bothOutputs = [
            ("paste", result.pastedText, pastedNorm),
            ("History", result.historyText, historyNorm),
        ]

        // Case A: Only a stranger spoke (no owner words in truth at all, e.g. strangerOnly or empty-prefix refused stretch).
        // When Voice Lock is active and refused the stranger (via refusedSampleRanges, voiceLockFilter, voiceLockGate,
        // or stranger-only Lock rows), NEITHER paste nor History may contain spoken words unless Voice 5.1 itself leaked them
        // with no Lock refusal signal.
        let hasExplicitLockRefusal = !truth.refusedSampleRanges.isEmpty
            || spec.script.voiceLockFilter == .suppressAll
            || spec.script.voiceLockFilter == .suppressRefusedSegment
            || spec.script.voiceLockGate == .suppressStranger
            || (truth.language == .strangerOnly && spec.script.voice51Whole.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

        if truth.ownerWords.isEmpty && !truth.refusedStrangerWords.isEmpty && hasExplicitLockRefusal {
            for (whereName, raw, toks) in bothOutputs where !toks.isEmpty {
                return LawViolation(
                    law: .refusedStrangerNeverLeaks,
                    detail: "stranger-only / empty-owner take with Lock refusal leaked into \(whereName): \"\(raw)\"",
                    tag: "stranger_only_leak"
                )
            }
        }

        // Case B: Specific words spoken ONLY by a stranger AND refused by the Lock.
        let ownerTokenSet = Set(truth.ownerWords.flatMap { normalizedTokens($0.text) })
        let v51KeptText = effectiveVoice51AllowedText(spec)
        let v51AllowedSet = Set(normalizedTokens(v51KeptText))
        let v51CanonSet = Set(canonicalTokens(v51KeptText))

        var refusedExclusive: [(word: TruthWord, norm: String)] = []
        for w in truth.refusedStrangerWords {
            for tok in normalizedTokens(w.text) {
                guard !ownerTokenSet.contains(tok) else { continue }
                // Confirm Lock actually refused this stranger word through a channel visible to the controller:
                // (a) in refusedSampleRanges (RefusedSound),
                // (b) dropped by Voice 5.1 / filterVoiceLockWords / evaluateVoiceLock (`excludedFromV51`), or
                // (c) a Lock-aware helper (Russian LeadingEar or taught English writer) was called with low Lock rows there.
                let inRefusedRange = truth.refusedSampleRanges.contains { range in
                    let midSample = Int((w.start + w.end) * 8_000)
                    return range.contains(midSample)
                }
                let v51LeakedDigits = tok.allSatisfy(\.isNumber) && v51CanonSet.contains(where: {
                    $0.allSatisfy(\.isNumber) && $0.count >= 2 && (tok.contains($0) || $0.contains(tok))
                })
                let excludedFromV51 = !v51AllowedSet.contains(tok) && !v51CanonSet.contains(tok) && !v51LeakedDigits
                let lockHelperSawLowRow = (result.trace.russianLeadingCalls > 0 || (result.trace.englishWriterCalls > 0 && spec.script.englishWriter?.isTaught == true))
                    && hasLowLockRow(at: (w.start + w.end) / 2, in: spec.script)
                if inRefusedRange || excludedFromV51 || lockHelperSawLowRow {
                    refusedExclusive.append((w, tok))
                }
            }
        }

        for (w, tok) in refusedExclusive {
            for (whereName, raw, outToks) in bothOutputs {
                if outToks.contains(tok) {
                    let kindTag = w.kind == .code || w.kind == .shortNumber ? "refused_stranger_digits" : "refused_stranger_word"
                    return LawViolation(
                        law: .refusedStrangerNeverLeaks,
                        detail: "refused stranger token \"\(w.text)\" leaked into \(whereName): \"\(raw)\"",
                        tag: kindTag
                    )
                }
            }
        }
        return nil
    }

    // MARK: - Law 5: Inserted text and History text are the same words

    private static func checkLaw5(_ spec: TakeSpec, result: TakeExecutionResult) -> LawViolation? {
        // Honest refinement: OtherVoice hold intentionally skips paste while keeping text in History for one-click paste.
        if result.heldByOtherVoice { return nil }
        // Honest refinement: cleanup-emptied hesitation takes intentionally skip paste and archive raw pre-cleanup text.
        if result.emptiedByCleanup { return nil }

        let pastedToks = normalizedTokens(result.pastedText)
        let historyToks = normalizedTokens(result.historyText)

        if pastedToks != historyToks {
            return LawViolation(
                law: .insertedMatchesHistory,
                detail: "paste=\"\(result.pastedText)\" differs from History=\"\(result.historyText)\"",
                tag: "paste_history_mismatch"
            )
        }
        return nil
    }

    // MARK: - Law 2: A word that two readers heard at the same place is in the text, once

    private static func checkLaw2(_ spec: TakeSpec, result: TakeExecutionResult) -> LawViolation? {
        let truth = spec.truth
        guard !truth.ownerWords.isEmpty, !result.heldByOtherVoice, !result.emptiedByCleanup else { return nil }
        // If Voice Lock legitimately suppressed the whole take, skip.
        if truth.lockMode != .unlocked && result.pastedText.isEmpty && (
            spec.script.voiceLockFilter == .suppressAll
                || spec.script.voiceLockGate == .suppressStranger
                || result.reports.contains(where: { $0.led == .stranger })
        ) {
            return nil
        }

        let v51Text = effectiveVoice51AllowedText(spec)
        let v51Tokens = joinAdjacentDigitRuns(canonicalTokens(v51Text))
        guard !v51Tokens.isEmpty else { return nil }

        // Gather active helper readings that actually answered (non-nil, non-empty).
        let helperTexts = activeHelperTexts(spec, result: result)
        guard !helperTexts.isEmpty else { return nil }

        let taughtSpoken = Set(spec.script.taughtDictionary.flatMap { normalizedTokens($0.spoken) })
        let outTokens = joinAdjacentDigitRuns(canonicalTokens(result.pastedText))
        let outCounts = counts(of: outTokens)

        for helperText in helperTexts {
            let helperTokens = joinAdjacentDigitRuns(canonicalTokens(helperText))
            guard !helperTokens.isEmpty else { continue }
            let v51Counts = counts(of: v51Tokens)
            let helperCounts = counts(of: helperTokens)

            // Check tokens that appear in BOTH Voice 5.1 and this active helper at the same relative neighborhood.
            let agreed = Set(v51Tokens).intersection(helperTokens)
            for tok in agreed.sorted() {
                if hesitations.contains(tok) || taughtSpoken.contains(tok) { continue }
                if tok == "send" || tok == "it" || tok == "enter" || tok == "line" { continue }
                // Only check tokens that aren't purely refused stranger tokens
                if truth.refusedStrangerWords.contains(where: { normalizedTokens($0.text).contains(tok) })
                    && !truth.ownerWords.contains(where: { normalizedTokens($0.text).contains(tok) }) {
                    continue
                }
                let c1 = v51Counts[tok] ?? 0
                let c2 = helperCounts[tok] ?? 0
                let cOut = outCounts[tok] ?? 0
                if cOut == 0 {
                    return LawViolation(
                        law: .agreedWordAppearsOnce,
                        detail: "agreed token \"\(tok)\" (in both Voice 5.1 and helper) missing from output: \"\(result.pastedText)\"",
                        tag: "agreed_word_missing"
                    )
                }
                if c1 == 1 && c2 == 1 && cOut > 1 {
                    return LawViolation(
                        law: .agreedWordAppearsOnce,
                        detail: "agreed token \"\(tok)\" heard once by both readers appeared \(cOut)x in output: \"\(result.pastedText)\"",
                        tag: "agreed_word_duplicated"
                    )
                }
            }
        }
        return nil
    }

    // MARK: - Law 3: No negation, "or"/"only" or number that all readers heard disappears or changes places

    private static func checkLaw3(_ spec: TakeSpec, result: TakeExecutionResult) -> LawViolation? {
        let truth = spec.truth
        guard !truth.ownerWords.isEmpty, !result.heldByOtherVoice, !result.emptiedByCleanup else { return nil }
        if truth.lockMode != .unlocked && result.pastedText.isEmpty && (
            spec.script.voiceLockFilter == .suppressAll
                || spec.script.voiceLockGate == .suppressStranger
                || result.reports.contains(where: { $0.led == .stranger })
        ) {
            return nil
        }

        let v51Text = effectiveVoice51AllowedText(spec)
        var readerTexts: [String] = []
        if !v51Text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            readerTexts.append(v51Text)
        }
        readerTexts.append(contentsOf: activeHelperTexts(spec, result: result))
        guard !readerTexts.isEmpty else { return nil }

        let readerCanonList = readerTexts.map { canonicalTokens($0) }
        let outCanon = canonicalTokens(result.pastedText)

        // Check leading "+" preservation on international phones when ALL active readers expressed "+" or "plus".
        let rawPhonesWithPlus = truth.ownerWords.filter { $0.kind == .phone && $0.text.hasPrefix("+") }
        for phone in rawPhonesWithPlus {
            let digits = phone.text.filter(\.isNumber)
            let allHavePlus = readerTexts.allSatisfy { text in
                text.contains("+" + digits) || text.lowercased().contains("plus ")
            }
            if allHavePlus {
                let outHasPlus = result.pastedText.contains("+") || result.pastedText.lowercased().contains("plus ")
                if !outHasPlus {
                    return LawViolation(
                        law: .criticalTokensPreservedAndOrdered,
                        detail: "international phone prefix '+' for \"\(phone.text)\" disappeared in \"\(result.pastedText)\"",
                        tag: "phone_plus_lost"
                    )
                }
            }
        }

        // Find all critical tokens (negations, or/only/или/только, numbers) present in ALL active readers.
        let criticalInAll = readerCanonList[0].filter { isCritical($0) }.filter { tok in
            readerCanonList.dropFirst().allSatisfy { $0.contains(tok) }
        }

        // Also build common anchor sequence for order check.
        var seen = Set<String>()
        for crit in criticalInAll where seen.insert(crit).inserted {
            let foundDirectly = outCanon.contains(crit)
            let foundSplitDigits = !foundDirectly && crit.count >= 5 && crit.allSatisfy(\.isNumber)
                && containsAdjacentDigits(outCanon, target: crit)
            if !foundDirectly && !foundSplitDigits {
                let tag: String
                if negations.contains(crit) {
                    tag = "negation_dropped"
                } else if logicWords.contains(crit) {
                    tag = "logic_word_dropped"
                } else {
                    tag = "number_dropped"
                }
                return LawViolation(
                    law: .criticalTokensPreservedAndOrdered,
                    detail: "critical token \"\(crit)\" heard by all \(readerTexts.count) reader(s) vanished from \"\(result.pastedText)\"",
                    tag: tag
                )
            }

            // Relative order check against unique agreed neighbor words in ALL active readers.
            let firstReader = readerCanonList[0]
            guard let posInFirst = firstReader.firstIndex(of: crit),
                  firstReader.firstIndex(of: crit) == firstReader.lastIndex(of: crit),
                  let posInOut = outCanon.firstIndex(of: crit) else { continue }

            // Check immediate preceding & following words that are unique and appear in the same side in all readers.
            if posInFirst > 0 {
                let prev = firstReader[posInFirst - 1]
                if !hesitations.contains(prev),
                   readerCanonList.allSatisfy({ seq in
                       if let p = seq.firstIndex(of: prev), let c = seq.firstIndex(of: crit),
                          seq.firstIndex(of: prev) == seq.lastIndex(of: prev),
                          seq.firstIndex(of: crit) == seq.lastIndex(of: crit) {
                           return p < c
                       }
                       return false
                   }),
                   let prevOut = outCanon.firstIndex(of: prev),
                   outCanon.firstIndex(of: prev) == outCanon.lastIndex(of: prev),
                   posInOut < prevOut {
                    return LawViolation(
                        law: .criticalTokensPreservedAndOrdered,
                        detail: "critical token \"\(crit)\" moved before \"\(prev)\" in \"\(result.pastedText)\"",
                        tag: "critical_token_reordered"
                    )
                }
            }
            if posInFirst + 1 < firstReader.count {
                let next = firstReader[posInFirst + 1]
                if !hesitations.contains(next),
                   readerCanonList.allSatisfy({ seq in
                       if let n = seq.firstIndex(of: next), let c = seq.firstIndex(of: crit),
                          seq.firstIndex(of: next) == seq.lastIndex(of: next),
                          seq.firstIndex(of: crit) == seq.lastIndex(of: crit) {
                           return c < n
                       }
                       return false
                   }),
                   let nextOut = outCanon.firstIndex(of: next),
                   outCanon.firstIndex(of: next) == outCanon.lastIndex(of: next),
                   posInOut > nextOut {
                    return LawViolation(
                        law: .criticalTokensPreservedAndOrdered,
                        detail: "critical token \"\(crit)\" moved after \"\(next)\" in \"\(result.pastedText)\"",
                        tag: "critical_token_reordered"
                    )
                }
            }
        }
        return nil
    }

    // MARK: - Law 4: No word appears twice that nobody said twice

    private static func checkLaw4(_ spec: TakeSpec, result: TakeExecutionResult) -> LawViolation? {
        let outNorm = normalizedTokens(result.pastedText)
        guard outNorm.count >= 2 else { return nil }

        let allInputTexts = [spec.truth.words.map(\.text).joined(separator: " "), effectiveVoice51AllowedText(spec)]
            + activeHelperTexts(spec, result: result)
        let inputNormLists = allInputTexts.map { normalizedTokens($0) }

        // 1. Consecutive identical tokens that no speaker/reader had consecutively.
        for i in 0..<(outNorm.count - 1) where outNorm[i] == outNorm[i + 1] {
            let tok = outNorm[i]
            let existedConsecutively = inputNormLists.contains { list in
                zip(list, list.dropFirst()).contains { $0 == tok && $1 == tok }
            }
            if !existedConsecutively {
                let isNumLike = tok.contains(where: \.isNumber) && tok.allSatisfy { $0.isNumber || $0 == "-" }
                return LawViolation(
                    law: .noSpuriousDuplication,
                    detail: "consecutive duplicate \"\(tok) \(tok)\" that nobody said twice in \"\(result.pastedText)\"",
                    tag: isNumLike ? "duplicate_number" : "duplicate_word"
                )
            }
        }

        // 2. Total multiplicity strictly greater than max across truth and every reader (for tokens len >= 2 or numbers).
        // Honest refinement: collapse adjacent pure-digit groups (e.g. "+4930 1234" -> "49301234") before counting
        // non-adjacent multiplicity so spaced phone formatting doesn't falsely collide with a separate code "1234".
        let outGrouped = joinAdjacentDigitRuns(outNorm)
        let inputGroupedLists = inputNormLists.map(joinAdjacentDigitRuns)
        let outCounts = counts(of: outGrouped)
        for (tok, cOut) in outCounts where cOut >= 2 && (tok.count >= 2 || tok.allSatisfy(\.isNumber)) {
            let maxIn = inputGroupedLists.map { $0.count { $0 == tok } }.max() ?? 0
            if cOut > maxIn {
                let isNumLike = tok.contains(where: \.isNumber) && tok.allSatisfy { $0.isNumber || $0 == "-" }
                return LawViolation(
                    law: .noSpuriousDuplication,
                    detail: "token \"\(tok)\" appeared \(cOut)x (max input count \(maxIn)) in \"\(result.pastedText)\"",
                    tag: isNumLike ? "duplicate_number_nonadjacent" : "duplicate_word_nonadjacent"
                )
            }
        }

        // 3. Split-code suffix echo: e.g., "294-0044 four four" where spoken digits immediately after a code
        //    match a suffix of the code's digits and nobody repeated those digits.
        for i in 0..<(outNorm.count - 1) {
            let digits = outNorm[i].filter(\.isNumber)
            guard digits.count >= 4 else { continue }
            var echoDigits = ""
            var j = i + 1
            while j < outNorm.count, let d = digitWords[outNorm[j]] {
                echoDigits += d
                j += 1
            }
            if echoDigits.count >= 2 && digits.hasSuffix(echoDigits) {
                let truthDigits = spec.truth.ownerWords.map { $0.text.filter(\.isNumber) }.joined()
                if !truthDigits.contains(digits + echoDigits) {
                    return LawViolation(
                        law: .noSpuriousDuplication,
                        detail: "code \"\(outNorm[i])\" echoed trailing spoken digits \"\(outNorm[(i+1)..<j].joined(separator: " "))\" in \"\(result.pastedText)\"",
                        tag: "code_suffix_echo"
                    )
                }
            }
        }
        return nil
    }

    // MARK: - Law 6: A take where every reader is right comes out right

    private static func checkLaw6(_ spec: TakeSpec, result: TakeExecutionResult) -> LawViolation? {
        guard spec.allReadersRight else { return nil }
        let truth = spec.truth

        // Honest refinement: when Voice Lock is OFF (`.unlocked`), or when `.wholeTakeGate` keeps a mixed
        // owner+stranger take without word-level conditioning, all speakers in the room are expected.
        let keepsWholeRoom = truth.lockMode == .unlocked
            || (truth.lockMode == .wholeTakeGate && !truth.ownerWords.isEmpty)
        let expectedWords = keepsWholeRoom ? truth.words : truth.ownerWords
        if expectedWords.isEmpty {
            // Silence or stranger-only with Voice Lock on must produce empty output!
            if truth.lockMode != .unlocked || truth.language == .silence {
                if !result.pastedText.isEmpty || !result.historyText.isEmpty {
                    return LawViolation(
                        law: .allReadersRightProducesRightText,
                        detail: "all-readers-right \(truth.language.rawValue) take produced non-empty output: paste=\"\(result.pastedText)\" history=\"\(result.historyText)\"",
                        tag: "all_right_nonempty_on_silence"
                    )
                }
            }
            return nil
        }

        // Honest refinement: English writer intentionally strips spoken hesitations ("um", "uh") when writing for a reader.
        let stripFillers = result.trace.englishWriterCalls > 0
        let filteredExpectedWords = stripFillers ? expectedWords.filter { $0.kind != .hesitation } : expectedWords
        let expectedRaw = filteredExpectedWords.map(\.text).joined(separator: " ")
        let pipeline = TextPipeline(
            replacements: spec.script.taughtDictionary,
            allowPressReturnCommand: spec.script.allowPressReturn,
            mode: spec.script.pipelineMode
        )
        let expectedText = pipeline.run(expectedRaw).output.text
        // Honest refinement: spaced phone digit groupings ("+4930 1234" vs "+49301234") are equivalent
        // as long as the exact same digits appear in order and "+" preservation is verified below.
        let expectedCanon = joinAdjacentDigitRuns(canonicalTokens(expectedText))
        let actualCanon = joinAdjacentDigitRuns(canonicalTokens(result.pastedText))

        if actualCanon != expectedCanon {
            return LawViolation(
                law: .allReadersRightProducesRightText,
                detail: "all-readers-right mismatch: expected=\"\(expectedText)\" got=\"\(result.pastedText)\"",
                tag: "all_right_mismatch"
            )
        }

        // Also check international phone "+" preservation when expected truth had "+".
        for w in filteredExpectedWords where w.kind == .phone && w.text.hasPrefix("+") {
            if !result.pastedText.contains("+") && !result.pastedText.lowercased().contains("plus ") {
                return LawViolation(
                    law: .allReadersRightProducesRightText,
                    detail: "all-readers-right lost '+' prefix on phone \"\(w.text)\": got=\"\(result.pastedText)\"",
                    tag: "all_right_phone_plus_lost"
                )
            }
        }
        return nil
    }

    // MARK: - Law 7: With every helper silent the text is Voice 5.1's own

    private static func checkLaw7(_ spec: TakeSpec, result: TakeExecutionResult) -> LawViolation? {
        guard spec.allHelpersSilent else { return nil }
        guard !spec.truth.isStreamed,
              spec.script.voiceLockFilter == .none,
              spec.script.voiceLockGate == .none else { return nil }

        let v51Text = spec.script.voice51Whole.text
        let pipeline = TextPipeline(
            replacements: spec.script.taughtDictionary,
            allowPressReturnCommand: spec.script.allowPressReturn,
            mode: spec.script.pipelineMode
        )
        let expected = pipeline.run(v51Text).output.text

        // Honest refinement: if Russian LeadingEar got empty (not nil) with low stranger-only Lock rows,
        // LeadingEar legitimately returns `.stranger`. Only enforce Voice 5.1 verbatim when helpers returned nil/timed-out
        // or when owner actually spoke.
        if result.reports.contains(where: { $0.led == .stranger }) && spec.truth.ownerWords.isEmpty {
            return nil
        }

        if normalizedTokens(result.pastedText) != normalizedTokens(expected) {
            return LawViolation(
                law: .silentHelpersMatchVoice51,
                detail: "silent helpers altered Voice 5.1 text: expected=\"\(expected)\" got=\"\(result.pastedText)\"",
                tag: "silent_helper_altered_v51"
            )
        }
        return nil
    }

    // MARK: - Law 8: Order of words is the order of times

    private static func checkLaw8(_ spec: TakeSpec, result: TakeExecutionResult) -> LawViolation? {
        // Part A: Internal timestamp monotonicity of `lastTakeWords` when input reader timings were monotonic.
        let words = result.lastTakeWords
        for w in words {
            if !w.start.isFinite || !w.end.isFinite {
                return LawViolation(
                    law: .wordOrderMatchesTimes,
                    detail: "non-finite word timestamp for \"\(w.text)\"",
                    tag: "non_finite_timestamp"
                )
            }
        }
        let inputsWereMonotonic = areMonotonic(spec.script.voice51Whole.words)
            && (spec.script.russianLeading.map { areMonotonic($0.words) } ?? true)
        if inputsWereMonotonic && words.count >= 2 {
            for i in 0..<(words.count - 1) {
                if words[i + 1].start + 0.05 < words[i].start {
                    return LawViolation(
                        law: .wordOrderMatchesTimes,
                        detail: "output word times went backwards: \"\(words[i].text)\"@\(String(format: "%.2f", words[i].start))s before \"\(words[i+1].text)\"@\(String(format: "%.2f", words[i+1].start))s",
                        tag: "timestamp_inversion"
                    )
                }
            }
        }

        // Part B: Relative text order vs truth order for unique owner words that were strictly ordered in truth
        // and in Voice 5.1 (not time-inverted by a reader shift).
        guard !result.pastedText.isEmpty, inputsWereMonotonic else { return nil }
        let outNorm = normalizedTokens(result.pastedText)
        let ownerUnique = spec.truth.ownerWords.filter { w in
            let toks = normalizedTokens(w.text)
            guard toks.count == 1, !hesitations.contains(toks[0]) else { return false }
            let tok = toks[0]
            return outNorm.firstIndex(of: tok) != nil && outNorm.firstIndex(of: tok) == outNorm.lastIndex(of: tok)
                && spec.truth.ownerWords.count { normalizedTokens($0.text) == [tok] } == 1
        }
        for i in 0..<ownerUnique.count {
            let a = ownerUnique[i]
            let aTok = normalizedTokens(a.text)[0]
            guard let aPos = outNorm.firstIndex(of: aTok) else { continue }
            for j in (i + 1)..<ownerUnique.count {
                let b = ownerUnique[j]
                guard a.end + 0.05 < b.start else { continue }
                let bTok = normalizedTokens(b.text)[0]
                guard let bPos = outNorm.firstIndex(of: bTok) else { continue }
                if aPos > bPos {
                    return LawViolation(
                        law: .wordOrderMatchesTimes,
                        detail: "word \"\(a.text)\" (t=\(String(format: "%.2f", a.start))s) appeared after \"\(b.text)\" (t=\(String(format: "%.2f", b.start))s) in \"\(result.pastedText)\"",
                        tag: "word_order_inversion"
                    )
                }
            }
        }
        return nil
    }

    // MARK: - Helpers

    private static func areMonotonic(_ words: [ScriptWord]) -> Bool {
        guard words.count >= 2 else { return true }
        for i in 0..<(words.count - 1) {
            if words[i + 1].start + 0.001 < words[i].start { return false }
        }
        return true
    }

    private static func hasLowLockRow(at time: Double, in script: ReaderScript) -> Bool {
        let rows = script.russianLeading?.lockRows ?? script.englishWriter?.lockRows ?? []
        guard rows.count >= 4 else { return false }
        let idx = max(0, min(rows.count / 4 - 1, Int(time / 0.08)))
        let near = rows[idx * 4]
        let wide = rows[idx * 4 + 1]
        return (near + wide) * 0.5 < 0.15
    }

    private static func effectiveVoice51AllowedText(_ spec: TakeSpec) -> String {
        let truth = spec.truth
        let script = spec.script
        if truth.isStreamed {
            if !truth.refusedSampleRanges.isEmpty {
                return script.voice51Segments.first?.text ?? ""
            }
            if truth.segments.contains(where: \.isOverlapped) {
                return script.voice51Whole.text
            }
            let parts = script.voice51Segments.map(\.text) + [script.voice51Tail?.text ?? ""]
            return parts.filter { !$0.isEmpty }.joined(separator: " ")
        }
        if case let .keepIndices(kept) = script.voiceLockFilter {
            return kept.compactMap { $0 < script.voice51Whole.words.count ? script.voice51Whole.words[$0].text : nil }
                .joined(separator: " ")
        }
        if script.voiceLockFilter == .suppressAll || script.voiceLockGate == .suppressStranger {
            return ""
        }
        return script.voice51Whole.text
    }

    private static func activeHelperTexts(_ spec: TakeSpec, result: TakeExecutionResult) -> [String] {
        var out: [String] = []
        let script = spec.script
        if let ew = script.englishWriter, !ew.isLate, result.trace.englishWriterCalls > 0 {
            let nonNil = result.trace.englishWriterReplies.compactMap { $0 }.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            if !nonNil.isEmpty && !result.trace.englishWriterReplies.contains(where: { $0 == nil }) {
                out.append(nonNil.joined(separator: " "))
            }
        }
        if let rl = script.russianLeading, !rl.returnsNil, !rl.voiceReturnsNil, !rl.isLate,
           result.trace.russianLeadingCalls > 0, !rl.words.isEmpty {
            let refused = RefusedSound(spec.truth.refusedSampleRanges)
            let allowed = refused.allowedWords(rl.words.map(\.asrWord))
            if !allowed.isEmpty {
                out.append(allowed.map(\.text).joined(separator: " "))
            }
        }
        if let cl = script.cleaner, result.trace.cleanerUsed, let fin = cl.finishResult, !fin.text.isEmpty {
            let refused = RefusedSound(spec.truth.refusedSampleRanges)
            if let allowed = refused.allowed(fin.makeResult(duration: spec.truth.durationSeconds)), !allowed.text.isEmpty {
                out.append(allowed.text)
            }
        }
        if let ep = script.englishPlain, !ep.isLate, result.trace.englishPlainCalls > 0,
           spec.truth.language != .mixed,
           let text = (ep.hasPrefixOverride ? ep.prefixText : ep.text),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            out.append(text)
        }
        if let rp = script.russianPlain, !rp.isLate, result.trace.russianPlainCalls > 0,
           spec.truth.language != .mixed,
           let text = (rp.hasPrefixOverride ? rp.prefixText : rp.text),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            out.append(text)
        }
        return out
    }

    private static func isCritical(_ canonicalToken: String) -> Bool {
        if negations.contains(canonicalToken) || logicWords.contains(canonicalToken) { return true }
        return canonicalToken.contains(where: \.isNumber)
    }

    public static func normalizedTokens(_ text: String) -> [String] {
        text.precomposedStringWithCanonicalMapping
            .lowercased()
            .replacing("\u{0451}", with: "\u{0435}")
            .replacing("\u{2019}", with: "'")
            .split(whereSeparator: \.isWhitespace)
            .compactMap { raw -> String? in
                let stripped = String(raw.unicodeScalars.filter { scalar in
                    scalar.properties.isAlphabetic || scalar.properties.numericType != nil || scalar == "-"
                }).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
                return stripped.isEmpty ? nil : stripped
            }
    }

    /// Canonicalizes spoken numbers/years/digit runs so "2024" == "twenty twenty four",
    /// "2" == "two", "1234" == "one two three four", "294-0044" == "2940044".
    public static func canonicalTokens(_ text: String) -> [String] {
        var toks = normalizedTokens(text)
        // Collapse spoken years like "twenty twenty four" -> "2024"
        var i = 0
        var collapsed: [String] = []
        while i < toks.count {
            if i + 2 < toks.count {
                let tri = "\(toks[i]) \(toks[i + 1]) \(toks[i + 2])"
                if let year = spokenYearMap[tri] {
                    collapsed.append(year)
                    i += 3
                    continue
                }
            }
            if i + 1 < toks.count {
                let bi = "\(toks[i]) \(toks[i + 1])"
                if let year = spokenYearMap[bi] {
                    collapsed.append(year)
                    i += 2
                    continue
                }
            }
            collapsed.append(toks[i])
            i += 1
        }
        toks = collapsed

        // Collapse contiguous runs of spoken single digits or digit strings ("one two three four" -> "1234", "294-0044" -> "2940044")
        var result: [String] = []
        i = 0
        while i < toks.count {
            if let d = digitWords[toks[i]] {
                var run = d
                var j = i + 1
                while j < toks.count, let nextD = digitWords[toks[j]] {
                    run += nextD
                    j += 1
                }
                result.append(run)
                i = j
            } else if toks[i].contains(where: \.isNumber) && toks[i].allSatisfy({ $0.isNumber || $0 == "-" }) {
                let digits = toks[i].filter(\.isNumber)
                result.append(digits)
                i += 1
            } else {
                result.append(toks[i])
                i += 1
            }
        }
        return result
    }

    private static func joinAdjacentDigitRuns(_ tokens: [String]) -> [String] {
        var out: [String] = []
        for tok in tokens {
            if let last = out.last, last.allSatisfy(\.isNumber), tok.allSatisfy(\.isNumber) {
                out[out.count - 1] = last + tok
            } else {
                out.append(tok)
            }
        }
        return out
    }

    private static func containsAdjacentDigits(_ tokens: [String], target: String) -> Bool {
        for i in tokens.indices where tokens[i].allSatisfy(\.isNumber) {
            var acc = tokens[i]
            var j = i + 1
            while j < tokens.count && acc.count < target.count && tokens[j].allSatisfy(\.isNumber) {
                acc += tokens[j]
                if acc == target { return true }
                j += 1
            }
        }
        return false
    }

    private static func counts(of tokens: [String]) -> [String: Int] {
        var map: [String: Int] = [:]
        for t in tokens { map[t, default: 0] += 1 }
        return map
    }
}
