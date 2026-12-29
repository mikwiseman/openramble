import Foundation

extension DictationController {
    /// Pure-inputs + bounded-callbacks bundle for one optional `LostWords`
    /// recovery pass inside a take.
    struct LostWordsContext: Sendable {
        let words: [ASRResult.Word]
        let samples: [Float]
        let lockJudgement: LostWords.LockJudgement
        let refused: RefusedSound
        let previousLanguage: SecondEar.Language?
        let scope: TakeScope
        let deadlineCap: ContinuousClock.Instant?
        let helper: SecondEarSource?
        let cleaner: (any VoiceCleanerTakeRunning)?
        let voiceMarks: LeadingEarSource.Listener?
        let whisperVoice: LeadingEarSource.Listener?
        let transcribeSamples: (@Sendable ([Float]) async throws -> ASRResult)?
        let filling: LostWords.Filling
    }

    /// Detects missing owner-speech stretches (`LostWords.select`) and performs
    /// at most ONE extra reading within `context.scope` and `context.deadlineCap`,
    /// honoring `RefusedSound` and joining the recovered words at their times.
    static func recoverLostWords(_ context: LostWordsContext) async -> LostWords.Joined? {
        guard context.scope.isAlive, !Task.isCancelled, !context.samples.isEmpty else { return nil }
        guard context.filling == .everyReader || LostWords.isWorthALook(context.words) else { return nil }

        func remaining(upTo limit: Duration? = nil) -> Duration {
            let scopeLeft = context.scope.remaining(upTo: limit)
            guard let cap = context.deadlineCap else { return scopeLeft }
            return min(scopeLeft, max(.zero, ContinuousClock.now.duration(to: cap)))
        }

        guard remaining() > .zero else { return nil }

        let samples = context.samples
        let loudness = LostWords.loudnessFrames(of: samples)

        let recordedVoice: LeadingEarSource.Voice?
        let cleanedVoice: LeadingEarSource.Voice?

        if context.lockJudgement.isLocked {
            let voiceBudget = remaining()
            guard voiceBudget > .zero else { return nil }
            async let recordedTask: LeadingEarSource.Voice? = context.scope.inTime(upTo: voiceBudget) {
                if let cleaner = context.cleaner, cleaner.isOwnerValid,
                   let v = await cleaner.recordedVoice(of: samples) {
                    return v
                }
                if SecondReadingDoor(context.refused).allowsAll(of: samples.indices),
                   let v = await context.scope.existingWhisperVoice(ranges: [samples.indices]),
                   v.lock.count >= 4 {
                    return v
                }
                if let marks = context.voiceMarks, let v = await marks(samples) {
                    return v
                }
                if let leading = context.helper?.leading, let v = await leading.voice(samples) {
                    return v
                }
                if let englishVoice = context.helper?.leadingEnglish?.voice, let v = await englishVoice(samples) {
                    return v
                }
                if let whisper = context.helper?.whisperVoice ?? context.whisperVoice,
                   let v = await whisper(samples) {
                    return v
                }
                return nil
            }
            async let cleanedTask: LeadingEarSource.Voice? = context.scope.inTime(upTo: voiceBudget) {
                guard let cleaner = context.cleaner, cleaner.isOwnerValid, !cleaner.isKnownNotToClean else { return nil }
                return await cleaner.mixVoice(of: samples)
            }
            (recordedVoice, cleanedVoice) = await (recordedTask, cleanedTask)
        } else {
            (recordedVoice, cleanedVoice) = (nil, nil)
        }

        guard context.scope.isAlive, !Task.isCancelled, remaining() > .zero else { return nil }

        let duration = Double(samples.count) / Double(LostWords.sampleRate)
        let input = LostWords.Input(
            words: context.words,
            duration: duration,
            loudness: loudness,
            voiceMarks: recordedVoice?.lock ?? [],
            cleanedVoiceMarks: cleanedVoice?.lock ?? [],
            whisperSteps: recordedVoice?.whisperSteps ?? [],
            lockJudgement: context.lockJudgement,
            refused: context.refused,
            previousLanguage: context.previousLanguage
        )

        guard let stretch = LostWords.select(input) else { return nil }

        let hasCleaner = context.cleaner?.isOwnerValid == true
        let available = LostWords.AvailableReaders(
            hasRussianTaughtHelper: context.helper?.leading != nil && (recordedVoice != nil || cleanedVoice != nil),
            hasEnglishTaughtHelper: context.helper?.leadingEnglish?.voice != nil,
            helperLanguages: Set(context.helper?.readers.keys.filter {
                $0 != .russian || context.helper?.aloneInRussian != nil
            } ?? []),
            hasCleanedVoice51: hasCleaner,
            hasRawVoice51: context.transcribeSamples != nil
        )

        let reader: LostWords.ReaderChoice? = switch context.filling {
        case .russianHelperBetweenLanguages:
            LostWords.readerInTheApp(for: stretch, lockJudgement: context.lockJudgement, available: available)
        case .everyReader:
            LostWords.chooseReader(
                for: stretch,
                lockJudgement: context.lockJudgement,
                refused: context.refused,
                available: available,
                fallbackLanguage: context.previousLanguage
            )
        }
        guard let choice = reader else { return nil }

        let range = max(0, stretch.readSamples.lowerBound)..<min(samples.count, stretch.readSamples.upperBound)
        guard !range.isEmpty, range.count <= SecondEarSource.longestTake else { return nil }

        let readBudget: Duration
        switch choice {
        case .russianTaughtHelper, .englishTaughtHelper, .languageHelper:
            readBudget = remaining(upTo: context.helper?.limit(range.count))
        case .voice51:
            readBudget = remaining()
        }
        guard readBudget > .zero else { return nil }

        let reading: LostWords.Reading? = await context.scope.inTime(upTo: readBudget) {
            await performLostWordsReading(
                choice: choice,
                range: range,
                samples: samples,
                recordedVoice: recordedVoice,
                cleanedVoice: cleanedVoice,
                context: context
            )
        }

        guard let reading, context.scope.isAlive, !Task.isCancelled else { return nil }

        let joined = LostWords.join(
            reading,
            for: stretch,
            into: context.words,
            refused: context.refused
        )
        guard joined.didChange else { return nil }
        // A purely English take keeps its own text: there the Russian helper only helps
        // where it finds the Russian clause that the English side left out.
        if context.filling != .everyReader, !LostWords.hasRussian(joined.words) { return nil }
        return joined
    }

