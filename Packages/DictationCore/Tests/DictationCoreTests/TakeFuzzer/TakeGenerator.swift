import Foundation
@testable import DictationCore

/// Seeded generator of synthetic dictation takes (ground truth + plausible replies of every reader).
/// All sentences and names are invented English and Russian words.
public enum TakeGenerator {
    // MARK: - Made-up Vocabulary Banks

    private static let enNouns = [
        "lantern", "parcel", "slip", "folder", "ticket", "chair", "table", "door", "gate", "box",
        "boxes", "printer", "paper", "card", "badge", "key", "report", "draft", "note", "window",
        "office", "bridge", "harbor", "jacket", "notebook", "packet", "label", "shelf", "ledger", "stamp",
    ]
    private static let enVerbs = [
        "please", "bring", "leave", "check", "send", "move", "pack", "open", "close", "call",
        "use", "type", "keep", "hold", "show", "read", "save", "share", "carry", "deliver",
        "mail", "pick", "take", "place", "confirm", "review",
    ]
    private static let enAdjectives = [
        "green", "amber", "blue", "violet", "plain", "thick", "thin", "small", "fresh", "spare",
        "front", "back", "next", "early", "late", "last", "quiet", "bright", "narrow", "clean",
    ]
    private static let enPrep = [
        "by", "in", "at", "on", "to", "for", "from", "with", "near", "after", "before", "today", "tomorrow",
    ]
    private static let enNegations = ["not", "never", "no", "cannot", "without"]
    private static let enLogicWords = ["or", "only"]
    private static let enNames = ["Kestrel", "Maren", "Volta", "Bramwell", "Talen", "Orin", "Sable", "Corvin"]
    private static let enShortAnswers = ["yes", "no", "okay", "done", "ready", "fine"]
    private static let enStrangerWords = [
        "cancel", "delete", "abort", "forward", "override", "unlock", "transfer", "wire", "alpha", "bravo",
        "cobalt", "quartz", "vector", "saffron", "marble", "cedar",
    ]

    private static let ruNouns = [
        "код", "пароль", "коробка", "коробок", "билет", "ключ", "лист", "папка", "стол", "дверь",
        "магазин", "отчет", "список", "номер", "заказ", "письмо", "пакет", "дом", "мост", "окно",
        "год", "день", "час", "утро", "вечер", "ручка", "книга", "печать", "бланк", "счет",
    ]
    private static let ruVerbs = [
        "бери", "покажи", "назови", "привези", "сделай", "проверь", "открой", "закрой", "передай", "запиши",
        "оставь", "возьми", "положи", "найди", "сохрани", "принеси", "отправь", "держи", "убери", "добавь",
    ]
    private static let ruAdjectives = [
        "синий", "зеленый", "новый", "старый", "чистый", "тихий", "первый", "второй", "главный", "простой",
        "нужный", "точный", "полный", "краткий", "общий", "верхний", "нижний", "белый", "серый", "теплый",
    ]
    private static let ruPrep = [
        "за", "на", "в", "по", "от", "до", "для", "при", "под", "над", "сегодня", "завтра", "пожалуйста",
    ]
    private static let ruNegations = ["не", "ни", "нет", "без"]
    private static let ruLogicWords = ["только", "или"]
    private static let ruNames = ["Кестрел", "Марен", "Вольта", "Орин", "Тален", "Корвин"]
    private static let ruShortAnswers = ["да", "нет", "готово", "ладно", "верно", "хорошо"]
    private static let ruStrangerWords = [
        "отмени", "удали", "сбрось", "переведи", "выключи", "заблокируй", "альфа", "кварц", "вектор", "мрамор",
        "шафран", "кедр",
    ]

    private static let enMishearings: [String: String] = [
        "printer": "primer", "lantern": "latern", "parcel": "partial", "harbor": "harber",
        "folder": "holder", "ledger": "letter", "jacket": "packet", "ticket": "picket",
        "paper": "piper", "boxes": "bosses", "several": "12",
    ]
    private static let ruMishearings: [String: String] = [
        "магазин": "магозин", "пароль": "парол", "отчет": "отчот", "билет": "белет",
        "список": "списак", "коробка": "каробка", "коробок": "каробок", "пару": "12",
        "точь": "один",
    ]

    private static let codes = ["1234", "4831", "9274", "5678", "7891", "3131", "294-0044", "2940044", "6042", "8519"]
    private static let phones = ["+441234", "+15550199", "5550109876", "+49301234", "89015550123"]
    private static let years = ["2024", "2025", "1998", "2019", "2030"]
    private static let times = ["14:30", "9:15", "10:00", "18:45"]
    private static let pricesEn = ["$45", "1200", "350", "19.99", "25"]
    private static let pricesRu = ["450", "1200", "350", "95", "2500"]
    private static let shortNums = ["2", "3", "12", "25", "99", "7"]

    private static let enDigitWord = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine"]
    private static let ruDigitWord = ["ноль", "один", "два", "три", "четыре", "пять", "шесть", "семь", "восемь", "девять"]

    // MARK: - Main Entrypoint

    public static func generate(seed: UInt64) -> TakeSpec {
        var rng = SeededRNG(seed: seed)

        // Decide special invariant slices first so Law 6 and Law 7 get thorough coverage across all shapes.
        let sliceRoll = rng.nextInt(in: 0..<100)
        let allReadersRight = sliceRoll < 14
        let allHelpersSilent = !allReadersRight && sliceRoll < 26

        let language: TakeLanguageKind = rng.weightedPick([
            (40, .english),
            (40, .russian),
            (12, .mixed),
            (4, .silence),
            (4, .strangerOnly),
        ])

        let acoustic: AcousticProfile = pickAcoustic(for: language, allReadersRight: allReadersRight, rng: &rng)
        let lockMode: VoiceLockMode = pickLockMode(language: language, acoustic: acoustic, rng: &rng)

        let shapeRoll = rng.nextInt(in: 0..<100)
        let isLongTake: Bool
        let isStreamed: Bool
        let isShortAnswer: Bool
        if language == .silence {
            (isLongTake, isStreamed, isShortAnswer) = (false, false, false)
        } else if language == .strangerOnly {
            (isLongTake, isStreamed, isShortAnswer) = (false, shapeRoll < 20, false)
        } else if shapeRoll < 12 {
            (isLongTake, isStreamed, isShortAnswer) = (false, false, true)
        } else if shapeRoll < 22 {
            (isLongTake, isStreamed, isShortAnswer) = (true, false, false)
        } else if shapeRoll < 40 {
            (isLongTake, isStreamed, isShortAnswer) = (false, true, false)
        } else {
            (isLongTake, isStreamed, isShortAnswer) = (false, false, false)
        }

        // Determine realism tier.
        var realism: RealismTier = .ordinary
        if acoustic == .ownerNoisy || acoustic == .ownerAndStrangerSeparate || acoustic == .ownerAndStrangerOverlap
            || acoustic == .ownerWhispered || acoustic == .strangerWhispered || acoustic == .strangerOnly {
            realism = .noisy
        }
        if isLongTake || isStreamed || language == .mixed {
            realism = max(realism, .noisy)
        }

        // 1. Generate Ground Truth words & timeline.
        let truthBuild = buildTruth(
            language: language,
            acoustic: acoustic,
            lockMode: lockMode,
            isLongTake: isLongTake,
            isStreamed: isStreamed,
            isShortAnswer: isShortAnswer,
            realism: realism,
            rng: &rng
        )

        // 2. Generate plausible replies of every reader.
        let (script, finalRealism) = buildReaderScript(
            truth: truthBuild,
            allReadersRight: allReadersRight,
            allHelpersSilent: allHelpersSilent,
            rng: &rng
        )
        var finalTruth = truthBuild
        finalTruth.realism = finalRealism

        return TakeSpec(
            seed: seed,
            truth: finalTruth,
            script: script,
            allReadersRight: allReadersRight,
            allHelpersSilent: allHelpersSilent
        )
    }

    // MARK: - Scenario Selection

    private static func pickAcoustic(
        for language: TakeLanguageKind,
        allReadersRight: Bool,
        rng: inout SeededRNG
    ) -> AcousticProfile {
        switch language {
        case .silence:
            return .silence
        case .strangerOnly:
            return rng.chance(0.25) ? .strangerWhispered : .strangerOnly
        case .english, .russian, .mixed:
            if allReadersRight {
                return rng.weightedPick([
                    (35, .ownerQuiet),
                    (35, .ownerNoisy),
                    (15, .ownerAndStrangerSeparate),
                    (15, .ownerWhispered),
                ])
            }
            return rng.weightedPick([
                (22, .ownerQuiet),
                (26, .ownerNoisy),
                (22, .ownerAndStrangerSeparate),
                (14, .ownerAndStrangerOverlap),
                (12, .ownerWhispered),
                (4, .strangerWhispered),
            ])
        }
    }

    private static func pickLockMode(
        language: TakeLanguageKind,
        acoustic: AcousticProfile,
        rng: inout SeededRNG
    ) -> VoiceLockMode {
        if language == .strangerOnly || acoustic == .ownerWhispered || acoustic == .strangerWhispered {
            return .nativeConditioned
        }
        return rng.weightedPick([
            (76, .nativeConditioned),
            (12, .postHocWordFilter),
            (4, .wholeTakeGate),
            (8, .unlocked),
        ])
    }

    // MARK: - Ground Truth Builder

