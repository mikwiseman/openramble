import DictationCore
import Foundation
import LocalASR

/// What a dictation may ask of `SecondEars`.
extension AppState {
    /// `defaults write is.waiwai.dictation secondEarHearsLongTakes -bool YES`
    /// has dictations over 30 seconds read again as well, piece by piece while
    /// the person speaks. It is off: in the first count the pieces lost words
    /// where a whole reading doesn't.
    static let secondEarHearsLongTakesKey = "secondEarHearsLongTakes"

    /// `defaults write is.waiwai.dictation secondEarAsksTheVoice -array russian english`
    /// lets Voice 5.1 decide by ear which of the second one's words count, with
    /// Voice Lock where that is on, one limit for both languages and no word of
    /// Voice 5.1 lost. Each language stays off until its fresh recordings pass.
    static let secondEarAsksTheVoiceKey = "secondEarAsksTheVoice"

    /// `defaults write is.waiwai.dictation secondEarWritesEnglish -bool NO`
    /// has the second recognizer only respell words again in an English dictation,
    /// instead of writing it (`LeadingEnglish`).
    static let secondEarWritesEnglishKey = "secondEarWritesEnglish"

    /// `defaults write is.waiwai.dictation englishCafeAddonMode -string off|noisyNonWhisper|always`
    /// controls when an optional English café `.orlora` sidecar beside Cohere
    /// Scribe activates. Default `.noisyNonWhisper` stays off whenever no valid
    /// sidecar is installed, in quiet rooms, and on whispered takes.
    static let englishCafeAddonModeKey = "englishCafeAddonMode"

    var englishCafeAddonMode: ScribeCafeAddonMode {
        defaults.string(forKey: Self.englishCafeAddonModeKey).flatMap(ScribeCafeAddonMode.init(rawValue:))
            ?? .noisyNonWhisper
    }

    /// Whether it writes at all.
    var writesEnglish: Bool { cleanEnglish != nil }

    /// The English one where it writes.
    private var cleanEnglish: LeadingEnglishSource? {
        guard defaults.object(forKey: Self.secondEarWritesEnglishKey) as? Bool ?? true else { return nil }
        let voice: LeadingEarSource.Listener = { [weak self] samples in await self?.voice(in: samples) }
        return secondEars.cleanEnglish(voice: isVoiceSampleProven ? voice : nil) { [weak self] mark in
            await self?.unseenPerson(mark: mark)
        }
    }

    private func unseenPerson(mark: [Float]) async -> SpeakerConditioning? {
        guard let sample = voiceSampleInUse?.sample, let folder = diarizationModelDirectory else { return nil }
        return await speakerDiarizer.unseen(sample, mark: mark, modelDirectory: folder)
    }

    /// Whether the person's sample fits what he dictates on this microphone, so that
    /// words may be left out for it (`UsualVoice`).
    var isVoiceSampleProven: Bool {
        guard voiceLockEnabled, let (microphone, sample) = voiceSampleInUse else { return false }
        return usualVoices[microphone]?.isProven(for: sample.updatedAt) == true
    }

    private var voiceSampleInUse: (microphone: String, sample: VoiceLockProfile)? {
        let key = VoiceLockProfileStore.deviceKey(for: activeInputDeviceUID(preferredInputDeviceID))
        return voiceSample(on: key).map { (key, $0) }
    }

    func voiceSample(on key: String) -> VoiceLockProfile? {
        VoiceLockReference.choose(
            from: voiceLockProfiles, key: key, requiredSeconds: voiceLockGate.requiredEnrolledSeconds
        )
    }

    static let usualVoicesKey = UsualVoiceStore.olderKey

    /// A take is over in which something was written: how like his sample the person
    /// sounded in it, and how loud.
    func noteUsualVoice(_ reading: UsualVoice.Reading) {
        guard voiceLockEnabled else { return }
        var usual = usualVoices
        guard reading.teach(&usual, ifCurrent: voiceSample(on: reading.microphone)?.updatedAt) else { return }
        usualVoices = usual
    }

