import Foundation

/// A take the first recognizer has written, on its way through the second one.
struct SecondHearing: Sendable {
    /// The first one's text, with its paragraphs marked, and its words.
    let text: String
    let words: [ASRResult.Word]
    let samples: [Float]
    /// How the first one read the take, piece by piece.
    let stretches: [TakeStretch]
    /// What the second one has read while the person spoke.
    let early: EarlyReadings<String>?
    var source: SecondEarSource
    /// Whether the first one heard all of it through the person's voice.
    let isLocked: Bool
    let pipeline: any TextProcessing
    var scorer: AcousticSpanScorer?
    /// Another reading has replaced the sound the first one could compare with.
    var displaced: Bool
    /// Only where the sound cleaner looked at the take.
    let cleaning: CleanedHearing?
    /// The half cleaned take, for the second one where it leads; see
    /// `VoiceCleanerTakeRunning.halfCleaned`.
    var halfCleaned: (@Sendable () async -> HalfCleanedTake?)?
    /// The second one at work on it, where it writes English and has begun.
    var writing: EnglishWriting?
    /// From when on a person has waited for the second one alone, where that was
    /// before it is asked for its text.
    var since: ContinuousClock.Instant?
    /// Shared post-key-up deadline when overlapped unbroken streaming is active.
    /// Nil when the switch is off (preserving today's budgets verbatim).
    var postKeyUpDeadline: ContinuousClock.Instant? = nil
    /// The first one's text with its names checked, once an English take has got that far.
    let original = MeasurementBox<TextPipeline.Run>()
    /// Stretches Voice Lock let nothing through of when read once more.
    /// The first one has no words there, and no helper brings them back.
    var refused: RefusedSound = .none

    struct Outcome: Sendable {
        var run: TextPipeline.Run
        /// The words before cleanup, where they aren't the first one's.
        var written: (text: String, words: [ASRResult.Word])?
        /// Nothing where the second one wasn't asked.
        var report: SecondEarReport?
        /// Voice Lock found nobody but strangers in the take.
        var isSomebodyElse = false
        /// The helper explicitly heard silence and the first reader timed
        /// a lone word in steady room noise. No stranger was identified.
        var isSteadyRoom = false
        var shouldWithhold: Bool { isSomebodyElse || isSteadyRoom }
        /// Nothing where the half cleaned take wasn't asked for.
        var halfCleaned: HalfCleanedUse?
        /// The original run, if accepting this answer still needs the mix's owner.
        var beforeMix: TextPipeline.Run?
    }

    var length: Duration { .seconds(Double(samples.count) / 16_000) }
}

/// What came of asking for the half cleaned take.
struct HalfCleanedUse: Sendable {
    let waited: Duration
    let isLate: Bool
    /// Whether the text was read from it.
    var isUsed = false
}

/// What a take the sound cleaner looked at brings along.
struct CleanedHearing: Sendable {
    let scope: TakeScope
    /// The text after cleanup, ready to paste when that limit is not kept.
    let prepared: TextPipeline.Run
    /// Whether the text was read from the cleaned sound.
    let isUsed: Bool
    /// Where that was done with what the camera saw of the mouth.
    var lips: CleanedTakeReading.Lips?
}

extension DictationController {
    /// Whether the second one, once taught the person's voice, leads such a take.
    static func mayLead(
        _ source: SecondEarSource?, text: String, words: [ASRResult.Word], samples: Int, isLocked: Bool,
        early: EarlyReadings<String>?
    ) -> Bool {
        guard isLocked, let source, source.leading != nil,
              samples <= LeadingEarSource.longestTake || early?.leading?.hasBegun == true else { return false }
        return source.language(of: text) == .russian && (LeadingEar.isFor(words) || MixedEar.isMixed(words))
    }

    /// The take as it is written with the second recognizer's help.
    ///
    /// Where it may lead, it leads. Everywhere else, and whenever anything about
    /// that goes wrong, it respells words the first one was unsure of, in what
    /// is left of the time a person waits for it. Only an English take that it was
    /// asked to write stays as the first one has it (`firstStands`).
    static func hearAgain(_ take: SecondHearing) async -> SecondHearing.Outcome {
        guard let scope = take.source.scope else { return await secondReading(take) }
        if let result = await scope.inTime({ await secondReading(take) }) { return result }
        let original = take.original.get()
        // The helper can have finished before a slow lip reading used up the clock.
        var take = take
        take.displaced = take.displaced || take.scorer != nil
        take.scorer = nil
        if scope.isAlive, let writing = take.writing, writing.isAccepted,
           let ready = await leadEnglish(take, by: writing, until: scope.clock.now) { return ready }
        if let original { return .init(run: original) }
        return .init(run: await processed(take))
    }

    private static func secondReading(_ take: SecondHearing) async -> SecondHearing.Outcome {
        var take = take
        let asked = take.source.scope?.clock.now ?? .now
        // A whispered take has its own rule, and the cleaner leaves it alone and
        // says so before it begins.
        if take.isLocked, take.cleaning == nil, let whisperVoice = take.source.whisperVoice,
           take.samples.count <= longestWhisper,
           let outcome = await whisperLead(take, by: whisperVoice, startedAt: asked) {
            take.writing?.cancel()
            take.early?.english?.cancel()
            return outcome
        }
        // The second one has its chance first. Where the lips have read the take, it
        // is held against their words, and those stand where it is refused.
        let lips = take.cleaning?.lips
        if let leading = take.source.leadingEnglish, let writing = writing(of: take) {
            let patient = (take.since ?? asked) + leading.patience
            // Also where the first one read the take in pieces: less is left to read
            // then, and what is left has the time it always had.
            let end = min(patient, take.source.scope?.end ?? patient)
            // It is waited for no longer than any helper of so short a take.
            let own = asked + take.source.limit(take.samples.count)
            let answer = take.samples.count <= SecondEarSource.longestTake ? min(end, own) : end
            if let led = await leadEnglish(take, by: writing, until: end, answering: answer) { return led }
            if lips == nil, take.source.language(of: take.text) == .english,
               let isInTime = writing.fallback(isLocked: take.isLocked).firstStandsInTime {
                return await firstStands(take, startedAt: asked, isInTime: isInTime, lock: writing.knownLock)
            }
            // One limit for all that the second one does.
            take.source.limit = { _ in max(.zero, ContinuousClock.now.duration(to: answer)) }
        }
        take.writing?.cancel()
        take.early?.english?.cancel()
        return lips == nil ? await hearAsToday(take, startedAt: asked) : .init(run: await processed(take))
    }

    /// An English take the second one was asked to write, and its text isn't the
    /// person's or came too late: the first one's stands, and nobody waits for more.
    ///
    /// Single words are not checked there. On 90 practice takes that were refused,
    /// most of them with a stranger over the person, the check mended 6 words and
    /// broke 10.
    private static func firstStands(
        _ take: SecondHearing, startedAt asked: ContinuousClock.Instant, isInTime: Bool, lock: [Float] = []
    ) async -> SecondHearing.Outcome {
        take.early?.english?.cancel()
        let report = SecondEarReport(
            language: .english, audio: take.length, waited: asked.duration(to: .now), answered: isInTime, changes: 0
        )
        if take.isLocked, lock.count >= 4 {
            let kept = TaughtEnglish.withoutClearStrangers(take.words, lock: lock)
            if kept.count < take.words.count {
                if kept.isEmpty {
                    let original: TextPipeline.Run
                    if let cached = take.original.get() { original = cached } else { original = await processed(take) }
                    return .init(run: original, report: report, isSomebodyElse: true)
                }
                let text = ParagraphBreaks.mark(kept.map(\.text).joined(separator: " "), words: kept)
                let run = await processed(text, words: kept, by: take.pipeline, scorer: take.scorer, displaced: take.displaced)
                return .init(run: run, written: (text, kept), report: report)
            }
        }
        if let original = take.original.get() { return .init(run: original, report: report) }
        return .init(run: await processed(take), report: report)
    }