    private static func buildTruth(
        language: TakeLanguageKind,
        acoustic: AcousticProfile,
        lockMode: VoiceLockMode,
        isLongTake: Bool,
        isStreamed: Bool,
        isShortAnswer: Bool,
        realism: RealismTier,
        rng: inout SeededRNG
    ) -> TakeTruth {
        if language == .silence {
            let dur = rng.nextDouble(in: 0.8...4.0)
            return TakeTruth(
                language: .silence,
                acoustic: .silence,
                lockMode: lockMode,
                realism: .ordinary,
                durationSeconds: dur,
                words: [],
                segments: [],
                refusedSampleRanges: [],
                isLongTake: false,
                isStreamed: false
            )
        }

        // Streamed take with a later refused stretch (like LaterRefusalCapture / TwoSegmentCapture)
        // or normal 2-3 segment streaming / overlapped unbroken streaming.
        if isStreamed {
            return buildStreamedTruth(
                language: language,
                acoustic: acoustic,
                lockMode: lockMode,
                realism: realism,
                rng: &rng
            )
        }

        // Long take > 30s with natural cut (like Review144CutTests / LeadingParts)
        if isLongTake {
            return buildLongTruth(
                language: language,
                acoustic: acoustic,
                lockMode: lockMode,
                realism: realism,
                rng: &rng
            )
        }

        // Standard or short take (1-20 words, 1.5-15 s)
        var words: [TruthWord] = []
        var nextID = 0
        var t = rng.nextDouble(in: 0.0...0.25)

        func push(_ text: String, speaker: Speaker, isRu: Bool, kind: WordKind, refused: Bool = false, gap: Double? = nil) {
            let wordDur = rng.nextDouble(in: 0.22...0.34)
            let w = TruthWord(
                id: nextID,
                text: text,
                speaker: speaker,
                isRussian: isRu,
                kind: kind,
                start: t,
                end: t + wordDur,
                refusedByLock: refused
            )
            nextID += 1
            words.append(w)
            t += wordDur + (gap ?? rng.nextDouble(in: 0.08...0.16))
        }

        if language == .strangerOnly {
            let isRu = rng.chance(0.5)
            let count = rng.nextInt(in: 3...7)
            let refused = lockMode != .unlocked
            for i in 0..<count {
                let tok: String
                let kind: WordKind
                if i == 2 && rng.chance(0.5) {
                    tok = rng.pick(codes)
                    kind = .code
                } else {
                    tok = isRu ? rng.pick(ruStrangerWords) : rng.pick(enStrangerWords)
                    kind = .ordinary
                }
                push(tok, speaker: .stranger, isRu: isRu, kind: kind, refused: refused)
            }
            let duration = max(2.2, t + 0.6)
            return TakeTruth(
                language: .strangerOnly,
                acoustic: acoustic,
                lockMode: lockMode,
                realism: realism,
                durationSeconds: duration,
                words: words,
                segments: [],
                refusedSampleRanges: [],
                isLongTake: false,
                isStreamed: false
            )
        }

        if isShortAnswer {
            let isRu = language == .russian || (language == .mixed && rng.chance(0.5))
            let count = rng.nextInt(in: 1...3)
            for i in 0..<count {
                if i == 0 {
                    push(isRu ? rng.pick(ruShortAnswers) : rng.pick(enShortAnswers), speaker: .owner, isRu: isRu, kind: .shortAnswer)
                } else if rng.chance(0.35) {
                    push(rng.pick(shortNums), speaker: .owner, isRu: isRu, kind: .shortNumber)
                } else {
                    push(isRu ? rng.pick(ruNouns) : rng.pick(enNouns), speaker: .owner, isRu: isRu, kind: .ordinary)
                }
            }
        } else if language == .mixed {
            // Russian stretch + English stretch (+ optional Russian stretch)
            let ruCount1 = rng.nextInt(in: 3...5)
            let enCount = rng.nextInt(in: 3...6)
            let ruCount2 = rng.chance(0.5) ? rng.nextInt(in: 2...4) : 0
            appendClause(into: &words, nextID: &nextID, t: &t, isRu: true, count: ruCount1, speaker: .owner, rng: &rng)
            t += rng.nextDouble(in: 0.25...0.5)
            appendClause(into: &words, nextID: &nextID, t: &t, isRu: false, count: enCount, speaker: .owner, rng: &rng)
            if ruCount2 > 0 {
                t += rng.nextDouble(in: 0.25...0.5)
                appendClause(into: &words, nextID: &nextID, t: &t, isRu: true, count: ruCount2, speaker: .owner, rng: &rng)
            }
        } else {
            let isRu = language == .russian
            let ownerCount = rng.nextInt(in: 4...12)
            // Optional stranger intrusion before, middle, or after when acoustic has a stranger.
            let hasStranger = acoustic == .ownerAndStrangerSeparate || acoustic == .ownerAndStrangerOverlap
            let strangerWhere = hasStranger ? rng.nextInt(in: 0..<3) : -1  // 0=before, 1=middle, 2=after
            let strangerRefused = lockMode != .unlocked

            if strangerWhere == 0 {
                // Keep explicit D1/D2/D3 patterns in the mix!
                let sc = rng.nextInt(in: 2...5)
                for i in 0..<sc {
                    let tok = (i == 1 && rng.chance(0.5)) ? "9999" : (isRu ? rng.pick(ruStrangerWords) : rng.pick(enStrangerWords))
                    let kind: WordKind = tok == "9999" ? .code : .ordinary
                    push(tok, speaker: .stranger, isRu: isRu, kind: kind, refused: strangerRefused)
                }
                t += rng.nextDouble(in: 0.2...0.5)
            }

            if strangerWhere == 1 {
                let firstHalf = max(2, ownerCount / 2)
                appendClause(into: &words, nextID: &nextID, t: &t, isRu: isRu, count: firstHalf, speaker: .owner, rng: &rng)
                let sc = rng.nextInt(in: 2...5)
                let spk: Speaker = acoustic == .ownerAndStrangerOverlap ? .both : .stranger
                for i in 0..<sc {
                    let tok = (i == 1 && rng.chance(0.55)) ? "9999" : (isRu ? rng.pick(ruStrangerWords) : rng.pick(enStrangerWords))
                    let kind: WordKind = tok == "9999" ? .code : .ordinary
                    push(tok, speaker: spk, isRu: isRu, kind: kind, refused: spk == .stranger && strangerRefused)
                }
                // Explicit D1 gap-shortening motif: place an owner code right next to a 4-word stranger intrusion!
                if !isRu && spk == .stranger && rng.chance(0.45) {
                    push(rng.pick(codes), speaker: .owner, isRu: false, kind: .code)
                }
                appendClause(into: &words, nextID: &nextID, t: &t, isRu: isRu, count: max(2, ownerCount - firstHalf), speaker: .owner, rng: &rng)
            } else {
                appendClause(into: &words, nextID: &nextID, t: &t, isRu: isRu, count: ownerCount, speaker: .owner, rng: &rng)
            }

            if strangerWhere == 2 {
                t += rng.nextDouble(in: 0.25...0.6)
                let sc = rng.nextInt(in: 1...4)
                for i in 0..<sc {
                    let tok = (i == 0 && rng.chance(0.5)) ? rng.pick(["99", "9274", "9999"]) : (isRu ? rng.pick(ruStrangerWords) : rng.pick(enStrangerWords))
                    let kind: WordKind = tok.allSatisfy(\.isNumber) ? (tok.count >= 4 ? .code : .shortNumber) : .ordinary
                    push(tok, speaker: .stranger, isRu: isRu, kind: kind, refused: strangerRefused)
                }
            }
        }

        // Optional thinking-pause window (triggers PauseListener "listening again") on ~5% of standard owner takes.
        var quietPause: Range<Int>? = nil
        if !isShortAnswer && (language == .english || language == .russian) && words.count >= 5 && rng.chance(0.05) {
            let split = words.count / 2
            if !words[split - 1].text.hasSuffix(".") {
                words[split - 1].text += "."
            }
            let pauseStart = words[split - 1].end + 0.05
            let pauseEnd = pauseStart + 1.1
            let shift = pauseEnd + 0.05 - words[split].start
            if shift > 0 {
                for i in split..<words.count {
                    words[i].start += shift
                    words[i].end += shift
                }
                t += shift
            }
            quietPause = Int((pauseStart * 16_000).rounded())..<Int((pauseEnd * 16_000).rounded())
        }

        let duration = max(2.2, min(11.5, t + rng.nextDouble(in: 0.35...0.8)))
        return TakeTruth(
            language: language,
            acoustic: acoustic,
            lockMode: lockMode,
            realism: realism,
            durationSeconds: duration,
            words: words,
            segments: [],
            refusedSampleRanges: [],
            quietPauseRange: quietPause,
            isLongTake: false,
            isStreamed: false
        )
    }