    /// Tells the second recognizers whom they are for, and the first one that
    /// it has to say how sure it is.
    func connectSecondEars() {
        secondEars.isEnabled = checksWordsTwice
        secondEars.englishCafeAddonMode = englishCafeAddonMode
        secondEars.person = { [weak self] in
            guard let self else { return ([], []) }
            let keyboards = keyboardLanguages().enabled
            let recent = history.lazy.filter { $0.unconfirmedWords == nil }.prefix(50)
            return (Array(recent.map(\.text)), MacLanguages.preferred + keyboards)
        }
        var hadReadyModel = false
        secondEars.onChange = { [weak self] in
            guard let self else { return }
            // A repair can make the first reader available
            // after the switch came on, during the very same pause.
            let ready = secondEars.isAnyReady
            if checksWordsTwice && ready && !hadReadyModel { controller?.secondEarEnabled() }
            hadReadyModel = ready
            for language in SecondEar.Language.allCases where secondEars.state(of: language).requiresRepair {
                voicePack.doubt(language)
            }
            voicePack.updatePlan()
            await transcriber?.setReportsCertainty((checksWordsTwice && ready) || (mayPersonalizeLips && lipLearningConfiguration().isActive))
        }
    }

    /// The model for Russian: the second one while the person tries it, in an app that
    /// can read it.
    private var russianModel: VoiceBundleItem {
        isTrying(.otherRussian) && SecondEarModel.readsTheWhisper ? .otherRussianHelper : .russianHelper
    }

    func openSecondEars(modelsRoot: URL) {
        voicePack.useRussian(russianModel)
        secondEars.open(SecondEarModel.all(russian: russianModel), in: modelsRoot, downloader: modelDownloader)
    }

    /// An experiment was switched.
    func experimentsChanged() {
        guard voicePack.russian != russianModel, let modelsRoot = try? paths.models() else { return }
        openSecondEars(modelsRoot: modelsRoot)
        Task { await secondEars.refresh() }
    }

    /// The person switched on the better model of a language.
    func switchOnModel(for language: SecondEar.Language) {
        // `defaults write` can keep all of them silent, and then the switch would lie.
        checksWordsTwice = true
        voicePack.switchOn(language)
    }

    /// What makes whispers better while it is still on its way, or why it didn't come. Nil
    /// where there is nothing to wait for, and where the card of the lips says it already.
    var whisperGetsBetter: OneDownload? {
        guard !lipsHelp.bringsTheEnglish else { return nil }
        let download = voicePack.download(of: [.englishHelper])
        return download.isOnItsWay || download.problem != nil ? download : nil
    }

    /// What makes Russian better while it is still on its way, or why it didn't come.
    var russianGetsBetter: OneDownload? {
        let download = voicePack.download(of: [voicePack.item(for: .russian)])
        return download.isOnItsWay || download.problem != nil ? download : nil
    }

    /// Language models shown in Settings: everything `SecondEars` shows, plus Russian
    /// once this Mac can download it and the person has dictated in Russian enough to
    /// be offered it, even with History off and no Russian keyboard enabled.
    var shownLanguageModels: [SecondEar.Language] {
        var languages = secondEars.shown
        if !languages.contains(.russian),
           secondEars.canDownload(.russian),
           voicePack.canHave(voicePack.item(for: .russian)),
           voiceOfferState.russianDictations >= RussianModelOfferPolicy.requiredDictations
            || voiceOfferState.betterRussian.shownCount > 0
            || voiceOfferState.betterRussian.notNowCount > 0 {
            languages.insert(.russian, at: 0)
        }
        return languages
    }

    /// Connects the store behind "Only my voice", "Read my lips" and the
    /// better models for a language.
    func connectVoicePack(modelsRoot: URL, downloader: any ModelDownloading) {
        voicePack.computePlan = { [weak self] in
            guard let self else { return VoiceBundlePlan(onlyMyVoice: false, readsMyLips: false) }
            return VoiceBundlePlan(
                onlyMyVoice: isVoiceLockActive,
                readsMyLips: readsMyLips && lipReadingBuildEnabled,
                cleansOtherVoicesAllowed: cleansOtherVoices
            )
        }
        voicePack.offersLipReader = lipReadingBuildEnabled
        voicePack.wishes = defaults
        voicePack.mayFetchModels = { [weak self] in self?.modelState.isReady == true }
        voicePack.onExtraModelsRemoved = { [weak self] in
            self?.clearVoiceCleanerOwner()
        }
        voicePack.onLipReader = { [weak self] isHere in
            if isHere { self?.switchOnWhatTheLipsNeed() } else { self?.restLipJoiner() }
        }
        voicePack.onFilesChanged = { [weak self] lipsChanged in
            guard let self else { return }
            await secondEars.refresh()
            refreshCleanerNeedsLesson()
            if lipsChanged { requestEyesReload() }
            syncLipLearningRuntime()
        }
        let cleanerOwnerURL = try? paths.support()
            .appending(path: "voice-cleaner-owner.json", directoryHint: .notDirectory)
        voicePack.open(modelsRoot: modelsRoot, downloader: downloader, cleanerOwnerFileURL: cleanerOwnerURL)
    }

    static let lastLanguageKey = "lastDictationLanguage"