    /// The take where nobody writes it for a reader.
    private static func hearAsToday(
        _ take: SecondHearing, startedAt asked: ContinuousClock.Instant
    ) async -> SecondHearing.Outcome {
        var first: TextPipeline.Run?
        var heard: String?
        var wasAsked = false
        var halfCleaned: HalfCleanedUse?
        if let leading = take.source.leading, take.cleaning == nil, mayLead(
            take.source, text: take.text, words: take.words, samples: take.samples.count, isLocked: take.isLocked,
            early: take.early
        ) {
            let isShort = take.samples.count <= LeadingEarSource.longestTake
                && !(take.postKeyUpDeadline != nil && take.early?.leading?.hasBegun == true)
            let led = isShort ? await lead(take, by: leading) : await leadParts(take, by: leading)
            if var outcome = led.outcome {
                outcome.report = SecondEarReport(
                    language: .russian, audio: take.length, waited: asked.duration(to: .now), answered: true,
                    changes: outcome.report?.changes ?? 0, decided: outcome.report?.decided, led: led.reason,
                    numbersLeftOut: led.numbersLeftOut
                )
                outcome.halfCleaned = led.halfCleaned
                if led.halfCleaned?.isUsed == true { outcome.beforeMix = led.first }
                return outcome
            }
            (first, heard, wasAsked, halfCleaned) = (led.first, led.heard, led.wasAsked, led.halfCleaned)
        }
        let boundedSource: SecondEarSource
        if let budgetEnd = take.postKeyUpDeadline {
            var capped = take.source
            capped.limit = { [limit = take.source.limit] count in
                min(limit(count), max(.zero, ContinuousClock.now.duration(to: budgetEnd)))
            }
            boundedSource = capped
        } else {
            boundedSource = take.source
        }
        let door = SecondReadingDoor(take.refused)
        guard let language = boundedSource.language(
            of: take.text, stretches: take.stretches, samples: take.samples, early: take.early,
            cleaned: take.cleaning?.isUsed == true
        ), door.allowsAll(of: take.samples.indices) else {
            if !door.allowsAll(of: take.samples.indices) { take.early?.cancel() }
            guard let first else { return .init(run: await processed(take)) }
            return .init(run: first, halfCleaned: halfCleaned)
        }
        if first != nil {
            if !wasAsked { heard = await boundedSource.after(asked.duration(to: .now)).heard(
                in: take.samples, language: language, stretches: take.stretches, early: take.early,
                door: door, heard: take.samples.indices
            ) }
        } else {
            async let answer = boundedSource.heard(
                in: take.samples, language: language, stretches: take.stretches, early: take.early,
                cleaned: take.cleaning?.isUsed == true, door: door, heard: take.samples.indices
            )
            first = await processed(take)
            heard = await answer
        }
        guard let first else { return .init(run: await processed(take)) }
        var outcome = await respelled(take, first: first, heard: heard, language: language, by: boundedSource)
        outcome.report = SecondEarReport(
            language: language, audio: take.length, waited: asked.duration(to: .now), answered: heard != nil,
            changes: outcome.report?.changes ?? 0, decided: outcome.report?.decided
        )
        return outcome
    }

    static func processed(_ take: SecondHearing) async -> TextPipeline.Run {
        await processed(
            take.text, words: take.words, by: take.pipeline, scorer: take.scorer, displaced: take.displaced,
            cleaning: take.cleaning
        )
    }

    /// The text pipeline. A take the cleaner looked at has its run already, and
    /// only its names still ask the sound, if there is time.
    static func processed(
        _ text: String, words: [ASRResult.Word], by pipeline: any TextProcessing,
        scorer: AcousticSpanScorer?, displaced: Bool, cleaning: CleanedHearing?
    ) async -> TextPipeline.Run {
        guard let cleaning else {
            return await processed(text, words: words, by: pipeline, scorer: scorer, displaced: displaced)
        }
        guard scorer != nil, !words.isEmpty else { return cleaning.prepared }
        return await cleaning.scope.inTime {
            runPipeline(text, words: words, by: pipeline, scorer: scorer, displaced: displaced)
        } ?? cleaning.prepared
    }

    // MARK: - The second one respells

    /// The first one's take with the second one's spelling, where the rule of
    /// `SecondEar` has any and the respelled take may stand in for the first.
    private static func respelled(
        _ take: SecondHearing, first: TextPipeline.Run, heard: String?, language: SecondEar.Language,
        by source: SecondEarSource
    ) async -> SecondHearing.Outcome {
        var result = SecondHearing.Outcome(run: first)
        guard let heard else { return result }
        var decided: Duration?
        var changes = 0
        let answer = await respelled(
            take.text, words: take.words, heard: heard, language: language,
            afterDictionary: first.provenance.afterDictionary, samples: take.samples.count,
            scorer: take.scorer, by: source, cleaning: take.cleaning
        )
        decided = answer.decided
        if let outcome = answer.outcome {
            let respelled: TextPipeline.Run?
            if let cleaning = take.cleaning {
                // Comparing the runs is optional too, even on a long take.
                respelled = await cleaning.scope.inTime {
                    let respelled = runPipeline(
                        outcome.text, words: outcome.words, by: take.pipeline, scorer: take.scorer, displaced: take.displaced
                    )
                    let secondRun = take.pipeline.run(source.prepared(heard))
                    return SecondEarSource.mayReplace(first, of: take.text, by: respelled, from: secondRun) ? respelled : nil
                }
            } else {
                let candidate = await processed(
                    outcome.text, words: outcome.words, by: take.pipeline, scorer: take.scorer, displaced: take.displaced
                )
                let secondRun = await processed(
                    source.prepared(heard), words: [], by: take.pipeline, scorer: nil, displaced: false
                )
                respelled = SecondEarSource.mayReplace(first, of: take.text, by: candidate, from: secondRun)
                    ? candidate : nil
            }
            if let respelled {
                result.run = respelled
                result.written = (outcome.text, outcome.words)
                changes = outcome.changes.count
            }
        }
        result.report = SecondEarReport(
            language: language, audio: take.length, waited: .zero, answered: true, changes: changes, decided: decided
        )
        return result
    }

    /// `SecondEarSource.respelled`, off the main thread where the first
    /// recognizer is the judge: its scores wait for the engine. `decided` is
    /// how long that took.
    private static func respelled(
        _ text: String, words: [ASRResult.Word], heard: String, language: SecondEar.Language,
        afterDictionary: String, samples: Int, scorer: AcousticSpanScorer?, by secondEar: SecondEarSource,
        cleaning: CleanedHearing?
    ) async -> (outcome: SecondEar.Outcome?, decided: Duration?) {
        let respell: @Sendable () -> SecondEar.Outcome? = {
            secondEar.respelled(
                text, words: words, heard: heard, language: language,
                afterDictionary: afterDictionary, samples: samples, scorer: scorer
            )
        }
        let isScored = secondEar.asksTheVoice.contains(language) && scorer != nil
        let began = ContinuousClock.now
        if let cleaning {
            let outcome = await cleaning.scope.inTime { respell() }
            return (outcome, isScored ? began.duration(to: .now) : nil)
        }
        guard isScored else { return (respell(), nil) }
        let outcome = await Task.detached(priority: .userInitiated, operation: respell).value
        return (outcome, began.duration(to: .now))
    }

    // MARK: - The second one leads

    /// What came of a take the second one was asked to lead.
    private struct Led {
        /// The first one's take after cleanup.
        let first: TextPipeline.Run
        /// What the second one hears without the Lock, where that was asked.
        var heard: String?
        var wasAsked = false
        /// Nothing where the take is written the other way.
        var outcome: SecondHearing.Outcome?
        var reason: LeadingEar.Reason?
        var numbersLeftOut = 0
        var halfCleaned: HalfCleanedUse?
    }