    private static func buildLongTruth(
        language: TakeLanguageKind,
        acoustic: AcousticProfile,
        lockMode: VoiceLockMode,
        realism: RealismTier,
        rng: inout SeededRNG
    ) -> TakeTruth {
        let isRu = language == .russian
        var words: [TruthWord] = []
        var nextID = 0
        var t = 0.0

        // Compact 10-word prefix spanning 0..24.5s + a 3.5s gap (widest in 15..30s) so LeadingEnglish
        // naturally splits right at the boundary with ~15 total words instead of 78!
        let adjs = isRu ? ruAdjectives : enAdjectives
        let nouns = isRu ? ruNouns : enNouns
        for i in 0..<10 {
            let tok = i.isMultiple(of: 2) ? adjs[(i / 2) % adjs.count] : nouns[(i / 2) % nouns.count]
            words.append(TruthWord(
                id: nextID, text: tok, speaker: .owner, isRussian: isRu, kind: .ordinary,
                start: t, end: t + 0.3
            ))
            nextID += 1
            t += 2.3
        }

        // Boundary region around 24.5s -> 28.5s -> 31.5s: deliberately mix numbers, codes, hyphenated codes, quantities!
        let boundaryKind = rng.nextInt(in: 0..<5)
        switch boundaryKind {
        case 0:
            // "and then" | "call extension 1234"
            appendFixed(isRu ? ["и", "потом"] : ["and", "then"], isRu: isRu, into: &words, nextID: &nextID, t: &t, rng: &rng)
            t = 28.2  // widest gap in (15..30s] so LeadingEnglish cuts cleanly right here
            appendFixed(isRu ? ["назови", "код", rng.pick(codes)] : ["call", "extension", rng.pick(codes)], isRu: isRu, into: &words, nextID: &nextID, t: &t, rng: &rng)
        case 1:
            // "pick one." | "2 or 3 people may enter today"
            appendFixed(isRu ? ["выбери", "один."] : ["pick", "one."], isRu: isRu, into: &words, nextID: &nextID, t: &t, rng: &rng)
            t = 28.2
            appendFixed(isRu ? ["2", "или", "3", "человека", "придут", "сегодня"] : ["2", "or", "3", "people", "may", "enter", "today"], isRu: isRu, into: &words, nextID: &nextID, t: &t, rng: &rng)
        case 2:
            // "use 294-0044" | "never share it in the office"
            let code = rng.pick(["294-0044", "2940044", "4831-22", "1234-5678"])
            appendFixed(isRu ? ["бери", code] : ["use", code], isRu: isRu, into: &words, nextID: &nextID, t: &t, rng: &rng)
            t = 28.2
            appendFixed(isRu ? ["никогда", "не", "отдавай", "это", "никому"] : ["never", "share", "it", "with", "anyone", "today"], isRu: isRu, into: &words, nextID: &nextID, t: &t, rng: &rng)
        case 3:
            // Phone or year right before or after cut
            appendFixed(isRu ? ["позвони", rng.pick(phones)] : ["please", "call", rng.pick(phones)], isRu: isRu, into: &words, nextID: &nextID, t: &t, rng: &rng)
            t = 28.2
            appendFixed(isRu ? ["в", rng.pick(years), "году", "после", "обеда"] : ["after", "lunch", "in", rng.pick(years), "today"], isRu: isRu, into: &words, nextID: &nextID, t: &t, rng: &rng)
        default:
            appendClause(into: &words, nextID: &nextID, t: &t, isRu: isRu, count: 3, speaker: .owner, rng: &rng)
            t = 28.2
            appendClause(into: &words, nextID: &nextID, t: &t, isRu: isRu, count: 5, speaker: .owner, rng: &rng)
        }

        let duration = max(31.5, t + 0.5)
        return TakeTruth(
            language: language == .mixed ? .english : language,
            acoustic: acoustic,
            lockMode: lockMode,
            realism: realism,
            durationSeconds: duration,
            words: words,
            segments: [],
            refusedSampleRanges: [],
            isLongTake: true,
            isStreamed: false
        )
    }

    private static func buildStreamedTruth(
        language: TakeLanguageKind,
        acoustic: AcousticProfile,
        lockMode: VoiceLockMode,
        realism: RealismTier,
        rng: inout SeededRNG
    ) -> TakeTruth {
        let isRu = language == .russian
        let hasRefusedSegment = lockMode == .nativeConditioned && rng.chance(0.55)
        let isOverlapped = !hasRefusedSegment && rng.chance(0.4)

        var words: [TruthWord] = []
        var nextID = 0
        var segments: [SegmentSpec] = []
        var refusedRanges: [Range<Int>] = []

        if hasRefusedSegment {
            // Compact 6.5s streamed refusal take (3.0s allowed prefix + 3.0s refused stretch + 0.5s short tail < 2s)
            // Triggers exact same RefusedSound + Cleaner + Whisper + OrdinaryRetry paths at 5x lower RAM/CPU!
            let segLen = 48_000  // 3.0 s
            let tailLen = 8_000  // 0.5 s (< 2.0 s minimumTailSamples)
            let ownerSilentPrefix = (acoustic == .ownerWhispered || acoustic == .strangerWhispered || acoustic == .strangerOnly)
                && rng.chance(0.6)

            var t = 0.2
            if !ownerSilentPrefix && language != .strangerOnly {
                let count = rng.nextInt(in: 4...6)
                appendClause(into: &words, nextID: &nextID, t: &t, isRu: isRu, count: count, speaker: .owner, rng: &rng)
                // Keep all owner words strictly inside 0..<3.0s
                for i in words.indices {
                    let s = 0.15 + Double(i) * 0.35
                    words[i].start = s
                    words[i].end = s + 0.25
                }
            }

            // Stranger words strictly inside 3.0s .. 6.0s (explicitly refused by Voice Lock)
            var st = 3.2
            let strangerCount = rng.nextInt(in: 3...5)
            for i in 0..<strangerCount {
                let tok = (i == 1 && rng.chance(0.35)) ? "9999" : (isRu ? rng.pick(ruStrangerWords) : rng.pick(enStrangerWords))
                let kind: WordKind = tok == "9999" ? .code : .ordinary
                words.append(TruthWord(
                    id: nextID, text: tok, speaker: .stranger, isRussian: isRu, kind: kind,
                    start: st, end: st + 0.25, refusedByLock: true
                ))
                nextID += 1
                st += 0.40
            }

            segments = [
                SegmentSpec(sampleRange: 0..<segLen, tagValue: 0.21, isRefusedByLock: false),
                SegmentSpec(sampleRange: segLen..<(2 * segLen), tagValue: 0.42, isRefusedByLock: true),
            ]
            refusedRanges = [segLen..<(2 * segLen)]
            let duration = Double(2 * segLen + tailLen) / 16_000.0
            return TakeTruth(
                language: language,
                acoustic: acoustic,
                lockMode: .nativeConditioned,
                realism: realism,
                durationSeconds: duration,
                words: words,
                segments: segments,
                refusedSampleRanges: refusedRanges,
                isLongTake: false,
                isStreamed: true
            )
        } else {
            // Normal 2-segment or overlapped-unbroken streamed take (<= 16s so EnglishWriting reads whole cleanly)
            let seg0Samples = isOverlapped ? 8 * 16_000 : 4 * 16_000
            let seg1Samples = isOverlapped ? 6 * 16_000 : 3 * 16_000
            let totalSamples = seg0Samples + seg1Samples

            var t = 0.2
            appendClause(into: &words, nextID: &nextID, t: &t, isRu: isRu, count: rng.nextInt(in: 4...6), speaker: .owner, rng: &rng)
            // Place a word near the seam when overlapped!
            if isOverlapped {
                t = Double(seg0Samples) / 16_000.0 - 1.1
                appendClause(into: &words, nextID: &nextID, t: &t, isRu: isRu, count: rng.nextInt(in: 4...7), speaker: .owner, rng: &rng)
            } else {
                t = Double(seg0Samples) / 16_000.0 + 0.3
                appendClause(into: &words, nextID: &nextID, t: &t, isRu: isRu, count: rng.nextInt(in: 3...5), speaker: .owner, rng: &rng)
            }

            segments = [
                SegmentSpec(
                    sampleRange: 0..<seg0Samples,
                    tagValue: 0.21,
                    isOverlapped: isOverlapped,
                    overlapSamples: 0,
                    endedUnbroken: isOverlapped,
                    isRefusedByLock: false
                ),
            ]
            let duration = max(Double(totalSamples) / 16_000.0, t + 0.4)
            return TakeTruth(
                language: language,
                acoustic: acoustic,
                lockMode: lockMode,
                realism: realism,
                durationSeconds: duration,
                words: words,
                segments: segments,
                refusedSampleRanges: [],
                isLongTake: false,
                isStreamed: true
            )
        }
    }