    /// The first whisper after a start is read like every other one: Ramble knows which language was
    /// dictated last, and before the very first dictation it goes by its own.
    func beginWithTheLastLanguage(_ controller: DictationController) {
        let start = LastLanguage.atTheStart(
            kept: defaults.string(forKey: Self.lastLanguageKey),
            // Words that stayed out may be somebody else's.
            newest: history.first { !$0.text.isEmpty && !$0.isHeldForReview && $0.unconfirmedWords == nil && $0.language != nil }?.language,
            ramble: L10n.shared.language.rawValue
        )
        (controller.expectsEnglish, controller.previousTakeLanguage) = (start.expectsEnglish, start.previous)
        secondEars.last = start.previous ?? (start.expectsEnglish ? .english : nil)
        controller.onLastLanguage = { [weak self] language in
            if language != .another { self?.secondEars.last = language == .english ? .english : .russian }
            self?.defaults.set(language.rawValue, forKey: Self.lastLanguageKey)
        }
    }

    /// A dictation begins.
    func prepareSecondEars() {
        tellMicrophonesOfTheVoice()
        secondEars.englishCafeAddonMode = englishCafeAddonMode
        secondEars.prepare()
        takeVoice.want(
            voiceLockEnabled
                && (secondEars.canLead || secondEars.hearsVoicesInEnglish || hasWhisperedVoiceMark || findsLostWords
                    || threeMicProvider?.isEnabled() == true || threeMicProvider?.isWhisperOwnerEnabled() == true)
        )
    }

    /// Who the take that has just been recognized may ask.
    func secondEarSource() -> SecondEarSource? {
        secondEars.englishCafeAddonMode = englishCafeAddonMode
        let readers = secondEars.readers
        guard !readers.isEmpty else { return nil }
        var source = SecondEarSource(
            // The words that call a snippet are taught as well.
            taught: replacements + snippets.map {
                DictionaryReplacement(spoken: $0.trigger, written: $0.trigger, inflects: false)
            },
            leavesYoOut: writingHabits.leavesYoOut,
            hearsLongTakes: defaults.bool(forKey: Self.secondEarHearsLongTakesKey),
            asksTheVoice: Set(
                (defaults.stringArray(forKey: Self.secondEarAsksTheVoiceKey) ?? [])
                    .compactMap(SecondEar.Language.init(rawValue:))
            ),
            readers: readers,
            isEnglish: SecondEars.isEnglish
        )
        source.russianNeverWritesAlone = secondEars.russianNeverWritesAlone
        source.whisperReaders = secondEars.whisperReaders
        // These listen only to takes that the three microphones heard, so they come and go with
        // them, also where "Only me" has turned the microphones on.
        if isTrying(.aimAtMe) {
            source.sureEnglish = secondEars.sureEnglish
            if voiceLockEnabled {
                source.followingEnglish = secondEars.englishFollowing { [weak self] samples in
                    await self?.voice(in: samples).flatMap { SpeakerConditioning($0) }
                }
                source.lipListeners = lipListeners(following: source.followingEnglish)
            } else if let clear = followingAWhisper(isClear: true), let louder = followingAWhisper(isClear: false) {
                source.followingAWhisper = { english, samples, signs in
                    await (LastWhisper.isClear(signs) ? clear : louder)(english, samples)
                }
                // Its reading comes with the take (`followingAWhisper`), and nobody's voice is asked.
                if !lipsRest { source.lipListeners = lipListeners(following: nil) }
            }
        }
        if let limit = secondEars.limit { source.limit = { _ in limit } }
        if voiceLockEnabled {
            source.leading = secondEars.leading { [weak self] samples in await self?.voice(in: samples) }
            if hasWhisperedVoiceMark {
                source.whisperVoice = { [weak self] samples in await self?.voice(in: samples) }
                if isTrying(.otherWhispers) {
                    let keyboards = keyboardLanguages()
                    source.tongue = secondEars.tongue(personal: PersonLanguages.codes(
                        keyboards: keyboards.enabled, preferred: keyboards.preferred
                    ))
                }
            }
        }
        source.leadingEnglish = cleanEnglish
        return source
    }