    /// The take by the rule of `LeadingEar`.
    ///
    /// In noise the second one reads once, with the Lock. In a quiet place it
    /// reads twice, first without: that text is what the rule prefers there. If
    /// the reading with the Lock is late, a short take still has half of its
    /// time for the other way.
    ///
    /// It reads the take as it was recorded, unless somebody else is heard over the
    /// person: then the half cleaned one. That was counted on people nobody had
    /// used: a gain with a stranger over the person, none for certain in a loud
    /// room, and everybody waited for the cleaner. All else about the rule stays
    /// with the recorded take: the first one's words, the Lock's numbers and
    /// today's text.
    ///
    /// A take in two languages goes on to `mixed` with what was heard.
    private static func lead(_ take: SecondHearing, by leading: LeadingEarSource) async -> Led {
        let source = take.source, samples = take.samples
        let limit = source.limit(min(samples.count, SecondEarSource.longestTake))
        let baseEnd = ContinuousClock.now + limit
        let end = take.postKeyUpDeadline.map { min(baseEnd, $0) } ?? baseEnd
        let hasOtherWay = samples.count <= SecondEarSource.longestTake
        let half = hasOtherWay ? min(ContinuousClock.now + limit / 2, end) : end

        let door = SecondReadingDoor(take.refused)
        async let firstRun: TextPipeline.Run = {
            if let existing = take.original.get() { return existing }
            return await processed(take)
        }()
        let voice = await inTime(half) {
            if door.allowsAll(of: samples.indices),
               let cached = await source.scope?.existingWhisperVoice(ranges: [samples.indices]),
               cached.lock.count >= 4 {
                return cached
            }
            return await leading.voice(samples)
        }
        let first = await firstRun
        var led = Led(first: first)
        // Where even the look at the voice is late, the Mac has no time for the
        // other way either.
        led.wasAsked = voice == nil && ContinuousClock.now >= half
        guard let voice, voice.lock.count >= 4,
              let standing = source.standing(
                  in: take.text, words: take.words, afterDictionary: first.provenance.afterDictionary
              ) else { return led }

        var today = SecondHearing.Outcome(run: first)
        let isQuiet = LeadingEar.isQuiet(door.allowedLock(voice.lock))
        // It may take half of the time there is for that reading. After that the
        // take is read as it was recorded.
        async let cleaned = halfCleaned(take, voice: voice, for: ContinuousClock.now.duration(to: isQuiet ? end : half) / 2)
        if isQuiet, let input = door.untimedInput(of: samples) {
            let quietStretches = input.heard == samples.indices
                ? take.stretches
                : door.clipped(take.stretches, to: input.heard, fallbackText: take.text)
            if let language = source.language(
                of: take.text, stretches: quietStretches, samples: input.samples, early: take.early
            ) {
                led.wasAsked = true
                led.heard = await source.after(limit - ContinuousClock.now.duration(to: end)).heard(
                    in: input.samples, language: language, stretches: quietStretches, early: take.early,
                    door: door, heard: input.heard
                )
                today = await respelled(take, first: first, heard: led.heard, language: language, by: source.judgedByEar)
            }
        }
        let rate = 16_000.0
        let pieces = LeadingEar.pieces(
            of: take.words, length: Double(samples.count) / rate,
            longest: Double(SecondEarSource.longestTake) / rate
        ).map { piece in
            let from = min(max(0, Int((piece.lowerBound * rate).rounded())), samples.count)
            return from..<max(from, min(Int((piece.upperBound * rate).rounded()), samples.count))
        }
        let (other, use) = await cleaned
        led.halfCleaned = use
        let sound = other ?? .init(samples: samples, voice: voice)
        let heard = await inTime(isQuiet ? end : half, { await leading.read(sound.samples, pieces, sound.voice) })
        guard !Task.isCancelled else { return led }
        guard var read = heard else {
            // A missing helper must never trim part of the first reading.
            // Refuse the whole take only on the original microphone evidence.
            if take.isLocked, LeadingEar.onlyStrangers(in: take.words, lock: voice.lock) {
                led.outcome = .init(run: first, isSomebodyElse: true)
                led.reason = .stranger
            }
            return led
        }
        // That sound alone never says that the person was silent.
        var usedMix = other != nil
        if usedMix, !read.joined().contains(where: { SecondEar.hasRussianLetter($0.text) }) {
            guard let recorded = await inTime(isQuiet ? end : half, { await leading.read(samples, pieces, voice) }),
                  !Task.isCancelled else { return led }
            read = recorded
            usedMix = false
        }

        let words = take.words
        let allowedRead = read.map { door.admit(words: $0, heard: samples.indices) }
        let written = today.written ?? (take.text, words)
        let outcome = await Task.detached(priority: .userInitiated) {
            let second = LeadingEar.prepared(
                allowedRead.map { $0.map { word in
                    ASRResult.Word(
                        text: source.prepared(word.text), start: word.start, end: word.end, confidence: word.confidence
                    )
                } },
                by: words, keeping: standing
            )
            return LeadingEar.write(
                second: second, first: words, lock: voice.lock, today: written.text, todaysWords: written.words
            )
        }.value
        if ![.unlocked, .silence, .stranger].contains(outcome.reason),
           let mixed = await mixed(take, heard: allowedRead.flatMap(\.self), voice: voice, first: first, by: leading) {
            (led.outcome, led.reason) = (mixed, .mixed)
            led.halfCleaned?.isUsed = usedMix
            return led
        }
        guard LeadingEar.isFor(words) else { return led }
        switch outcome.reason {
        case .unlocked, .silence, .alone, .mixed:
            return led
        case .stranger:
            led.outcome = .init(run: first, isSomebodyElse: true)
            led.halfCleaned?.isUsed = usedMix
        case .quiet:
            led.outcome = today
        case .filled:
            led.outcome = .init(run: first)
        case .led, .repaired:
            guard let answer = await inPlace(outcome.text, outcome.words, insteadOf: first, in: take) else { return led }
            led.outcome = answer
            led.numbersLeftOut = outcome.numbersLeftOut
            led.halfCleaned?.isUsed = usedMix
        }
        led.reason = outcome.reason
        return led
    }

    /// A longer take by the rule of `LeadingParts`. All but its last part was read
    /// while the person spoke. For that one they wait no longer than
    /// `LeadingEarSource.patience`, in a quiet place not at all, and what isn't
    /// there by then stays the first one's.
    private static func leadParts(_ take: SecondHearing, by leading: LeadingEarSource) async -> Led {
        let source = take.source, samples = take.samples, words = take.words
        async let firstRun = processed(take)
        guard let early = take.early?.leading else { return Led(first: await firstRun) }
        let patience = early.isQuiet ? .zero : min(source.limit(SecondEarSource.longestTake), leading.patience)
        let baseEnd = ContinuousClock.now + patience
        let end = take.postKeyUpDeadline.map { min(baseEnd, $0) } ?? baseEnd
        defer { early.cancel() }
        early.close(keeping: take.stretches.flatMap { early.begun(in: $0.range) }, andRest: true)

        var stretches: [[LeadingParts.Part]] = []
        for stretch in take.stretches {
            var parts: [LeadingParts.Part] = [], next = stretch.range.lowerBound
            for part in early.begun(in: stretch.range) where part.lowerBound >= next {
                if next < part.lowerBound { parts.append(.init(range: next..<part.lowerBound, heard: nil)) }
                let heard = early.progress(of: part).isDone
                    ? await early.reading(of: part) : await inTime(end) { await early.reading(of: part) }
                parts.append(.init(range: part, heard: heard))
                next = part.upperBound
            }
            let rest = next..<stretch.range.upperBound
            let left = rest.lowerBound - stretch.range.lowerBound, usual = min(LeadingEarSource.overlap, left)
            // Read in pieces, the last one may have begun earlier.
            let before = early.before(rest: rest).flatMap { usual...left ~= $0 ? $0 : nil } ?? usual
            // In less than two seconds there are too few words to go by.
            if stretch == take.stretches.last, !rest.isEmpty, before + rest.count >= SecondEarSource.shortestRest,
               rest.count <= SecondEarSource.longestTake, source.language(of: stretch.text) == .russian {
                let first = words.within(rest)
                let sound = Array(samples[rest.lowerBound - before..<rest.upperBound])
                // Begun at the key, it was read with the pauses. That is the same
                // where the first one has written no long one.
                func pieces(_ first: [ASRResult.Word]) -> [Range<Int>] {
                    LeadingEarSource.pieces(of: sound.count, after: before, knowing: first)
                }
                let heard: LeadingEarSource.Part?
                let keepBegunRest = early.hasBegunRest(rest, after: before)
                    && (pieces(first) == pieces([]) || take.postKeyUpDeadline != nil)
                if keepBegunRest {
                    heard = early.progress(of: rest).isDone
                        ? await early.reading(of: rest) : await inTime(end) { await early.reading(of: rest) }
                } else {
                    early.cancel()
                    heard = await inTime(end) { await leading.part(sound, after: before, knowing: first) }
                }
                parts.append(.init(range: rest, heard: heard))
            }
            stretches.append(parts)
        }

        let first = await firstRun
        var led = Led(first: first)
        guard !Task.isCancelled, let standing = source.standing(
            in: take.text, words: words, afterDictionary: first.provenance.afterDictionary
        ) else { return led }
        let door = SecondReadingDoor(take.refused)
        let allowedStretches: [[LeadingParts.Part]] = door.isOpen ? stretches : stretches.map { parts in
            parts.map { part in
                guard let heard = part.heard else { return part }
                let pieces = heard.pieces.map { piece in
                    door.admit(words: piece.shifted(by: part.range.lowerBound), heard: samples.indices)
                        .shifted(by: -part.range.lowerBound)
                }
                return LeadingParts.Part(range: part.range, heard: .init(pieces: pieces, lock: heard.lock))
            }
        }
        let written = await Task.detached(priority: .userInitiated) { [allowedStretches] in
            LeadingParts.write(allowedStretches, first: words, keeping: standing, spelled: source.prepared)
        }.value
        guard let written else { return led }
        led.outcome = written.words.isEmpty
            ? .init(run: first, isSomebodyElse: true)
            : await inPlace(written.text, written.words, insteadOf: first, in: take)
        if led.outcome != nil { (led.reason, led.numbersLeftOut) = (written.reason, written.numbersLeftOut) }
        return led
    }