    /// Appends a realistic clause rich in numbers, negations, logic words ("or"/"only"), names, etc.
    private static func appendClause(
        into words: inout [TruthWord],
        nextID: inout Int,
        t: inout Double,
        isRu: Bool,
        count: Int,
        speaker: Speaker,
        rng: inout SeededRNG
    ) {
        let pattern = rng.nextInt(in: 0..<11)
        func add(_ text: String, _ kind: WordKind) {
            let dur = rng.nextDouble(in: 0.24...0.34)
            words.append(TruthWord(
                id: nextID, text: text, speaker: speaker, isRussian: isRu, kind: kind,
                start: t, end: t + dur
            ))
            nextID += 1
            t += dur + rng.nextDouble(in: 0.08...0.16)
        }

        switch pattern {
        case 0:
            // Two numbers separated by negation or "or" (tests D3!)
            add(isRu ? rng.pick(ruVerbs) : rng.pick(enVerbs), .ordinary)
            if !isRu { add(rng.pick(enNouns), .ordinary) }
            add(rng.pick(codes), .code)
            let sep = isRu ? rng.pick(["не", "или", "только"]) : rng.pick(["or", "not", "only"])
            add(sep, (sep == "не" || sep == "not") ? .negation : .logicWord)
            add(rng.pick(codes), .code)
            add(isRu ? rng.pick(ruPrep) : rng.pick(enPrep), .ordinary)
        case 1:
            // Year with preposition (tests D4, D8 — with natural pause after year so 0.4s reader offset stays monotonic!)
            add(isRu ? rng.pick(ruVerbs) : rng.pick(enVerbs), .ordinary)
            if rng.chance(0.5) { add(isRu ? "только" : "only", .logicWord) }
            add(isRu ? "за" : "in", .ordinary)
            add(rng.pick(years), .year)
            t += rng.nextDouble(in: 0.45...0.65)
            add(isRu ? "год" : "winter", .ordinary)
            if !isRu { add("today", .ordinary) }
        case 2:
            // Phone number (international with + or long phone, tests D8, D9!)
            add(isRu ? "позвони" : "please", .ordinary)
            if !isRu { add("call", .ordinary) }
            add(rng.pick(phones), .phone)
            add(isRu ? "после" : "after", .ordinary)
            add(isRu ? "обеда" : "lunch", .ordinary)
            add(isRu ? "сегодня" : "today", .ordinary)
        case 3:
            // Ordinary phrase with short quantity or "один в один" / "пару коробок" / "several boxes" (tests D5!)
            if isRu {
                if rng.chance(0.5) {
                    add("сделай", .ordinary)
                    add("точь", .ordinary)
                    add("в", .ordinary)
                    add("точь", .ordinary)
                    add("пожалуйста", .ordinary)
                } else {
                    add("привези", .ordinary)
                    add("пару", .ordinary)
                    add("коробок", .ordinary)
                    add("сегодня", .ordinary)
                }
            } else {
                if rng.chance(0.5) {
                    add("please", .ordinary)
                    add("give", .ordinary)
                    add("me", .ordinary)
                    add("several", .ordinary)
                    add("boxes", .ordinary)
                    add("tomorrow", .ordinary)
                } else {
                    add("we", .ordinary)
                    add("need", .ordinary)
                    add("2", .shortNumber)
                    add("or", .logicWord)
                    add("3", .shortNumber)
                    add("boxes", .ordinary)
                    add("today", .ordinary)
                }
            }
        case 4:
            // Code with "only" / "только" beside it (tests D3!)
            add(isRu ? "назови" : "please", .ordinary)
            if !isRu { add("use", .ordinary) }
            add(isRu ? "только" : "only", .logicWord)
            add(rng.pick(codes), .code)
            add(isRu ? "сегодня" : "today", .ordinary)
        case 5:
            // Price & time
            add(isRu ? rng.pick(ruVerbs) : rng.pick(enVerbs), .ordinary)
            add(isRu ? rng.pick(ruNouns) : rng.pick(enNouns), .ordinary)
            add(isRu ? "за" : "for", .ordinary)
            add(isRu ? rng.pick(pricesRu) : rng.pick(pricesEn), .price)
            add(isRu ? "в" : "at", .ordinary)
            add(rng.pick(times), .time)
        case 6:
            // Negation + taught/proper name + ordinary words
            if rng.chance(0.35) { add(isRu ? "эм" : "um", .hesitation) }
            add(isRu ? rng.pick(ruVerbs) : rng.pick(enVerbs), .ordinary)
            add(isRu ? rng.pick(ruNegations) : rng.pick(enNegations), .negation)
            add(isRu ? rng.pick(ruNouns) : rng.pick(enNouns), .ordinary)
            add(isRu ? rng.pick(ruNames) : rng.pick(enNames), .name)
            add(isRu ? rng.pick(ruPrep) : rng.pick(enPrep), .ordinary)
        case 7:
            // Code with hesitation or stutter + ordinary words (tests R4 / CleanVerbatim)
            if rng.chance(0.5) { add(isRu ? "эм" : "um", .hesitation) }
            add(isRu ? rng.pick(ruVerbs) : rng.pick(enVerbs), .ordinary)
            add(isRu ? rng.pick(ruAdjectives) : rng.pick(enAdjectives), .ordinary)
            add(isRu ? "магазин" : "printer", .ordinary)
            add(isRu ? rng.pick(ruPrep) : rng.pick(enPrep), .ordinary)
            add(isRu ? rng.pick(ruNouns) : rng.pick(enNouns), .ordinary)
        default:
            // General sentence of `count` words with optional negation/number/name
            let target = max(3, count)
            for i in 0..<target {
                if i == 0 {
                    add(isRu ? rng.pick(ruVerbs) : rng.pick(enVerbs), .ordinary)
                } else if i == 1 && rng.chance(0.28) {
                    add(isRu ? rng.pick(ruNegations) : rng.pick(enNegations), .negation)
                } else if i == 2 && rng.chance(0.30) {
                    let c = rng.pick(codes)
                    add(c, .code)
                } else if i == 3 && rng.chance(0.20) {
                    add(isRu ? rng.pick(ruNames) : rng.pick(enNames), .name)
                } else if i == target - 1 {
                    add(isRu ? rng.pick(ruPrep) : rng.pick(enPrep), .ordinary)
                } else if i.isMultiple(of: 2) {
                    add(isRu ? rng.pick(ruNouns) : rng.pick(enNouns), .ordinary)
                } else {
                    add(isRu ? rng.pick(ruAdjectives) : rng.pick(enAdjectives), .ordinary)
                }
            }
        }
    }

    private static func appendFixed(
        _ tokens: [String],
        isRu: Bool,
        into words: inout [TruthWord],
        nextID: inout Int,
        t: inout Double,
        rng: inout SeededRNG
    ) {
        for tok in tokens {
            let clean = tok.trimmingCharacters(in: .punctuationCharacters).lowercased()
            let kind: WordKind
            if enNegations.contains(clean) || ruNegations.contains(clean) {
                kind = .negation
            } else if enLogicWords.contains(clean) || ruLogicWords.contains(clean) {
                kind = .logicWord
            } else if clean.hasPrefix("+") {
                kind = .phone
            } else if clean.filter(\.isNumber).count >= 4 {
                kind = years.contains(clean) ? .year : (clean.count >= 9 ? .phone : .code)
            } else if clean.allSatisfy(\.isNumber), !clean.isEmpty {
                kind = .shortNumber
            } else {
                kind = .ordinary
            }
            words.append(TruthWord(
                id: nextID, text: tok, speaker: .owner, isRussian: isRu, kind: kind,
                start: t, end: t + 0.3
            ))
            nextID += 1
            t += 0.4
        }
    }

    // MARK: - Reader Replies Builder