    /// Who weighs the sentences of an English whisper beside the lips (`LipTeam`).
    private func lipListeners(
        following follow: (@Sendable (_ english: String, _ samples: [Float]) async -> String?)?
    ) -> LipListeners? {
        guard isLipReadingSwitchActive, let judge = secondEars.englishJudge else { return nil }
        var listeners = LipListeners(judge: judge, follow: follow) { [weak self] samples in
            // The first of the four numbers of each step is the likeness to the person.
            guard let rows = await self?.voice(in: samples)?.lock else { return nil }
            return stride(from: 0, to: rows.count, by: 4).map { rows[$0] }
        }
        // They fit one lip reader and one English model. The engine refuses any others, and then
        // everybody listens as without them.
        if follow != nil, let layers = installedSeeingLayers,
           let ask = secondEars.englishSeeing(with: URL(fileURLWithPath: layers), { [weak self] samples in
               await self?.voice(in: samples).flatMap { SpeakerConditioning($0) }
           }) {
            listeners.seeing = { english, sight, samples in
                let began = ContinuousClock.now
                let said = await ask(english, sight, samples)
                let took = Int(began.duration(to: .now) / .milliseconds(1))
                engineLog.notice("lips seen-while-hearing ms=\(took) result=\(said?.isEmpty == false ? "a-sentence" : "nothing", privacy: .public)")
                return said
            }
        }
        return listeners
    }

    /// What Voice Lock knows of a take: found already when the take was
    /// recognized in one piece.
    func voice(in samples: [Float]) async -> LeadingEarSource.Voice? {
        let takeVoice = takeVoice
        if let known = await Task.detached(priority: .userInitiated, operation: { takeVoice.voice(for: samples) }).value {
            return known
        }
        return await prepareSpeakerConditioningForCurrentTake(samples: samples).map(LeadingEarSource.Voice.init)
    }

    /// Somebody has whispered here whose voice Ramble was never taught: it leads the English
    /// model through their next whisper (`LastWhisper`).
    func rememberWhisper(_ samples: [Float]) async {
        guard !isVoiceLockActive, diarizationModelState.isReady, let folder = diarizationModelDirectory else { return }
        let voiceOf: @Sendable ([Float]) async -> [Float]? = voiceOfSound ?? { [speakerDiarizer] samples in
            await speakerDiarizer.voiceEmbedding(samples: samples, modelDirectory: folder)
        }
        let forgotten = timesWhisperForgotten
        let stats = await Task.detached(priority: .utility) { WhisperFromTake.heard(in: samples) }.value
        guard WhisperFromTake.isAPiece(stats), let voice = await voiceOf(samples),
              timesWhisperForgotten == forgotten else { return }
        lastWhisper.heard(voice, stats: stats)
    }

    /// The listener belongs to the take that just ended, even if its task starts after a deletion.
    func listenForWhispers() {
        threeMicProvider?.setWhisperListener { [weak self, timesWhisperForgotten] samples in
            Task { @MainActor in
                guard let self, self.timesWhisperForgotten == timesWhisperForgotten else { return }
                await self.rememberWhisper(samples)
            }
        }
    }

    func forgetLastWhisper() {
        mayHaveWhisperedAt = nil
        whispersHeard = WhispersHeard()
        timesWhisperForgotten += 1
        lastWhisper = LastWhisper()
        listenForWhispers()
    }

    private func followingAWhisper(
        isClear: Bool
    ) -> (@Sendable (_ english: String, _ samples: [Float]) async -> String?)? {
        secondEars.englishFollowing { [weak self] samples in await self?.whisperer(in: samples, isClear: isClear) }
    }

    /// Where whoever whispered last speaks in `samples`, or anybody who whispers
    /// (`LastWhisper.leader`).
    func whisperer(in samples: [Float], isClear: Bool) async -> SpeakerConditioning? {
        guard let voice = lastWhisper.leader(isClear: isClear), diarizationModelState.isReady,
              let folder = diarizationModelDirectory else { return nil }
        let whisperer = VoiceLockProfile(
            embedding: voice, enrolledSeconds: WhisperFromTake.shortest, sampleCount: 1, enrolledDeviceUID: nil
        )
        return await speakerDiarizer.speakerConditioning(samples: samples, profile: whisperer, modelDirectory: folder)
    }

    /// Numbers only: never what was said, nor what became of it.
    static func secondEarLine(_ report: SecondEarReport) -> String {
        String(
            format: "second ear language=%@ audio=%.2fs waited=%.2fs decided=%.3fs answered=%@ changes=%d",
            report.language.rawValue, report.audio.appSeconds, report.waited.appSeconds,
            // A bare "?? 0" is a whole number here, which an Intel Mac hands
            // over in another place than a Double: all after it is misread.
            (report.decided ?? .zero).appSeconds, report.answered ? "yes" : "no", report.changes
        ) + (report.led.map { " led=\($0.rawValue)" } ?? "")
            + (report.whisper.map { " whisper=\($0.rawValue)" } ?? "")
            + (report.numbersLeftOut > 0 ? " numbers_left_out=\(report.numbersLeftOut)" : "")
    }
}