    nonisolated static func inTime<T: Sendable>(
        _ end: ContinuousClock.Instant, _ ask: @escaping @Sendable () async -> T?
    ) async -> T? {
        let left = ContinuousClock.now.duration(to: end)
        guard left > .zero, let answer = try? await withTranscriptionDeadline(left, operation: ask),
              ContinuousClock.now < end else { return nil }
        return answer
    }

    /// The take in these words, or nothing where they would not do for the person
    /// what the first one's do.
    private static func inPlace(
        _ text: String, _ words: [ASRResult.Word], insteadOf first: TextPipeline.Run, in take: SecondHearing
    ) async -> SecondHearing.Outcome? {
        guard let kept = SecondReadingDoor(take.refused).admit(text: text, words: words, heard: take.samples.indices)
        else { return nil }
        let words = kept.words
        let text = ParagraphBreaks.mark(kept.text, words: words)
        let run = await processed(text, words: words, by: take.pipeline, scorer: take.scorer, displaced: take.displaced)
        // The same two in one paragraph each, where there are any.
        func unbroken(_ text: String, _ run: TextPipeline.Run) async -> TextPipeline.Run {
            guard text.contains(ParagraphBreaks.marker) else { return run }
            let flat = text.replacing(String(ParagraphBreaks.marker), with: " ")
            return await processed(flat, words: [], by: take.pipeline, scorer: nil, displaced: false)
        }
        let flat = (second: await unbroken(text, run), first: await unbroken(take.text, first))
        guard SecondEarSource.mayLead(run, insteadOf: first, of: take.text, unbroken: flat) else { return nil }
        return .init(run: run, written: (text, words))
    }

    /// A take in English and Russian by the rule of `MixedEar`: each stretch read
    /// alone, by the one for its language. Where a helper is missing, silent or
    /// late, the words that are known already stand there.
    ///
    /// Only such a take reads more than any other, and only it may keep the person
    /// waiting for one more limit. A take in which seconds of speech have no words
    /// is asked first whether it is one.
    private static func mixed(
        _ take: SecondHearing, heard: [ASRResult.Word], voice: LeadingEarSource.Voice, first: TextPipeline.Run,
        by leading: LeadingEarSource
    ) async -> SecondHearing.Outcome? {
        let source = take.source, samples = take.samples, words = take.words
        var mix = MixedEar(first: words, second: heard, lock: voice.lock, length: Double(samples.count) / 16_000)
        let isKnown = MixedEar.isMixed(words) || mix.isMixed, lost = mix.lost
        guard isKnown || !lost.isEmpty, let taught = source.keeping(
            in: take.text, words: words, afterDictionary: first.provenance.afterDictionary
        ) else { return nil }
        let end = ContinuousClock.now + source.limit(min(samples.count, SecondEarSource.longestTake))
        func cut(_ time: Range<TimeInterval>) -> Range<Int> {
            let from = min(max(0, Int((time.lowerBound * 16_000).rounded())), samples.count)
            return from..<max(from, min(Int((time.upperBound * 16_000).rounded()), samples.count))
        }
        let door = SecondReadingDoor(take.refused)
        func russian(_ times: [Range<TimeInterval>]) async -> [[ASRResult.Word]]? {
            let pieces = times.map(cut)
            guard !pieces.isEmpty, pieces.allSatisfy({ $0.count <= SecondEarSource.longestTake }) else { return nil }
            guard let heard = await inTime(end, { await leading.read(samples, pieces, voice) }) else { return nil }
            return heard.map { door.admit(words: $0, heard: samples.indices) }
        }

        if !isKnown {
            mix.fill(await russian(lost) ?? [])
            guard mix.isMixed else { return nil }
        }
        mix.fill(await russian(mix.holes) ?? [])
        guard mix.isMixed else { return nil }
        let stretches = mix.stretches
        var read = [[ASRResult.Word]?](repeating: nil, count: stretches.count)
        let asked = stretches.indices.filter {
            stretches[$0].needsReading && cut(stretches[$0].read).count <= SecondEarSource.longestTake
        }
        let ofRussian = asked.filter { stretches[$0].language == .russian }
        if let answer = await russian(ofRussian.map { stretches[$0].read }) {
            for (index, words) in zip(ofRussian, answer) { read[index] = words }
        }
        if let english = source.readers[.english], source.isEnglish(MixedEar.english(of: stretches)) {
            for index in asked where stretches[index].language == .english {
                let stretch = stretches[index]
                let range = cut(stretch.read)
                guard door.allowsAll(of: range) else { continue }
                let sound = Array(samples[range]), known = stretch.known.map(\.text).joined(separator: " ")
                guard let raw = await inTime(end, { await english(sound, known) }),
                      let text = door.admit(untimed: raw, heard: range) else { continue }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty,
                      !EnglishEyesRule.runaway(trimmed, seconds: Double(sound.count) / 16_000),
                      !EnglishEyesRule.loops(trimmed) else { continue }
                read[index] = MixedEar.timed(trimmed, like: stretch.first, in: stretch.time)
            }
        }
        guard !Task.isCancelled else { return nil }
        let count = read.count { $0?.isEmpty == false }
        let all = MixedEar.write(
            stretches, read: read, first: words, keeping: MixedEar.standing(taught, in: words, stretches)
        ).map {
            ASRResult.Word(text: source.prepared($0.text), start: $0.start, end: $0.end, confidence: $0.confidence)
        }
        guard var outcome = await inPlace(all.map(\.text).joined(separator: " "), all, insteadOf: first, in: take)
        else { return nil }
        outcome.report = SecondEarReport(
            language: .russian, audio: take.length, waited: .zero, answered: count > 0, changes: count
        )
        return outcome
    }

    /// The half cleaned take, where somebody else is heard over the person and if
    /// it comes within `limit`. A whispered take stays as it was recorded: the
    /// cleaner was never asked about whispers.
    private static func halfCleaned(
        _ take: SecondHearing, voice: LeadingEarSource.Voice, for limit: Duration
    ) async -> (sound: LeadingEarSource.Sound?, use: HalfCleanedUse?) {
        let door = SecondReadingDoor(take.refused)
        guard let ask = take.halfCleaned, limit > .zero, LeadingEar.isDrownedOut(door.allowedLock(voice.lock)),
              !WhisperMode.assess(hasWhisperedMark: true, steps: door.allowedWhisperSteps(voice.whisperSteps)).isActive
        else { return (nil, nil) }
        let asked = ContinuousClock.now
        let sound = (try? await withTranscriptionDeadline(limit, operation: ask))?.sound
        let waited = asked.duration(to: .now)
        return (
            sound.flatMap { $0.samples.count == take.samples.count ? $0 : nil },
            HalfCleanedUse(waited: waited, isLate: waited >= limit)
        )
    }