    private static func performLostWordsReading(
        choice: LostWords.ReaderChoice,
        range: Range<Int>,
        samples: [Float],
        recordedVoice: LeadingEarSource.Voice?,
        cleanedVoice: LeadingEarSource.Voice?,
        context: LostWordsContext
    ) async -> LostWords.Reading? {
        let rate = Double(LostWords.sampleRate)
        switch choice {
        case let .russianTaughtHelper(audio):
            guard let leading = context.helper?.leading, let source = context.helper else { return nil }
            let sound: LeadingEarSource.Sound?
            if audio == .cleaned, let cleaner = context.cleaner, cleaner.isOwnerValid,
               let half = await cleaner.halfCleaned(samples)?.sound,
               half.samples.count == samples.count {
                sound = half
            } else if let voice = recordedVoice ?? cleanedVoice {
                sound = LeadingEarSource.Sound(samples: samples, voice: voice)
            } else {
                sound = nil
            }
            guard let sound, !Task.isCancelled else { return nil }
            guard let read = await leading.read(sound.samples, [range], sound.voice), !Task.isCancelled else {
                return nil
            }
            let prepared = read.flatMap { $0 }.map { word in
                ASRResult.Word(
                    text: source.prepared(word.text),
                    start: word.start,
                    end: word.end,
                    confidence: word.confidence
                )
            }
            return .timed(prepared)

        case let .englishTaughtHelper(audio):
            guard context.refused.allowsUntimed(range),
                  let leadingEnglish = context.helper?.leadingEnglish else { return nil }
            let rawSlice = Array(samples[range])
            let readSlice: [Float]
            if audio == .cleaned, let cleaner = context.cleaner, cleaner.isOwnerValid,
               let mixed = await cleaner.mix(samples), mixed.count == samples.count {
                readSlice = Array(mixed[range])
            } else {
                readSlice = rawSlice
            }
            guard !Task.isCancelled else { return nil }
            let answer = await leadingEnglish.reading(of: readSlice, recorded: rawSlice, knowing: "")
            guard let text = answer.text, !Task.isCancelled else { return nil }
            return .untimed(text)

        case let .languageHelper(language, audio):
            guard context.refused.allowsUntimed(range),
                  let source = context.helper,
                  let reader = language == .russian ? source.aloneInRussian : source.readers[language] else { return nil }
            let readSlice: [Float]
            if audio == .cleaned, let cleaner = context.cleaner, cleaner.isOwnerValid,
               let mixed = await cleaner.mix(samples), mixed.count == samples.count {
                readSlice = Array(mixed[range])
            } else {
                readSlice = Array(samples[range])
            }
            guard !Task.isCancelled, let raw = await reader(readSlice, ""), !Task.isCancelled else { return nil }
            let text = language == .russian ? source.prepared(raw) : raw
            return .untimed(text)

        case .voice51(.cleaned):
            guard let cleaner = context.cleaner, cleaner.isOwnerValid else { return nil }
            guard let result = await cleaner.readCleanedStretch(range, of: samples), !Task.isCancelled else {
                return nil
            }
            if context.lockJudgement.isLocked, !result.usedSpeakerConditioning { return nil }
            return readingFromASRResult(result, range: range, rate: rate, refused: context.refused)

        case .voice51(.raw):
            guard let transcribe = context.transcribeSamples else { return nil }
            guard let result = try? await transcribe(Array(samples[range])), !Task.isCancelled else { return nil }
            if context.lockJudgement.isLocked, !result.usedSpeakerConditioning { return nil }
            return readingFromASRResult(result, range: range, rate: rate, refused: context.refused)
        }
    }

    private static func readingFromASRResult(
        _ result: ASRResult,
        range: Range<Int>,
        rate: Double,
        refused: RefusedSound
    ) -> LostWords.Reading? {
        if !result.words.isEmpty {
            let offset = Double(range.lowerBound) / rate
            let shifted = result.words.map { word in
                ASRResult.Word(
                    text: word.text,
                    start: word.start + offset,
                    end: word.end + offset,
                    confidence: word.confidence
                )
            }
            return .timed(shifted)
        }
        guard refused.allowsUntimed(range), EmptyTakeFallback.hasSpokenContent(result.text) else { return nil }
        return .untimed(result.text)
    }
}