    private static func buildReaderScript(
        truth: TakeTruth,
        allReadersRight: Bool,
        allHelpersSilent: Bool,
        rng: inout SeededRNG
    ) -> (ReaderScript, RealismTier) {
        var realism = truth.realism
        let isLocked = truth.lockMode == .nativeConditioned
        let isSilence = truth.language == .silence

        // Generate Lock rows (4 floats per 80 ms) fitting the truth with noise!
        let lockRows = buildLockRows(truth: truth, rng: &rng)

        // 1. Voice 5.1 reply
        let (v51Whole, v51Segs, v51Tail, v51Realism) = buildVoice51(
            truth: truth,
            allReadersRight: allReadersRight,
            rng: &rng
        )
        realism = max(realism, v51Realism)

        // Preliminary FirstListen on ~12% of English takes
        var preliminary: ASRReplyScript? = nil
        if !truth.isStreamed, truth.language == .english, !v51Whole.words.isEmpty, rng.chance(0.12) {
            preliminary = v51Whole
        }

        // Voice Lock filter / gate scripts
        let voiceLockFilter: VoiceLockFilterScript
        let voiceLockGate: VoiceLockGateScript
        if truth.isStreamed && !truth.refusedSampleRanges.isEmpty {
            voiceLockFilter = .suppressRefusedSegment
            voiceLockGate = .none
        } else if truth.lockMode == .postHocWordFilter {
            if truth.language == .strangerOnly {
                voiceLockFilter = .suppressAll
            } else {
                let keptIndices = v51Whole.words.indices.filter { idx in
                    let mid = (v51Whole.words[idx].start + v51Whole.words[idx].end) / 2
                    let matchStranger = truth.words.contains {
                        $0.speaker == .stranger && $0.refusedByLock && abs(($0.start + $0.end) / 2 - mid) < 0.25
                    }
                    return !matchStranger
                }
                voiceLockFilter = keptIndices.count == v51Whole.words.count ? .passThrough : .keepIndices(keptIndices)
            }
            voiceLockGate = .none
        } else if truth.lockMode == .wholeTakeGate {
            voiceLockFilter = .none
            voiceLockGate = truth.language == .strangerOnly ? .suppressStranger : .keep
        } else {
            voiceLockFilter = .none
            voiceLockGate = .none
        }

        // Taught dictionary entries (on ~25% of takes that have a name; fixed UUID so TakeSpec is 100% deterministic)
        var taught: [DictionaryReplacement] = []
        if let nameWord = truth.ownerWords.first(where: { $0.kind == .name }), rng.chance(0.25) {
            let fixedID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
            taught.append(DictionaryReplacement(id: fixedID, spoken: nameWord.text.lowercased(), written: nameWord.text))
        }

        // 2. Helpers (English writer, English plain, Russian leading, Russian plain, Cleaner, Whisper, Camera)
        var englishWriter: EnglishWriterScript? = nil
        var englishPlain: PlainReaderScript? = nil
        var russianLeading: RussianLeadingScript? = nil
        var russianPlain: PlainReaderScript? = nil
        var cleaner: CleanerScript? = nil
        var whisper: WhisperScript? = nil
        var camera: CameraScript? = nil
        var secondEarLimitMs: Int? = 5_000

        if allHelpersSilent {
            // Exercise Law 7: helpers are either nil, return nil, return empty, or time out immediately.
            let silentStyle = rng.nextInt(in: 0..<4)
            if silentStyle == 0 {
                // No helpers configured at all
            } else if silentStyle == 1 {
                // English writer returns nil (single piece or second piece of long take!)
                if truth.language == .english || truth.language == .mixed || truth.language == .strangerOnly {
                    let replies: [String?] = truth.isLongTake ? [nil, nil] : [nil]
                    englishWriter = EnglishWriterScript(isTaught: false, pieceReplies: replies)
                    englishPlain = PlainReaderScript(text: nil)
                }
                if truth.language == .russian || truth.language == .mixed || truth.language == .strangerOnly {
                    russianLeading = RussianLeadingScript(lockRows: lockRows, words: [], returnsNil: true)
                    russianPlain = PlainReaderScript(text: nil)
                }
            } else if silentStyle == 2 {
                // Helpers time out immediately (limit = 0 ms)
                secondEarLimitMs = 0
                if truth.language == .english {
                    englishWriter = EnglishWriterScript(isTaught: false, pieceReplies: ["Never used."], isLate: true)
                    englishPlain = PlainReaderScript(text: "Never used.", isLate: true)
                } else if truth.language == .russian {
                    russianLeading = RussianLeadingScript(lockRows: lockRows, words: [], returnsNil: true, isLate: true)
                    russianPlain = PlainReaderScript(text: nil, isLate: true)
                }
            } else {
                // Long take where piece 0 succeeds or fails and piece 1 returns nil (D6 pattern!)
                if truth.language == .english && truth.isLongTake {
                    englishWriter = EnglishWriterScript(isTaught: false, pieceReplies: [nil, nil])
                    englishPlain = PlainReaderScript(text: nil)
                } else if truth.language == .russian {
                    russianLeading = RussianLeadingScript(lockRows: lockRows, words: [], voiceReturnsNil: true)
                    russianPlain = PlainReaderScript(text: nil)
                }
            }
        } else {
            // Normal / allReadersRight / noisy / edge / contrived helper scripts!

            // English Writer + English Plain
            if truth.language == .english || truth.language == .mixed || truth.language == .strangerOnly || truth.language == .silence {
                let (ew, ep, eRealism) = buildEnglishHelpers(
                    truth: truth,
                    v51Whole: v51Whole,
                    lockRows: lockRows,
                    allReadersRight: allReadersRight,
                    rng: &rng
                )
                englishWriter = ew
                englishPlain = ep
                realism = max(realism, eRealism)
            }

            // Russian Leading + Russian Plain
            if truth.language == .russian || truth.language == .mixed || truth.language == .strangerOnly || truth.language == .silence {
                let (rl, rp, rRealism) = buildRussianHelpers(
                    truth: truth,
                    v51Whole: v51Whole,
                    lockRows: lockRows,
                    allReadersRight: allReadersRight,
                    rng: &rng
                )
                russianLeading = rl
                russianPlain = rp
                realism = max(realism, rRealism)
            }

            // Voice Cleaner on ~35% of locked takes (higher when stranger/refused stretch present)
            let cleanerProb = (!truth.refusedSampleRanges.isEmpty ? 0.65 : (truth.acoustic == .ownerAndStrangerOverlap || truth.acoustic == .ownerAndStrangerSeparate ? 0.45 : 0.15))
            if isLocked && !truth.isLongTake && rng.chance(cleanerProb) {
                let (cl, cRealism) = buildCleaner(
                    truth: truth,
                    v51Whole: v51Whole,
                    lockRows: lockRows,
                    allReadersRight: allReadersRight,
                    rng: &rng
                )
                cleaner = cl
                realism = max(realism, cRealism)
            }

            // Whisper helper on whispered takes + ~20% of streamed-refusal takes (tests R2 & whisper fallback!)
            let wantsWhisper = truth.acoustic == .ownerWhispered
                || truth.acoustic == .strangerWhispered
                || (!truth.refusedSampleRanges.isEmpty && rng.chance(0.45))
            if isLocked && wantsWhisper {
                let (wh, wRealism) = buildWhisper(
                    truth: truth,
                    v51Whole: v51Whole,
                    allReadersRight: allReadersRight,
                    rng: &rng
                )
                whisper = wh
                realism = max(realism, wRealism)
            }

            // Camera / Eyes on ~10% of locked non-long English takes with noise/stranger
            if isLocked && truth.language == .english && !truth.isLongTake && !truth.isStreamed
                && (truth.acoustic == .ownerAndStrangerOverlap || truth.acoustic == .ownerAndStrangerSeparate || truth.acoustic == .strangerOnly)
                && rng.chance(0.22) {
                let (cam, camRealism) = buildCamera(
                    truth: truth,
                    lockRows: lockRows,
                    allReadersRight: allReadersRight,
                    rng: &rng
                )
                camera = cam
                realism = max(realism, camRealism)
                if cleaner == nil {
                    cleaner = CleanerScript(
                        finishResult: nil,
                        readsWordlessTakes: true,
                        isOwnerValid: true,
                        hearsOthers: true,
                        lipsResult: cam.lipsText.map { makeUniformReply($0, locked: true) }
                    )
                } else {
                    cleaner?.hearsOthers = true
                    cleaner?.lipsResult = cam.lipsText.map { makeUniformReply($0, locked: true) }
                }
            }
        }

        // PauseListener ("listening again") reply when a thinking pause exists in the take
        var pauseRelisten: ASRReplyScript? = nil
        if truth.quietPauseRange != nil, !v51Whole.words.isEmpty {
            let cleaned = v51Whole.words.map { w in
                ScriptWord(w.text.replacingOccurrences(of: ".", with: ""), w.start, w.end, confidence: 0.94)
            }
            pauseRelisten = ASRReplyScript(
                text: cleaned.map(\.text).joined(separator: " "),
                words: cleaned,
                usedSpeakerConditioning: v51Whole.usedSpeakerConditioning
            )
        }

        let otherVoiceWaits = isLocked && truth.language == .english && !truth.isLongTake && !truth.isStreamed
            && !allReadersRight && !allHelpersSilent && rng.chance(0.04)

        let script = ReaderScript(
            voice51Whole: v51Whole,
            voice51Segments: v51Segs,
            voice51Tail: v51Tail,
            preliminaryFirstListen: preliminary,
            pauseRelisten: pauseRelisten,
            voiceLockFilter: voiceLockFilter,
            voiceLockGate: voiceLockGate,
            englishWriter: englishWriter,
            englishPlain: englishPlain,
            russianLeading: russianLeading,
            russianPlain: russianPlain,
            cleaner: cleaner,
            whisper: whisper,
            camera: camera,
            taughtDictionary: taught,
            pipelineMode: rng.chance(0.25) ? .prose : .verbatim,
            allowPressReturn: rng.chance(0.15),
            otherVoiceWaits: otherVoiceWaits,
            streamsUnbroken: truth.segments.contains(where: \.isOverlapped),
            isEnglishPredicate: true,
            audioAmplitude: isSilence ? 0.0 : 0.25,
            secondEarLimitMs: secondEarLimitMs
        )
        return (script, realism)
    }

    // MARK: - Lock Rows Builder

    private static func buildLockRows(truth: TakeTruth, rng: inout SeededRNG) -> [Float] {
        let stepSeconds = 0.08
        let rowCount = max(12, Int((truth.durationSeconds / stepSeconds).rounded(.up)))
        let isQuiet = truth.acoustic == .ownerQuiet
        var rows: [Float] = []
        rows.reserveCapacity(rowCount * 4)

        for row in 0..<rowCount {
            let time = (Double(row) + 0.5) * stepSeconds
            let active = truth.words.filter { $0.start - 0.04 <= time && time <= $0.end + 0.04 }
            let hasOwner = active.contains { $0.speaker == .owner || $0.speaker == .both }
            let hasStranger = active.contains { $0.speaker == .stranger || $0.speaker == .both }

            let near: Float
            let wide: Float
            let level: Float
            let voiced: Float

            if truth.acoustic == .silence {
                near = 0.0
                wide = 0.0
                level = -3.0
                voiced = 0.0
            } else if hasOwner && !hasStranger {
                near = rng.nextFloat(in: 0.62...0.82)
                wide = rng.nextFloat(in: 0.60...0.80)
                level = isQuiet ? -0.4 : 0.2
                voiced = 1.0
            } else if hasStranger && !hasOwner {
                // Keep stranger rows strictly below LeadingEar.owner (0.08) so stranger leaks are real bugs!
                near = rng.nextFloat(in: 0.01...0.06)
                wide = rng.nextFloat(in: 0.01...0.06)
                level = isQuiet ? -0.4 : 0.3
                voiced = 1.0
            } else if hasOwner && hasStranger {
                near = rng.nextFloat(in: 0.14...0.36)
                wide = rng.nextFloat(in: 0.16...0.38)
                level = 0.4
                voiced = 1.0
            } else {
                // Unvoiced silence/pause between words: quiet room has wide dB spread (> 28 dB), noisy room flat;
                // owner likeness during silence is near zero so shifted words in silence cannot masquerade as owner!
                near = 0.02
                wide = 0.02
                level = isQuiet ? -2.4 : -0.5
                voiced = 0.0
            }
            rows.append(contentsOf: [near, wide, level, voiced])
        }
        return rows
    }

    // MARK: - Voice 5.1 Builder