    /// A take in which the first one hears nobody, although somebody speaks: the
    /// second one's words, by the rule of `LeadingEar`. Nothing where nobody but
    /// strangers spoke, or where they come too late.
    static func leadFromSilence(
        _ samples: [Float], by source: SecondEarSource, cleaner: any VoiceCleanerTakeRunning,
        refused: RefusedSound = .none
    ) async -> (text: String, words: [ASRResult.Word], report: SecondEarReport)? {
        let door = SecondReadingDoor(refused)
        guard door.hasAllowedSound(in: samples.indices),
              let leading = source.leading, samples.count <= LeadingEarSource.longestTake else { return nil }
        let asked = ContinuousClock.now
        let limit = source.limit(min(samples.count, SecondEarSource.longestTake)), end = asked + limit
        let scope = source.scope ?? TakeScope(end: end)
        guard let take = await scope.inTime(upTo: limit / 2, { await cleaner.halfCleaned(samples) }),
              LeadingEar.isPerson(take.likeness), let sound = take.sound, sound.samples.count == samples.count,
              !WhisperMode.assess(hasWhisperedMark: true, steps: door.allowedWhisperSteps(sound.voice.whisperSteps)).isActive
        else { return nil }
        let pieces = stride(from: 0, to: samples.count, by: SecondEarSource.longestTake).map {
            $0..<min($0 + SecondEarSource.longestTake, samples.count)
        }
        guard let read = await scope.inTime(upTo: ContinuousClock.now.duration(to: end), {
            await leading.read(sound.samples, pieces, sound.voice)
        }),
              !Task.isCancelled else { return nil }
        let all = LeadingEar.prepared(read.map { $0.map { word in
            ASRResult.Word(text: source.prepared(word.text), start: word.start, end: word.end, confidence: word.confidence)
        } }, by: [], keeping: [])
        let words = door.admit(words: all, heard: samples.indices)
        let text = words.map(\.text).joined(separator: " ")
        // It writes English in Latin letters, and that is not its language.
        guard spokenLanguage(of: text, source: source) == .russian else { return nil }
        return (text, words, SecondEarReport(
            language: .russian, audio: .seconds(Double(samples.count) / 16_000), waited: asked.duration(to: .now),
            answered: true, changes: words.count, led: .alone
        ))
    }

    /// The person's English words in a take in which the first one heard nobody, by the
    /// rule of `BlankTake`. Nothing would be written without them, so the person waits
    /// for them as long as for anything else after the key. Beside somebody louder that
    /// needs the cleaner, for a whisper it doesn't.
    static func englishFromSilence(
        _ samples: [Float], by source: SecondEarSource, cleaner: (any VoiceCleanerTakeRunning)?,
        refused: RefusedSound = .none
    ) async -> (text: String, report: SecondEarReport)? {
        guard let scope = source.scope, scope.expectsEnglish, let leading = source.leadingEnglish,
              !samples.isEmpty, SecondReadingDoor(refused).allowsAll(of: samples.indices) else { return nil }
        let asked = ContinuousClock.now, seconds = Double(samples.count) / 16_000
        @Sendable func his(_ sound: [Float], _ whom: LeadingEarSource.Voice) async -> String? {
            guard !Task.isCancelled, let text = await leading.readAnyway(sound, "", .known(whom)),
                  !Task.isCancelled, EnglishEyesRule.says(text, seconds: seconds) else { return nil }
            return text
        }
        let isWhisperTaught = source.whisperVoice != nil
        let text: String? = await scope.inTime {
            guard samples.count <= SecondEarSource.longestTake else { return nil }
            let resolvedVoice: LeadingEarSource.Voice?
            if let cached = await scope.existingWhisperVoice(ranges: [samples.indices]),
               !cached.mark.isEmpty, cached.lock.count >= 4 {
                resolvedVoice = cached
            } else {
                resolvedVoice = await leading.voice?(samples)
            }
            guard let voice = resolvedVoice,
                  !voice.mark.isEmpty, !Task.isCancelled else { return nil }
            let mixedVoices = BlankTake.mayHoldThePerson(voice) && TaughtEnglish.hearsOthers(voice)
            if let cleaner, mixedVoices {
                let mixed = await cleaner.mix(samples) ?? samples
                if let whom = mixed == samples ? voice : await leading.voice?(mixed), let text = await his(mixed, whom),
                   let loudest = await leading.readAnyway(samples, "", nil), !Task.isCancelled,
                   BlankTake.isThePersons(text, beside: loudest) {
                    // A rejected cleaned singleton must not fall through to
                    // the untaught-whisper retry and write the same word.
                    if TaughtEnglish.keys(of: loudest).isEmpty, BlankTake.isUnconfirmedWord(text, voice: voice) { return nil }
                    return text
                }
            }
            guard !isWhisperTaught, BlankTake.mayBeAWhisper(voice),
                  let original = await his(samples, voice) else { return nil }
            // With a competing voice the unseparated retry also needs
            // support. A lone whisper still gets the original reading.
            if mixedVoices, BlankTake.isUnconfirmedWord(original, voice: voice) { return nil }
            return original
        }
        guard let text, cleaner?.isOwnerValid != false else { return nil }
        return (text, SecondEarReport(
            language: .english, audio: .seconds(seconds), waited: asked.duration(to: .now),
            answered: true, changes: TaughtEnglish.keys(of: text).count, led: .alone
        ))
    }

    // MARK: - Whisper Mode

    /// Whether the owner whispers this take, as far as the whispered mark can
    /// tell in time on allowed sound alone.
    static func isWhispered(
        _ samples: [Float], by source: SecondEarSource?, refused: RefusedSound = .none, forReview: Bool = false
    ) async -> Bool {
        guard let source, let whisperVoice = source.whisperVoice,
              let voice = await wholeVoice(
                  of: samples, by: whisperVoice, for: source, refused: refused, forReview: forReview
              )
        else { return false }
        return WhisperMode.assess(hasWhisperedMark: true, steps: voice.whisperSteps).isActive
    }

    /// A comparison with the taught whisper can keep somebody else's words out.
    /// If that comparison ran out of time, leave the words in History too.
    func isSomebodyElsesWhisper(
        _ samples: [Float], by listener: LeadingEarSource.Listener?, in scope: TakeScope, refused: RefusedSound,
        retryUntil: ContinuousClock.Instant? = nil
    ) async -> Bool {
        guard let listener else { return false }
        if let voice = await Self.wholeVoice(
            of: samples, by: listener, in: scope, limit: Self.whisperPatience, refused: refused,
            forReview: retryUntil == nil
        ) {
            return WhisperMode.isUnlikeThePerson(voice.whisperSteps)
        }
        guard hasWhisperedVoiceMark?() != false, samples.count <= Self.longestWhisper else { return false }
        let door = SecondReadingDoor(refused)
        // Releasing the next key ends optional waits, including an unfinished voice check.
        // That take may already be gone. Give the check only the time left in the blank reading.
        guard let retryUntil, lastAdmission != scope.id, scope.isAlive, scope.remaining() == .zero else {
            return scope.whisperCheckTimedOut(ranges: door.allowedRanges(in: samples.indices))
        }
        let allowed = door.allowedAudio(in: samples)
        guard !allowed.isEmpty else { return false }
        let left = ContinuousClock.now.duration(to: retryUntil)
        guard left > .zero else { return true }
        do {
            let voice = try await withTranscriptionDeadline(left) { await listener(allowed) }
            return WhisperMode.isUnlikeThePerson(voice?.whisperSteps ?? [])
        } catch {
            return true
        }
    }