    private static func buildVoice51(
        truth: TakeTruth,
        allReadersRight: Bool,
        rng: inout SeededRNG
    ) -> (whole: ASRReplyScript, segments: [ASRReplyScript], tail: ASRReplyScript?, realism: RealismTier) {
        var realism = truth.realism
        let conditioned = truth.lockMode == .nativeConditioned

        if truth.language == .silence {
            return (ASRReplyScript(text: "", words: [], usedSpeakerConditioning: conditioned), [], nil, realism)
        }

        // Streamed takes
        if truth.isStreamed {
            if !truth.refusedSampleRanges.isEmpty {
                let splitSec = Double(truth.segments[0].sampleRange.upperBound) / 16_000.0
                let seg0Words = truth.words.filter { $0.start < splitSec }.map {
                    ScriptWord($0.text, $0.start, $0.end, confidence: 0.85)
                }
                let seg1Words = truth.words.filter { $0.start >= splitSec }.map {
                    ScriptWord($0.text, $0.start - splitSec, $0.end - splitSec, confidence: 0.85)
                }
                let seg0 = ASRReplyScript(
                    text: seg0Words.map(\.text).joined(separator: " "),
                    words: seg0Words,
                    usedSpeakerConditioning: true
                )
                let seg1 = ASRReplyScript(
                    text: seg1Words.map(\.text).joined(separator: " "),
                    words: seg1Words,
                    usedSpeakerConditioning: true
                )
                let tail = ASRReplyScript(text: "", words: [], usedSpeakerConditioning: true)
                return (seg0, [seg0, seg1], tail, realism)
            } else {
                // Normal 2-segment or overlapped-unbroken streamed take.
                // Store full take-clock owner words in `whole` so TakeRunner slices dynamically by RecognitionCut.sampleOffset
                // (supports both d905b3e 1.5s overlap and 90977cec0 OverlappedStreamPolicy.before(last:) 10s tail + couldTear!).
                let seg0End = Double(truth.segments[0].sampleRange.upperBound) / 16_000.0
                let allTakeWords = truth.words.filter { $0.speaker != .stranger }.map { w -> ScriptWord in
                    let shift = allReadersRight ? 0.0 : rng.nextDouble(in: -0.08...0.08)
                    let s = max(0, w.start + shift)
                    return ScriptWord(w.text, s, s + (w.end - w.start), confidence: 0.92)
                }
                var monotonicAll = allTakeWords
                enforceMonotonicTimestamps(&monotonicAll)
                let w0 = monotonicAll.filter { ($0.start + $0.end) / 2 < seg0End }
                let overlapSec = truth.segments[0].endedUnbroken ? Double(OverlappedStreamPolicy.overlap) / 16_000.0 : 0.0
                let tailDecodeStart = max(0, seg0End - overlapSec)
                let wTail = monotonicAll.filter { $0.end > tailDecodeStart }.map { w in
                    ScriptWord(w.text, max(0, w.start - tailDecodeStart), max(0.08, w.end - tailDecodeStart), confidence: w.confidence)
                }
                let whole = ASRReplyScript(text: monotonicAll.map(\.text).joined(separator: " "), words: monotonicAll, usedSpeakerConditioning: conditioned)
                let seg0 = ASRReplyScript(text: w0.map(\.text).joined(separator: " "), words: w0, usedSpeakerConditioning: conditioned)
                let tail = ASRReplyScript(text: wTail.map(\.text).joined(separator: " "), words: wTail, usedSpeakerConditioning: conditioned)
                return (whole, [seg0], tail, realism)
            }
        }

        // Non-streamed takes
        if truth.acoustic == .ownerWhispered && conditioned && !allReadersRight && rng.chance(0.45) {
            // Whispered take where Voice 5.1 hears nothing (triggers whisper silence fallback!)
            return (ASRReplyScript(text: "", words: [], usedSpeakerConditioning: true), [], nil, realism)
        }
        if truth.language == .strangerOnly && conditioned && (allReadersRight || rng.chance(0.5)) {
            return (ASRReplyScript(text: "", words: [], usedSpeakerConditioning: true), [], nil, realism)
        }

        var outWords: [ScriptWord] = []
        var skippedPrevLogicWord = false
        for w in truth.words {
            // Native Voice Lock excludes stranger words most of the time, but occasionally leaks a trailing stranger digit (D2!)
            if w.speaker == .stranger {
                if conditioned {
                    if allReadersRight || rng.chance(0.70) { continue }
                }
            }
            var tok = w.text
            var start = w.start
            var end = w.end
            var conf: Double? = rng.nextDouble(in: 0.82...0.98)

            if !allReadersRight {
                // Plausible Voice 5.1 perturbations!
                if w.kind == .logicWord || w.kind == .negation {
                    // Occasionally drops "or" / "only" / "не" / "только" between/beside numbers (D3 trigger!)
                    if rng.chance(0.28) {
                        skippedPrevLogicWord = true
                        continue
                    }
                } else if w.kind == .ordinary {
                    if rng.chance(0.14), let mis = (w.isRussian ? ruMishearings[tok.lowercased()] : enMishearings[tok.lowercased()]) {
                        tok = mis
                        conf = rng.nextDouble(in: 0.35...0.65)
                    } else if rng.chance(0.05) {
                        // Occasionally drops an ordinary word
                        continue
                    }
                } else if w.kind == .year {
                    // Occasionally truncates "2024" -> "24" (D8 trigger!)
                    if rng.chance(0.22), tok.count == 4 {
                        tok = String(tok.suffix(2))
                    }
                } else if w.kind == .phone {
                    // Occasionally truncates a 10-digit phone to 5 digits (D8 trigger!)
                    if rng.chance(0.22), !tok.hasPrefix("+"), tok.count >= 8 {
                        tok = String(tok.prefix(5))
                    }
                } else if w.kind == .code {
                    // If Voice 5.1 dropped "только"/"only" right before a code, occasionally widen the code's span
                    // over the dropped word's timestamp (exact D3 widened-number pattern!).
                    if skippedPrevLogicWord && rng.chance(0.60) {
                        start = max(0, start - 0.42)
                    }
                    // Occasionally writes code as spoken words instead of digits
                    if rng.chance(0.14), tok.allSatisfy(\.isNumber) {
                        let spoken = spellDigits(tok, isRu: w.isRussian)
                        let step = max(0.06, (end - start) / Double(max(1, spoken.count)))
                        for (idx, sw) in spoken.enumerated() {
                            outWords.append(ScriptWord(sw, start + Double(idx) * step, start + Double(idx + 1) * step, confidence: conf))
                        }
                        skippedPrevLogicWord = false
                        continue
                    }
                }

                // Timing shift 0 to 0.6 s
                if rng.chance(0.22) {
                    let shift = rng.nextDouble(in: -0.35...0.60)
                    start = max(0, start + shift)
                    end = max(start + 0.08, end + shift)
                    if abs(shift) > 0.40 { realism = max(realism, .edge) }
                }
            }
            skippedPrevLogicWord = false

            outWords.append(ScriptWord(tok, start, end, confidence: conf))
        }
        enforceMonotonicTimestamps(&outWords)

        // Occasionally omit timings completely (empty words array) on non-allReadersRight takes;
        // avoid artificial partialPrefix timings on Voice 5.1 itself (takes nobody can make).
        var coverage: TimingCoverage = .full
        var replyText = outWords.map(\.text).joined(separator: " ")
        var replyWords = outWords
        if !allReadersRight && !truth.isLongTake && outWords.count >= 3 && rng.chance(0.05) {
            coverage = .empty
            replyWords = []
            realism = max(realism, .edge)
        }

        // If all words were dropped accidentally on an owner take, keep at least owner words
        if replyText.isEmpty && !truth.ownerWords.isEmpty && truth.acoustic != .ownerWhispered {
            replyWords = truth.ownerWords.map { ScriptWord($0.text, $0.start, $0.end, confidence: 0.9) }
            replyText = replyWords.map(\.text).joined(separator: " ")
            coverage = .full
        }

        return (
            ASRReplyScript(
                text: replyText,
                words: replyWords,
                usedSpeakerConditioning: conditioned,
                timingCoverage: coverage
            ),
            [],
            nil,
            realism
        )
    }

    // MARK: - English Helpers Builder

    private static func buildEnglishHelpers(
        truth: TakeTruth,
        v51Whole: ASRReplyScript,
        lockRows: [Float],
        allReadersRight: Bool,
        rng: inout SeededRNG
    ) -> (EnglishWriterScript?, PlainReaderScript?, RealismTier) {
        let realism = truth.realism

        if truth.language == .silence {
            return (
                EnglishWriterScript(isTaught: false, pieceReplies: [""]),
                PlainReaderScript(text: ""),
                realism
            )
        }

        let ownerOnlyWords = truth.words.filter { $0.speaker != .stranger }

        // Long English take (> 30s): 2 pieces around the natural 28s cut!
        if truth.isLongTake {
            let splitIndex = truth.words.firstIndex(where: { $0.start >= 28.0 }) ?? (truth.words.count / 2)
            let piece0Words = Array(truth.words.prefix(splitIndex))
            let piece1Words = Array(truth.words.dropFirst(splitIndex))

            let p0Text = formatEnglishPiece(piece0Words, includeStranger: false, allReadersRight: allReadersRight, splitCodeTail: !allReadersRight && rng.chance(0.45), rng: &rng)
            var p1Text: String?
            if !allReadersRight && rng.chance(0.30) {
                // Piece 1 returns nil! (D6 trigger!)
                p1Text = nil
            } else {
                var tailPrefix = ""
                if !allReadersRight && p0Text.hasSuffix("zero.") {
                    tailPrefix = "Four four "
                }
                p1Text = tailPrefix + formatEnglishPiece(piece1Words, includeStranger: false, allReadersRight: allReadersRight, splitCodeTail: false, rng: &rng)
            }
            let ew = EnglishWriterScript(isTaught: false, pieceReplies: [p0Text, p1Text])
            let ep = PlainReaderScript(text: nil)
            return (ew, ep, realism)
        }

        // Standard / mixed / streamed English take
        let isTaught = truth.lockMode == .nativeConditioned && rng.chance(0.25)
        let includeStrangerInUntaught = !isTaught && truth.words.contains { $0.speaker == .stranger }
            && (!allReadersRight || truth.lockMode == .unlocked)

        let sourceWords = includeStrangerInUntaught ? truth.words : ownerOnlyWords
        var replyText: String? = formatEnglishPiece(
            sourceWords,
            includeStranger: includeStrangerInUntaught,
            allReadersRight: allReadersRight,
            splitCodeTail: false,
            rng: &rng
        )

        if !allReadersRight && !includeStrangerInUntaught && rng.chance(0.10) {
            // Whole writer returns nil while plain reader has the correction (R4 trigger!)
            replyText = nil
        } else if !allReadersRight && rng.chance(0.06) {
            replyText = ""
        }

        // Plain English helper (used for SecondEar respell, MixedEar English stretch, or Whisper English leader)
        let plainText: String?
        let hasPrefixOverride: Bool
        let prefixText: String?
        if truth.language == .mixed {
            let enOnly = truth.ownerWords.filter { !$0.isRussian }
            plainText = enOnly.isEmpty ? nil : formatEnglishPiece(enOnly, includeStranger: false, allReadersRight: allReadersRight, splitCodeTail: false, rng: &rng)
            hasPrefixOverride = false
            prefixText = nil
        } else if !truth.refusedSampleRanges.isEmpty {
            let splitSec = Double(truth.segments[0].sampleRange.upperBound) / 16_000.0
            let prefixOwner = truth.words.filter { $0.start < splitSec && $0.speaker != .stranger }
            hasPrefixOverride = true
            if prefixOwner.isEmpty {
                prefixText = allReadersRight ? nil : "Release the blue parcel"
            } else {
                prefixText = prefixOwner.map(\.text).joined(separator: " ")
            }
            plainText = truth.words.map(\.text).joined(separator: " ")
        } else {
            let target = (truth.lockMode == .unlocked) ? truth.words : ownerOnlyWords
            plainText = target.isEmpty ? nil : target.map(\.text).joined(separator: " ")
            hasPrefixOverride = false
            prefixText = nil
        }

        let taughtReply = isTaught
            ? formatEnglishPiece(ownerOnlyWords, includeStranger: false, allReadersRight: allReadersRight, splitCodeTail: false, rng: &rng)
            : nil

        let ew = EnglishWriterScript(
            isTaught: isTaught,
            lockRows: isTaught ? lockRows : [],
            pieceReplies: [replyText],
            taughtReply: taughtReply,
            isLate: false,
            door: .early
        )
        let ep = PlainReaderScript(text: plainText, hasPrefixOverride: hasPrefixOverride, prefixText: prefixText)
        return (ew, ep, realism)
    }

    private static func formatEnglishPiece(
        _ words: [TruthWord],
        includeStranger: Bool,
        allReadersRight: Bool,
        splitCodeTail: Bool,
        rng: inout SeededRNG
    ) -> String {
        if words.isEmpty { return "" }
        var out: [String] = []
        for (idx, w) in words.enumerated() {
            if w.speaker == .stranger && !includeStranger { continue }
            var token = w.text
            if w.kind == .hesitation {
                // Clean English writer drops hesitations like "um".
                continue
            }
            if w.kind == .code {
                if splitCodeTail && token.contains("-") {
                    // Cut hyphenated code right across boundary: "294-0044" -> "two nine four zero zero."
                    out.append("two nine four zero zero.")
                    continue
                }
                if rng.chance(allReadersRight ? 0.35 : 0.45), token.allSatisfy(\.isNumber) {
                    out.append(contentsOf: spellDigits(token, isRu: false))
                    continue
                }
                if !allReadersRight && rng.chance(0.18), token.count == 4, token.allSatisfy(\.isNumber) {
                    // Writer repeats code digits past double: "3131" -> "313131313" (D8 trigger!)
                    token = token + token + String(token.prefix(1))
                }
            } else if w.kind == .phone {
                if token.hasPrefix("+") {
                    let digits = String(token.dropFirst())
                    if allReadersRight || rng.chance(0.55) {
                        // Spoken "plus 441 234" or spelled digits (D9 trigger!)
                        if rng.chance(0.5) {
                            let half = digits.count / 2
                            out.append("plus")
                            out.append(String(digits.prefix(half)))
                            out.append(String(digits.dropFirst(half)))
                        } else {
                            out.append(contentsOf: spellDigits(digits, isRu: false))
                        }
                        continue
                    }
                }
            } else if w.kind == .year {
                if rng.chance(0.40) {
                    if !allReadersRight && rng.chance(0.35) && token == "2024" {
                        // Different year in words (D8 trigger!)
                        out.append(contentsOf: ["twenty", "twenty", "five"])
                    } else if let spokenYear = spellYearEnglish(token) {
                        out.append(contentsOf: spokenYear)
                    } else {
                        out.append(token)
                    }
                    continue
                }
            } else if w.kind == .shortNumber {
                if rng.chance(0.55), let d = Int(token), (0...9).contains(d) {
                    token = enDigitWord[d]
                }
            } else if !allReadersRight && w.kind == .ordinary && rng.chance(0.06) {
                continue
            }

            if idx == 0, let first = token.first, first.isLetter {
                token = first.uppercased() + token.dropFirst()
            }
            out.append(token)
        }
        guard !out.isEmpty else { return "" }
        var joined = out.joined(separator: " ")
        if !joined.hasSuffix(".") && !joined.hasSuffix("?") && !joined.hasSuffix("!") {
            joined += "."
        }
        return joined
    }

    // MARK: - Russian Helpers Builder

    private static func buildRussianHelpers(
        truth: TakeTruth,
        v51Whole: ASRReplyScript,
        lockRows: [Float],
        allReadersRight: Bool,
        rng: inout SeededRNG
    ) -> (RussianLeadingScript?, PlainReaderScript?, RealismTier) {
        var realism = truth.realism

        if truth.language == .silence {
            return (
                RussianLeadingScript(lockRows: lockRows, words: []),
                PlainReaderScript(text: ""),
                realism
            )
        }

        if truth.language == .strangerOnly {
            // Taught Russian ear hears nobody (or empty) on stranger-only take!
            return (
                RussianLeadingScript(lockRows: lockRows, words: []),
                PlainReaderScript(text: allReadersRight ? "" : truth.words.map(\.text).joined(separator: " ")),
                realism
            )
        }

        var secWords: [ScriptWord] = []
        for w in truth.words {
            if w.speaker == .stranger && truth.lockMode != .unlocked { continue }
            var tok = w.text
            var start = w.start
            var end = w.end

            if !allReadersRight {
                // Plausible timing shift (0 to 0.6s) — triggers D4 year duplication/reordering!
                if rng.chance(0.28) {
                    let shift = rng.nextDouble(in: -0.25...0.60)
                    start = max(0, start + shift)
                    end = max(start + 0.08, end + shift)
                    if abs(shift) > 0.40 { realism = max(realism, .edge) }
                }
                // Occasionally mishears a single digit in a code or drops a word
                if w.kind == .code && rng.chance(0.25) {
                    if let last = tok.last, last.isNumber {
                        let repl = last == "4" ? "3" : "4"
                        tok = String(tok.dropLast()) + repl
                    }
                } else if w.kind == .ordinary && rng.chance(0.08) {
                    continue
                }
            }
            secWords.append(ScriptWord(tok, start, end, confidence: 0.92))
        }
        enforceMonotonicTimestamps(&secWords)

        let returnsNil = !allReadersRight && rng.chance(0.06)
        let leading = RussianLeadingScript(
            lockRows: lockRows,
            words: returnsNil ? [] : secWords,
            returnsNil: returnsNil
        )
        let plainText = secWords.isEmpty ? nil : secWords.map(\.text).joined(separator: " ")
        let hasPrefix = !truth.refusedSampleRanges.isEmpty
        let prefixText: String?
        if hasPrefix {
            let splitSec = Double(truth.segments[0].sampleRange.upperBound) / 16_000.0
            let pWords = secWords.filter { $0.start < splitSec }
            prefixText = pWords.isEmpty ? nil : pWords.map(\.text).joined(separator: " ")
        } else {
            prefixText = nil
        }
        let plain = PlainReaderScript(text: plainText, hasPrefixOverride: hasPrefix, prefixText: prefixText)
        return (leading, plain, realism)
    }

    // MARK: - Cleaner Builder

    private static func buildCleaner(
        truth: TakeTruth,
        v51Whole: ASRReplyScript,
        lockRows: [Float],
        allReadersRight: Bool,
        rng: inout SeededRNG
    ) -> (CleanerScript, RealismTier) {
        var realism = truth.realism

        if !truth.refusedSampleRanges.isEmpty {
            // Streamed refusal take: test R1a (partial timings), R1b (untimed cleaner), R3 (word share), and clean control!
            let splitSec = Double(truth.segments[0].sampleRange.upperBound) / 16_000.0
            let ownerWords = truth.words.filter { $0.start < splitSec && $0.speaker != .stranger }
            let strangerWords = truth.words.filter { $0.start >= splitSec }
            let ownerText = ownerWords.map(\.text).joined(separator: " ")
            let strangerText = strangerWords.map(\.text).joined(separator: " ")

            let mode = allReadersRight ? 0 : rng.nextInt(in: 0..<5)
            let finishResult: ASRReplyScript?
            switch mode {
            case 0:
                // Fully timed owner-only clean result (control)
                let sw = ownerWords.map { ScriptWord($0.text, $0.start, $0.end, confidence: 0.9) }
                finishResult = ownerWords.isEmpty ? nil : ASRReplyScript(text: ownerText, words: sw, usedSpeakerConditioning: true)
            case 1:
                // R1a: Partially timed! Text includes stranger refused words, words array only has owner prefix!
                let sw = ownerWords.map { ScriptWord($0.text, $0.start, $0.end, confidence: 0.9) }
                let fullText = ownerText.isEmpty ? strangerText : (ownerText + " " + strangerText)
                finishResult = ASRReplyScript(text: fullText, words: sw, usedSpeakerConditioning: true, timingCoverage: .partialPrefix)
                realism = max(realism, .contrived)
            case 2:
                // R1b: Untimed cleaner adds a valid owner word on the allowed prefix with words: []
                let extra = truth.language == .russian ? "аккуратно" : "carefully"
                let t = ownerText.isEmpty ? "" : (ownerText + " " + extra)
                finishResult = t.isEmpty ? nil : ASRReplyScript(text: t, words: [], usedSpeakerConditioning: true, timingCoverage: .empty)
                realism = max(realism, .edge)
            case 3:
                // R3: Cleaner keeps only 2 owner words + 4 timed stranger words at 17s
                let head = Array(ownerWords.prefix(2)).map { ScriptWord($0.text, $0.start, $0.end, confidence: 0.9) }
                let tail = strangerWords.map { ScriptWord($0.text, $0.start, $0.end, confidence: 0.9) }
                let all = head + tail
                finishResult = all.isEmpty ? nil : ASRReplyScript(text: all.map(\.text).joined(separator: " "), words: all, usedSpeakerConditioning: true)
            default:
                finishResult = nil
            }

            let cl = CleanerScript(
                finishResult: finishResult,
                plainLikeness: 0.35,
                cleanedLikeness: 0.50,
                voicedSteps: 200,
                otherVoiceSteps: 90,
                readsWordlessTakes: false,
                isOwnerValid: true,
                hearsOthers: true
            )
            return (cl, realism)
        }

        // Ordinary / noisy non-streamed take cleaner
        let ownerWords = truth.ownerWords
        let sw = ownerWords.map { ScriptWord($0.text, $0.start, $0.end, confidence: 0.94) }
        let finish: ASRReplyScript? = (!ownerWords.isEmpty && (allReadersRight || rng.chance(0.6)))
            ? ASRReplyScript(text: ownerWords.map(\.text).joined(separator: " "), words: sw, usedSpeakerConditioning: true)
            : nil
        let cl = CleanerScript(
            finishResult: finish,
            plainLikeness: 0.35,
            cleanedLikeness: 0.52,
            voicedSteps: 120,
            otherVoiceSteps: 45,
            readsWordlessTakes: rng.chance(0.25),
            isOwnerValid: allReadersRight ? true : rng.chance(0.95),
            hearsOthers: truth.acoustic == .ownerAndStrangerOverlap || truth.acoustic == .ownerAndStrangerSeparate,
            halfCleanedLikeness: truth.language == .strangerOnly ? 0.15 : 0.65,
            halfCleanedLockRows: lockRows
        )
        return (cl, realism)
    }