    /// Whether others talk in a take and the person doesn't: `OthersOnly`.
    static func holdsOnlyOthers(
        _ samples: [Float], heard text: String, own: Double, by source: SecondEarSource?, refused: RefusedSound
    ) async -> Bool {
        guard let source, let listener = source.whisperVoice ?? source.leadingEnglish?.voice,
              let voice = await wholeVoice(of: samples, by: listener, for: source, refused: refused, forReview: true)
        else { return false }
        return OthersOnly.holds(
            voice, samples: SecondReadingDoor(refused).allowedAudio(in: samples), own: own,
            isEnglish: source.language(of: text) == .english
        )
    }

    /// What the Lock knows of a take: found once, however many ask.
    private static func wholeVoice(
        of samples: [Float], by listener: @escaping LeadingEarSource.Listener, for source: SecondEarSource,
        refused: RefusedSound, forReview: Bool
    ) async -> LeadingEarSource.Voice? {
        await wholeVoice(
            of: samples, by: listener, in: source.scope ?? TakeScope(),
            limit: source.limit(min(samples.count, SecondEarSource.longestTake)), refused: refused,
            forReview: forReview
        )
    }

    private static func wholeVoice(
        of samples: [Float], by listener: @escaping LeadingEarSource.Listener, in scope: TakeScope,
        limit: Duration, refused: RefusedSound, forReview: Bool
    ) async -> LeadingEarSource.Voice? {
        let door = SecondReadingDoor(refused)
        let allowed = door.allowedAudio(in: samples)
        guard !allowed.isEmpty, samples.count <= longestWhisper else { return nil }
        let ranges = door.allowedRanges(in: samples.indices)
        let voice = await scope.whisperVoice(samples: allowed, ranges: ranges, limit: limit, by: listener)
        guard forReview, voice == nil else { return voice }
        return await scope.reviewVoice(samples: allowed, ranges: ranges, by: listener)
    }

    /// How long a person waits at most for the second model's words of a take that
    /// is known to be a whisper: late is better than wrong. Any other take keeps
    /// `SecondEarSource.limit`.
    nonisolated static let whisperPatience: Duration = .milliseconds(2_500)

    /// Voice 5.1 hears too little of a whisper to have a long one to itself, as
    /// it has a long Russian take.
    nonisolated static let longestWhisper = 120 * 16_000

    /// Evaluates `WhisperMode` on a locked take when the user has a whispered
    /// mark. Returns `nil` outside whisper mode (`!assessment.isActive`) so
    /// today's rules execute to the letter and an unlocked second model never
    /// leads outside whisper mode.
    private static func whisperLead(
        _ take: SecondHearing,
        by whisperVoice: @escaping LeadingEarSource.Listener,
        startedAt asked: ContinuousClock.Instant
    ) async -> SecondHearing.Outcome? {
        let source = take.source, samples = take.samples, door = SecondReadingDoor(take.refused)
        let allowedSamples = door.allowedAudio(in: samples)
        guard !allowedSamples.isEmpty else { return nil }
        let limit = source.limit(min(samples.count, SecondEarSource.longestTake))
        let scope = source.scope ?? TakeScope(end: asked + max(limit, whisperPatience))
        let end = asked + whisperPatience
        guard let voice = await scope.whisperVoice(
            samples: allowedSamples, ranges: door.allowedRanges(in: samples.indices), limit: limit, by: whisperVoice
        ), !voice.whisperSteps.isEmpty else { return nil }
        let assessment = WhisperMode.assess(hasWhisperedMark: true, steps: voice.whisperSteps)
        guard assessment.isActive else { return nil }

        func resolveFirst() async -> TextPipeline.Run {
            if let existing = take.original.get() { return existing }
            return await processed(take)
        }
        func keepingDialledSigns(_ text: String) -> String {
            LeadingEnglish.keepingDialledSigns(
                in: text, of: take.refused.allowedWords(take.words), length: Double(take.samples.count) / 16_000,
                untimed: take.refused.isEmpty ? take.text : nil
            )
        }

        let language = whisperedLanguage(of: take.text, source: source)
        if source.tongue != nil, language == .english, door.allowsAll(of: samples.indices) {
            // Both ask the same reader, so what it does for a voice stops here already.
            take.writing?.cancel(looksOn: true)
            take.early?.english?.cancel()
        }
        if let heard = await whisperedTongue(
            in: samples, first: take.text, voice: voice, source: source, scope: scope, until: end, door: door
        ) {
            take.writing?.cancel()
            take.early?.english?.cancel()
            let text = keepingDialledSigns(heard)
            // How many words stray letters make says nothing about the whisper.
            let isStray = source.tongue?.isStray(take.text) == true
            let source = isStray ? .second : WhisperMode.decide(
                hasWhisperedMark: true, steps: voice.whisperSteps, firstText: take.text, secondText: text
            ).source
            let report = SecondEarReport(
                language: .english, audio: take.length, waited: asked.duration(to: .now),
                answered: true, changes: source == .second ? 1 : 0, whisper: source
            )
            guard source == .second else { return SecondHearing.Outcome(run: await resolveFirst(), report: report) }
            let run = await processed(text, words: [], by: take.pipeline, scorer: nil, displaced: take.displaced)
            return SecondHearing.Outcome(run: run, written: (text, []), report: report)
        }

        guard let language,
              let chosen = WhisperMode.leader(
                  for: language,
                  hasEnglishScribe: source.readers[.english] != nil,
                  hasRussianTaughtEar: source.leading != nil,
                  hasRussianEar: source.aloneInRussian != nil
              ) else { return nil }
        if chosen != .russianTaughtEar, !door.allowsAll(of: samples.indices) { return nil }

        // Committed to whisper mode: stop competing English work before running the
        // whisper leader, keeping whisper `hearAhead` warm only for English.
        take.writing?.cancel(looksOn: chosen == .englishScribe)
        take.early?.english?.cancel()

        let ending = chosen == .russianTaughtEar && samples.count > SecondEarSource.longestTake
            ? MeasurementBox<Int>() : nil
        let secondText = await readWhisperLeader(
            chosen, samples: samples, heard: samples.indices, firstText: take.text, voice: voice,
            source: source, scope: scope, until: end, door: door, emptyEnding: ending
        )
        let decision = WhisperMode.decide(
            hasWhisperedMark: true,
            steps: voice.whisperSteps,
            firstText: take.text,
            secondText: secondText
        )
        let room = secondText == "" && decision.source == .first && !take.displaced
            && door.allowsAll(of: samples.indices)
            && take.words.count == 1 && WhisperMode.wordCount(of: take.text) == 1
            && BlankTake.isSteadyRoom(at: take.words[0], in: samples)
        let report = SecondEarReport(
            language: language, audio: take.length, waited: asked.duration(to: .now),
            answered: secondText != nil, changes: decision.source == .second ? 1 : 0,
            whisper: room ? .empty : decision.source
        )
        if room {
            // As for any suppression, keep the first reading for revocation.
            return SecondHearing.Outcome(run: await resolveFirst(), report: report, isSteadyRoom: true)
        }
        switch decision.source {
        case .today:
            return nil
        case .first, .empty:
            return SecondHearing.Outcome(run: await resolveFirst(), report: report)
        case .second:
            let text = report.language == .english ? keepingDialledSigns(decision.text) : decision.text
            let run = await processed(text, words: [], by: take.pipeline, scorer: nil, displaced: take.displaced)
            if let cut = ending?.get() {
                let first = await resolveFirst()
                if verifiedRussianEnding(take, after: cut, voice: voice, prefix: text, original: first, revised: run) {
                    let kept = SecondEarReport(
                        language: language, audio: take.length, waited: asked.duration(to: .now),
                        answered: true, changes: 0, whisper: .first
                    )
                    return SecondHearing.Outcome(run: first, report: kept)
                }
            }
            return SecondHearing.Outcome(run: run, written: (text, []), report: report)
        }
    }

    enum WhisperSilenceRecovery: Sendable, Equatable {
        case helper(text: String, language: SecondEar.Language, waited: Duration)
        case ordinary(text: String, words: [ASRResult.Word])
    }

    /// Handles a locked take where Voice 5.1 heard nothing and the profile has a
    /// whispered mark. The second model may speak ONLY if whisper mode is active.
    static func whisperFromSilence(
        samples: [Float],
        source: SecondEarSource,
        refused: RefusedSound = .none
    ) async -> (text: String, language: SecondEar.Language, waited: Duration)? {
        guard case let .helper(text, language, waited) = await whisperFromSilenceOrOrdinary(
            samples: samples,
            source: source,
            whisperVoice: nil,
            transcribeOrdinary: nil,
            refused: refused
        ) else { return nil }
        return (text, language, waited)
    }