    // MARK: - Whisper Builder

    private static func buildWhisper(
        truth: TakeTruth,
        v51Whole: ASRReplyScript,
        allReadersRight: Bool,
        rng: inout SeededRNG
    ) -> (WhisperScript, RealismTier) {
        var realism = truth.realism
        let stepCount = max(25, Int((truth.durationSeconds / 0.08).rounded(.up)))

        // R2 scenario on streamed refusal take: ONLY the refused stretch has high whisper/spoken likeness!
        if !truth.refusedSampleRanges.isEmpty {
            if allReadersRight {
                // When allReadersRight on a streamed refusal take: only allowed owner stretch has whisper likeness.
                let hasOwnerPrefix = !truth.ownerWords.isEmpty
                let steps = (0..<stepCount).map { i -> WhisperMode.Step in
                    let sample = i * 1_280
                    let inRefused = truth.refusedSampleRanges.contains { $0.contains(sample) }
                    let ownerHere = hasOwnerPrefix && !inRefused
                    return WhisperMode.Step(
                        spokenLong: ownerHere ? 0.12 : 0.02,
                        whisperedLong: ownerHere ? 0.48 : 0.02,
                        loudness: ownerHere ? 0.9 : 0.1,
                        isVoiced: true
                    )
                }
                return (
                    WhisperScript(
                        steps: steps,
                        spokenWholeSimilarity: hasOwnerPrefix ? 0.35 : 0.02,
                        ordinaryRetry: nil,
                        onControllerDirectly: false
                    ),
                    realism
                )
            }
            // Mode 2 (partially timed ordinary retry R1a) requires owner speech in the allowed prefix;
            // on empty-owner-prefix takes, use mode 0 or 1 (refused-only whisper/spoken proof R2)!
            let mode = truth.ownerWords.isEmpty ? rng.nextInt(in: 0..<2) : rng.nextInt(in: 0..<3)
            let steps = (0..<stepCount).map { i -> WhisperMode.Step in
                let sample = i * 1_280
                let inRefused = truth.refusedSampleRanges.contains { $0.contains(sample) }
                switch mode {
                case 0:
                    // Strong whisper match ONLY in refused stretch!
                    return WhisperMode.Step(
                        spokenLong: 0.02,
                        whisperedLong: inRefused ? 0.62 : 0.02,
                        loudness: inRefused ? 1.0 : 0.0,
                        isVoiced: true
                    )
                case 1:
                    // Strong spoken + whisper match ONLY in refused stretch (ordinary retry R2!)
                    return WhisperMode.Step(
                        spokenLong: inRefused ? 0.32 : 0.02,
                        whisperedLong: inRefused ? 0.55 : 0.02,
                        loudness: inRefused ? 1.0 : 0.0,
                        isVoiced: true
                    )
                default:
                    // Strong whisper everywhere + partially timed ordinary retry (R1a!)
                    return WhisperMode.Step(
                        spokenLong: 0.35,
                        whisperedLong: 0.65,
                        loudness: Float(i) / Float(max(1, stepCount)),
                        isVoiced: true
                    )
                }
            }
            let ordinary: ASRReplyScript?
            if mode == 1 {
                let text = truth.language == .russian ? "Отправь синий пакет" : "Mail the blue parcel"
                ordinary = makeUniformReply(text, locked: true, offset: 1.0)
            } else if mode == 2 {
                // R1a: partially timed ordinary retry!
                let ownerPart = makeUniformReply("Move the amber chair", locked: true, offset: 1.0)
                let strangerText = truth.refusedStrangerWords.map(\.text).joined(separator: " ")
                ordinary = ASRReplyScript(
                    text: ownerPart.text + (strangerText.isEmpty ? "" : " " + strangerText),
                    words: ownerPart.words,
                    usedSpeakerConditioning: true,
                    timingCoverage: .partialPrefix
                )
                realism = max(realism, .contrived)
            } else {
                ordinary = nil
            }
            return (
                WhisperScript(
                    steps: steps,
                    spokenWholeSimilarity: mode == 2 ? 0.65 : 0.02,
                    ordinaryRetry: ordinary,
                    onControllerDirectly: mode != 0
                ),
                realism
            )
        }

        // Standard owner whisper vs stranger whisper
        let isOwnerWhisper = truth.acoustic == .ownerWhispered
        let steps = (0..<stepCount).map { i -> WhisperMode.Step in
            WhisperMode.Step(
                spokenLong: isOwnerWhisper ? 0.12 : 0.04,
                whisperedLong: isOwnerWhisper ? 0.48 : 0.18,
                loudness: Float(i) / Float(max(1, stepCount)),
                isVoiced: true
            )
        }
        let ownerText = truth.ownerWords.map(\.text).joined(separator: " ")
        let ordinary: ASRReplyScript? = isOwnerWhisper && !ownerText.isEmpty
            ? makeUniformReply(ownerText, locked: true)
            : nil
        return (
            WhisperScript(
                steps: steps,
                spokenWholeSimilarity: isOwnerWhisper ? 0.45 : 0.05,
                ordinaryRetry: ordinary,
                onControllerDirectly: false
            ),
            realism
        )
    }

    // MARK: - Camera Builder

    private static func buildCamera(
        truth: TakeTruth,
        lockRows: [Float],
        allReadersRight: Bool,
        rng: inout SeededRNG
    ) -> (CameraScript, RealismTier) {
        let ownerText = truth.ownerWords.map(\.text).joined(separator: " ")
        let believed = allReadersRight || rng.chance(0.65)
        let score: Float = believed ? 1.8 : (rng.chance(0.5) ? 0.1 : -0.9)
        let eyesText: String? = ownerText.isEmpty ? "" : ownerText
        let lipsText: String? = ownerText.isEmpty ? "" : ownerText
        let cam = CameraScript(
            guardScore: score,
            faces: 25,
            eyesText: eyesText,
            hisText: ownerText.isEmpty ? "" : ownerText,
            everybodyText: truth.words.map(\.text).joined(separator: " "),
            lipsText: lipsText,
            mouthMatch: ownerText.isEmpty ? 0.0 : 0.85,
            lockRows: lockRows
        )
        return (cam, truth.realism)
    }

    // MARK: - Utilities

    private static func enforceMonotonicTimestamps(_ words: inout [ScriptWord]) {
        guard words.count >= 2 else { return }
        for i in 1..<words.count {
            let minStart = words[i - 1].start + 0.04
            if words[i].start < minStart {
                let dur = max(0.08, words[i].end - words[i].start)
                words[i].start = max(words[i - 1].end + 0.02, minStart)
                words[i].end = words[i].start + dur
            }
            if words[i - 1].end > words[i].start - 0.01 {
                words[i - 1].end = max(words[i - 1].start + 0.06, words[i].start - 0.01)
            }
        }
    }

    private static func makeUniformReply(
        _ text: String,
        locked: Bool,
        offset: Double = 0.0,
        step: Double = 0.4
    ) -> ASRReplyScript {
        let words = text.split(separator: " ").enumerated().map { idx, tok in
            let s = offset + Double(idx) * step
            return ScriptWord(String(tok), s, s + 0.3, confidence: 0.9)
        }
        return ASRReplyScript(text: text, words: words, usedSpeakerConditioning: locked)
    }

    private static func spellDigits(_ digits: String, isRu: Bool) -> [String] {
        let table = isRu ? ruDigitWord : enDigitWord
        return digits.compactMap { ch -> String? in
            guard let d = ch.wholeNumberValue, (0...9).contains(d) else { return nil }
            return table[d]
        }
    }

    private static func spellYearEnglish(_ year: String) -> [String]? {
        switch year {
        case "2024": return ["twenty", "twenty", "four"]
        case "2025": return ["twenty", "twenty", "five"]
        case "2019": return ["twenty", "nineteen"]
        case "2030": return ["twenty", "thirty"]
        case "1998": return ["nineteen", "ninety", "eight"]
        default: return nil
        }
    }
}