    /// Reads the kept sound of a take in which nothing was heard, once the person has
    /// taught the whisper in it, by the same rule as a dictation, and nothing where it
    /// is no whisper of theirs. Nobody waits with the key in hand, so it may take `patience`.
    public static func taughtWhisper(
        in samples: [Float], by source: SecondEarSource, patience: Duration
    ) async -> String? {
        var source = source
        source.limit = { _ in patience }
        guard case let .helper(text, _, _) = await whisperFromSilenceOrOrdinary(
            samples: samples, source: source, transcribeOrdinary: nil, patience: patience
        ) else { return nil }
        return text
    }

    /// Handles a locked take where Voice 5.1 heard nothing and the profile has a
    /// whispered mark:
    /// 1. When whisper mode is active and the take <= 120 s, asks the whisper
    ///    helper first. A take that is not the owner's whisper was read as
    ///    ordinary speech already.
    /// 2. If whisper mode produced nothing (take > 120 s, no helper installed, or
    ///    helper gave nothing / timed out), asks `EmptyTakeFallback` whether the take fits
    ///    the owner by the ordinary spoken measure (`VoiceLockGate.theta`) before
    ///    running `transcribeOrdinary` (spoken-mark Voice 5.1). Stranger-only
    ///    takes stay empty and never invoke `transcribeOrdinary`.
    static func whisperFromSilenceOrOrdinary(
        samples: [Float],
        source: SecondEarSource?,
        whisperVoice: LeadingEarSource.Listener? = nil,
        scope: TakeScope? = nil,
        transcribeOrdinary: (@Sendable ([Float]) async throws -> ASRResult)?,
        refused: RefusedSound = .none,
        patience: Duration = whisperPatience
    ) async -> WhisperSilenceRecovery? {
        let door = SecondReadingDoor(refused)
        let allowedSamples = door.allowedAudio(in: samples)
        guard !allowedSamples.isEmpty, let voiceListener = source?.whisperVoice ?? whisperVoice else { return nil }
        let asked = ContinuousClock.now
        let limit = source?.limit(min(samples.count, SecondEarSource.longestTake)) ?? patience
        let scope = scope ?? source?.scope ?? TakeScope(end: asked + max(limit, patience))
        let allowedRanges = door.allowedRanges(in: samples.indices)
        guard let voice = await scope.whisperVoice(
            samples: allowedSamples, ranges: allowedRanges, limit: limit, by: voiceListener
        ), !voice.whisperSteps.isEmpty else { return nil }

        let assessment = WhisperMode.assess(hasWhisperedMark: true, steps: voice.whisperSteps)
        guard assessment.isActive else { return nil }

        if let source, let text = await whisperedTongue(
            in: samples, first: "", voice: voice, source: source, scope: scope, until: asked + patience, door: door
        ) {
            return .helper(text: text, language: .english, waited: asked.duration(to: .now))
        }
        if let source, samples.count <= longestWhisper {
            // Keep Russian first among readers that follow the owner. A blank from
            // one of them leaves the ordinary retry below, never a room-only helper.
            // Keep the plain bilingual fallback when neither reader follows a voice.
            let hasEnglish = source.readers[.english] != nil
            let taughtEnglish = hasEnglish && source.leadingEnglish?.followsVoices == true
            let taughtRussian = source.leading != nil
            let allowPlain = !taughtEnglish && !taughtRussian
            for language in [SecondEar.Language.russian, .english] {
                guard let chosen = WhisperMode.leader(
                    for: language,
                    hasEnglishScribe: taughtEnglish || (allowPlain && hasEnglish),
                    hasRussianTaughtEar: taughtRussian,
                    hasRussianEar: allowPlain && source.aloneInRussian != nil
                ) else { continue }
                let helperSamples: [Float]
                let helperHeard: Range<Int>
                let helperVoice: LeadingEarSource.Voice
                if chosen == .russianTaughtEar {
                    (helperSamples, helperHeard, helperVoice) = (samples, samples.indices, voice)
                } else {
                    guard let input = door.untimedInput(of: samples) else { continue }
                    (helperSamples, helperHeard) = (input.samples, input.heard)
                    if [input.heard] == allowedRanges {
                        helperVoice = voice
                    } else {
                        guard let prefixVoice = await scope.whisperVoice(
                            samples: input.samples, ranges: [input.heard], limit: limit, by: voiceListener
                        ), !prefixVoice.whisperSteps.isEmpty else { continue }
                        helperVoice = prefixVoice
                    }
                }
                guard WhisperMode.assess(hasWhisperedMark: true, steps: helperVoice.whisperSteps).isActive else { continue }
                guard let secondText = await readWhisperLeader(
                    chosen, samples: helperSamples, heard: helperHeard, firstText: "", voice: helperVoice,
                    source: source, scope: scope, until: asked + patience, door: door
                ), spokenLanguage(of: secondText, source: source) == language else { continue }
                let decision = WhisperMode.decide(
                    hasWhisperedMark: true,
                    steps: helperVoice.whisperSteps,
                    firstText: "",
                    secondText: secondText
                )
                if decision.source == .second, !decision.text.isEmpty {
                    return .helper(text: decision.text, language: language, waited: asked.duration(to: .now))
                }
            }
        }

        guard let transcribeOrdinary else { return nil }
        let evidence = EmptyTakeFallback.OwnerEvidence.fromWhisperSteps(
            voice.whisperSteps,
            wholeSpokenSimilarity: voice.spokenWholeSimilarity
        )
        guard EmptyTakeFallback.fitsOwner(evidence) else { return nil }
        guard let ordinary = await scope.inTime({ try? await transcribeOrdinary(samples) }),
              let allowed = door.admit(ordinary, heard: samples.indices) else { return nil }

        let decision = EmptyTakeFallback.decide(
            finalText: "",
            cause: .whisperMode,
            isVoiceLockOn: true,
            candidates: [
                .init(
                    kind: .ordinaryVoice51,
                    text: allowed.text,
                    words: allowed.words,
                    usedSpeakerConditioning: allowed.usedSpeakerConditioning,
                    ownerEvidence: evidence
                ),
            ]
        )
        guard decision.action == .useCandidate else { return nil }
        return .ordinary(text: decision.text, words: decision.words)
    }

    private static func spokenLanguage(of text: String, source: SecondEarSource) -> SecondEar.Language? {
        if let lang = source.language(of: text) { return lang }
        if SecondEar.asks(text), source.leading != nil || source.aloneInRussian != nil {
            return .russian
        }
        if source.readers[.english] != nil,
           !SecondEar.hasRussianLetter(text),
           text.unicodeScalars.contains(where: { ("a"..."z").contains($0) || ("A"..."Z").contains($0) }) {
            return .english
        }
        return nil
    }

    /// Whose second recognizer may write a whisper in place of `text`. The English one
    /// writes English whatever it hears, so any other text in Latin letters stays as it is.
    private static func whisperedLanguage(of text: String, source: SecondEarSource) -> SecondEar.Language? {
        let language = spokenLanguage(of: text, source: source)
        guard language == .english, source.language(of: text) != .english else { return language }
        return SecondEar.mayBeShortEnglish(text) ? .english : nil
    }

    /// The Russian helper heard an exact prefix, then an empty final piece. Never bring back
    /// an earlier extra word. Every word we would add needs its own strong, voiced evidence.
    private nonisolated static func verifiedRussianEnding(
        _ take: SecondHearing, after cut: Int, voice: LeadingEarSource.Voice, prefix: String,
        original: TextPipeline.Run, revised: TextPipeline.Run
    ) -> Bool {
        guard take.isLocked, take.refused.isEmpty, !take.displaced, !take.pipeline.isWordForWord,
              original.output.command == nil, revised.output.command == nil,
              TrailingCommandParser.parse(take.text).command == nil,
              TrailingCommandParser.parse(prefix).command == nil else { return false }

        // Word times and the two finished texts must describe exactly the same prefix.
        let words = take.words, head = prefix.split(separator: " ").count
        guard head > 0, head < words.count,
              words.allSatisfy({ !$0.text.isEmpty && $0.text.unicodeScalars.allSatisfy(CyrillicLanguage.isRussianLetter) }),
              words.map(\.text).joined(separator: " ") == take.text,
              words.prefix(head).map(\.text).joined(separator: " ") == prefix else { return false }
        func unchanged(_ output: String, _ raw: String) -> Bool {
            let text = output.lowercased(), expected = raw.lowercased()
            return text == expected || text == expected + "."
        }
        guard unchanged(original.output.text, take.text), unchanged(revised.output.text, prefix) else { return false }

        // Native 25 ms windows, 10 ms hop and stride eight. Do not clip missing rows.
        let n = take.samples.count, rows = ((n - 400) / 160 + 8) / 8
        let steps = voice.whisperSteps, stride = LeadingEarSource.step
        guard cut > 0, cut < n, cut.isMultiple(of: stride),
              voice.mark.count == 256, voice.mark.allSatisfy(\.isFinite),
              voice.mark.contains(where: { $0 != 0 }),
              steps.count == rows, voice.lock.count == 4 * rows, voice.lock.allSatisfy(\.isFinite)
        else { return false }

        let split = Double(cut) / 16_000, duration = Double(n) / 16_000
        var previous = 0.0
        for (i, word) in words.enumerated() {
            guard word.start.isFinite, word.end.isFinite, word.start >= previous,
                  word.end > word.start, word.end <= duration else { return false }
            previous = word.end
            if i < head {
                guard word.end <= split else { return false }
                continue
            }
            guard word.start >= split else { return false }
            let lo = Int((word.start * 16_000 / Double(stride)).rounded(.down))
            let hi = Int((word.end * 16_000 / Double(stride)).rounded(.up))
            guard lo < hi, hi <= rows else { return false }
            for row in lo..<hi {
                let s = steps[row]
                guard s.isVoiced, voice.lock[4 * row + 3] > 0, s.loudness.isFinite,
                      s.spokenLong.isFinite, s.whisperedLong.isFinite,
                      Double(s.whisperedLong) >= WhisperMode.minWhisperLikeness,
                      Double(s.whisperedLong) - Double(s.spokenLong) > WhisperMode.margin
                else { return false }
            }
        }
        return true
    }

    /// An empty string is a real blank reading. Failure, a timeout or a
    /// refused reading return nil and cannot silence the first reader.
    private static func readWhisperLeader(
        _ leader: WhisperMode.Leader,
        samples: [Float],
        heard: Range<Int>,
        firstText: String,
        voice: LeadingEarSource.Voice,
        source: SecondEarSource,
        scope: TakeScope,
        until end: ContinuousClock.Instant,
        door: SecondReadingDoor,
        emptyEnding: MeasurementBox<Int>? = nil
    ) async -> String? {
        let left = ContinuousClock.now.duration(to: end)
        guard scope.remaining(upTo: left) > .zero else { return nil }
        switch leader {
        case .russianTaughtEar:
            guard let leading = source.leading else { return nil }
            let pieces = whisperPieces(samples)
            let readVoice = door.allowsAll(of: heard)
                ? voice
                : (await scope.inTime(upTo: left) { await leading.voice(samples) } ?? voice)
            let words = await scope.inTime(upTo: left) {
                await leading.read(samples, pieces, readVoice)
            }
            guard let words, words.count == pieces.count else { return nil }
            if door.isOpen, words.count > 1, words.last?.isEmpty == true, let last = pieces.last {
                emptyEnding?.set(last.lowerBound)
            }
            let prepared = door.admit(words: words.flatMap { $0 }.map {
                ASRResult.Word(text: source.prepared($0.text), start: $0.start, end: $0.end, confidence: $0.confidence)
            }, heard: heard)
            let joined = prepared.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !EnglishEyesRule.loops(joined) else { return nil }
            return joined.isEmpty && words.contains(where: { !$0.isEmpty }) ? nil : joined
        case .russianEar:
            guard door.allowsAll(of: heard), let read = source.aloneInRussian,
                  let answer = await scope.inTime(upTo: left, { await read(samples, firstText) }),
                  let admitted = door.admit(untimed: source.prepared(answer), heard: heard) else { return nil }
            let prepared = admitted.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !EnglishEyesRule.loops(prepared) else { return nil }
            return prepared.isEmpty && !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : prepared
        case .englishScribe:
            guard door.allowsAll(of: heard) else { return nil }
            // This take is known to be a whisper, so there are words in it. Told of
            // some, the reader tries once more where it would write nothing.
            let hint = firstText.isEmpty ? "\u{2026}" : firstText
            let answer = await scope.inTime(upTo: left) {
                await readEnglishWhisper(samples, voice: voice, hint: hint, source: source)
            }
            guard let answer, let admitted = door.admit(untimed: answer, heard: heard) else { return nil }
            let trimmed = admitted.trimmingCharacters(in: .whitespacesAndNewlines)
            // A blank is meaningful. A runaway reading must not replace the
            // primary or come back through the recovery of an empty take.
            guard trimmed.isEmpty || !EnglishEyesRule.runaway(trimmed, seconds: Double(samples.count) / 16_000)
                && !EnglishEyesRule.loops(trimmed) else { return nil }
            return trimmed
        }
    }

    /// Quiet cuts shared by the two whisper readers. All ranges refer to the original recording.
    private nonisolated static func whisperPieces(_ samples: [Float]) -> [Range<Int>] {
        var cuts: [Range<Int>] = []
        var start = 0
        if samples.count > SecondEarSource.longestTake {
            var quiet = QuietestPlace()
            quiet.hear(samples[...])
            while samples.count - start > SecondEarSource.longestTake, let part = quiet.ended() {
                // The reader starts on a Lock row. End the preceding part there too.
                let step = LeadingEarSource.step
                let cut = (part.upperBound + step / 2) / step * step
                cuts.append(start..<cut)
                start = cut
            }
        }
        return cuts + [start..<samples.count]
    }

    private nonisolated static func readEnglishWhisper(
        _ samples: [Float], voice: LeadingEarSource.Voice, hint: String, source: SecondEarSource
    ) async -> String? {
        // Scribe accepts up to 35 seconds in one call. Keep one deadline for all the pieces.
        let whole = samples.count <= 35 * 16_000
        let pieces = whole ? [samples.indices] : whisperPieces(samples)
        var words: [String] = []
        for piece in pieces {
            guard !Task.isCancelled else { return nil }
            let sound = whole ? samples : Array(samples[piece])
            let first = whole ? hint : "…"
            let answer: String?
            if let english = source.leadingEnglish, english.followsVoices {
                // Never fall back to the room reader if the corresponding Voice Lock rows are missing.
                guard let person = whole ? voice : whisperVoice(voice, in: piece) else { return nil }
                answer = await english.reading(ofWhisper: sound, by: person, knowing: first)
            } else {
                guard let read = source.whisperReaders[.english] ?? source.readers[.english] else { return nil }
                answer = await read(sound, first)
            }
            guard let answer, !Task.isCancelled else { return nil }
            if whole { return answer }
            // A partial reading must not replace the first one's whole sentence.
            let text = answer.trimmingCharacters(in: .whitespacesAndNewlines)
            guard EnglishEyesRule.says(text, seconds: Double(sound.count) / 16_000) else { return nil }
            words.append(text)
        }
        return words.joined(separator: " ")
    }

    private nonisolated static func whisperVoice(
        _ voice: LeadingEarSource.Voice, in piece: Range<Int>
    ) -> LeadingEarSource.Voice? {
        let step = LeadingEarSource.step, width = VoiceCleaning.markStride
        let lo = piece.lowerBound / step, hi = (piece.upperBound + step - 1) / step
        guard hi <= voice.whisperSteps.count, hi * width <= voice.lock.count else { return nil }
        return LeadingEarSource.Voice(
            mark: voice.mark, lock: Array(voice.lock[lo * width..<hi * width]),
            whisperSteps: Array(voice.whisperSteps[lo..<hi])
        )
    }
}
