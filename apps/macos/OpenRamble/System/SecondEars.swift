import DictationCore
import Foundation
import LocalASR
import NaturalLanguage
import Observation

/// The recognizer a dictation is read with once more; see `OreSecondEar` and
/// `CohereSecondEar`.
protocol SecondEarReading: AnyObject, Sendable {
    var file: URL { get }
    func setVocabulary(_ terms: [String])
    func prepare(isWhole: (@Sendable (Bool) -> Void)?)
    /// `first` is what Ramble's own model wrote for the same samples.
    func read(_ samples: [Float], knowing first: String) async -> String?
    /// Whispered reading: keeps non-whisper add-ons (such as the English café
    /// `.orlora`) off for this take.
    func readWhisper(_ samples: [Float], knowing first: String) async -> String?
    /// The same for a reader: with marks, without hesitations. Nothing where it can't.
    /// With a `voice` it writes only what that person says, if it `hearsVoices`.
    func readClean(_ samples: [Float], knowing first: String, person: SpeakerConditioning?) async -> String?
    /// Clean reading on a whispered take (non-whisper add-ons stay off).
    func readCleanWhisper(_ samples: [Float], knowing first: String, person: SpeakerConditioning?) async -> String?
    /// The person's whisper in a `language` such as "it", or in the one it hears.
    func readWhisper(
        _ samples: [Float], knowing first: String, person: SpeakerConditioning, language: String?
    ) async -> String?
    /// What it can do for `readClean` before anybody knows a word of the samples.
    func hearAhead(_ samples: [Float], person: SpeakerConditioning?) async
    /// Pre-encode for a whispered take (non-whisper add-ons stay off).
    func hearAheadWhisper(_ samples: [Float], person: SpeakerConditioning?) async
    /// Configures when an optional English café `.orlora` sidecar activates.
    func setCafeAddonMode(_ mode: ScribeCafeAddonMode)
    /// Whether its lesson for the person's voice lies beside its file.
    var hearsVoices: Bool { get }
    func trimMemory()
    func rest()
}

extension SecondEarReading {
    func readWhisper(_ samples: [Float], knowing first: String) async -> String? {
        await read(samples, knowing: first)
    }
    func readClean(_: [Float], knowing _: String, person _: SpeakerConditioning?) async -> String? { nil }
    func readCleanWhisper(_ samples: [Float], knowing first: String, person: SpeakerConditioning?) async -> String? {
        await readClean(samples, knowing: first, person: person)
    }
    func readWhisper(_: [Float], knowing _: String, person _: SpeakerConditioning, language _: String?) async -> String? { nil }
    func hearAhead(_: [Float], person _: SpeakerConditioning?) async {}
    func hearAheadWhisper(_ samples: [Float], person: SpeakerConditioning?) async {
        await hearAhead(samples, person: person)
    }
    func setCafeAddonMode(_: ScribeCafeAddonMode) {}
    var hearsVoices: Bool { false }
    func setVocabulary(_ terms: [String]) {}
    func trimMemory() {}
}

extension OreSecondEar: SecondEarReading {
    /// It reads a take in one go and has no use for them.
    func read(_ samples: [Float], knowing _: String) async -> String? { await read(samples) }
}
extension CohereSecondEar: SecondEarReading {
    func read(_ samples: [Float], knowing first: String) async -> String? {
        await read(samples, knowing: first, clean: false)
    }
    func readWhisper(_ samples: [Float], knowing first: String) async -> String? {
        await read(samples, knowing: first, clean: false, isWhispered: true)
    }
    func readClean(_ samples: [Float], knowing first: String, person: SpeakerConditioning?) async -> String? {
        await read(samples, knowing: first, clean: true, speakerConditioning: person)
    }
    func readCleanWhisper(_ samples: [Float], knowing first: String, person: SpeakerConditioning?) async -> String? {
        await read(samples, knowing: first, clean: true, speakerConditioning: person, isWhispered: true)
    }
    func readWhisper(
        _ samples: [Float], knowing first: String, person: SpeakerConditioning, language: String?
    ) async -> String? {
        await read(samples, knowing: first, clean: true, speakerConditioning: person, isWhispered: true, language: language)
    }
    func hearAhead(_ samples: [Float], person: SpeakerConditioning?) async {
        await hearAhead(samples, speakerConditioning: person)
    }
    func hearAheadWhisper(_ samples: [Float], person: SpeakerConditioning?) async {
        await hearAhead(samples, speakerConditioning: person, isWhispered: true)
    }
}

extension TheWhisperEar: SecondEarReading {
    /// It has no use for them either.
    func read(_ samples: [Float], knowing _: String) async -> String? { await read(samples) }
}

/// The second recognizer that was taught the person's voice; see `OreLeadingEar`.
protocol LeadingEarReading: Sendable {
    var isHere: Bool { get }
    func prepare()
    func read(_ samples: [Float], pieces: [Range<Int>], voice: LeadingEarSource.Voice) async -> [[ASRResult.Word]]?
}

extension OreLeadingEar: LeadingEarReading {}

/// The second recognizers on this Mac, one for each language that has one.
///
/// A dictation is written by Ramble's own model. Then the one for its language
/// reads it again, and a word the first was unsure of may be respelled; see
/// `SecondEar`. Live words, files, recordings and "Transcribe again" in History
/// stay as they are.
///
/// All of them are additions. Without one, or when anything about it is wrong,
/// a dictation is what it always was. Turning the switch off gives back the
/// memory and leaves the files and their buttons in Settings.
@MainActor
@Observable
final class SecondEars {
    /// What the disk holds of each one that this Mac can have.
    private(set) var states: [SecondEar.Language: ModelState] = [:]
    /// The languages the person dictated in lately; see `SecondEarOffer`.
    private(set) var spoken: Set<SecondEar.Language> = []
    /// The languages of this Mac and its keyboards.
    private(set) var known: Set<SecondEar.Language> = []

    var isEnabled = SettingsDefaults.checksWordsTwice {
        didSet {
            guard oldValue != isEnabled else { return }
            if isEnabled {
                for (language, file) in unopened { use(file, for: language) }
                unopened.removeAll()
                _ = recheckReplacements()
                restAllButOne()
            } else {
                turn += 1
                rest()
            }
        }
    }

    /// For tests.
    @ObservationIgnored var makeEar: (SecondEar.Language, URL) -> any SecondEarReading = { language, file in
        switch language {
        case .russian where file.lastPathComponent == TheWhisperEar.file.path: TheWhisperEar(file: file)
        case .russian: OreSecondEar(file: file)
        case .english: CohereSecondEar(file: file)
        }
    }
    /// For tests. The Russian one alone has a lesson.
    @ObservationIgnored var makeLeading: (any SecondEarReading) -> (any LeadingEarReading)? = {
        ($0 as? OreSecondEar).map(OreLeadingEar.init)
    }
    @ObservationIgnored var memory = ProcessInfo.processInfo.physicalMemory
    /// Longer than people wait for it (`SecondEarSource.limit`): for tests, which
    /// run on busy Macs.
    @ObservationIgnored var limit: Duration?
    /// The texts of the last dictations, and languages such as "ru-RU" of this
    /// Mac and its keyboards.
    @ObservationIgnored var person: () -> (dictations: [String], languages: [String]) = { ([], []) }
    /// Called when the set of readers a dictation can ask changes.
    @ObservationIgnored var onChange: @MainActor () async -> Void = {}

    @ObservationIgnored private(set) var models: [SecondEarModel] = []
    @ObservationIgnored private var folder: URL?
    @ObservationIgnored private var stores: [SecondEar.Language: ModelStore] = [:]
    /// Where a downloaded one lies, inside the folder its store calls ready.
    @ObservationIgnored private var downloaded: [SecondEar.Language: URL] = [:]
    @ObservationIgnored private var ears: [SecondEar.Language: any SecondEarReading] = [:] {
        didSet { if ears[.russian] == nil { leadingEar = nil } }
    }
    /// The Russian one of `ears` with its lesson.
    @ObservationIgnored private var leadingEar: (any LeadingEarReading)?
    @ObservationIgnored private var russianVocabulary: [String] = []
    /// When an optional English café `.orlora` sidecar activates (`.noisyNonWhisper` default).
    @ObservationIgnored var englishCafeAddonMode: ScribeCafeAddonMode = .noisyNonWhisper {
        didSet {
            guard oldValue != englishCafeAddonMode else { return }
            ears[.english]?.setCafeAddonMode(englishCafeAddonMode)
        }
    }
    /// Which version of the file the last preparation was for.
    @ObservationIgnored private var prepared: [SecondEar.Language: SecondEarFileStamp] = [:]
    /// Files found or due for another check while off, including new downloads.
    @ObservationIgnored private var unopened: [SecondEar.Language: URL] = [:]
    /// A long take can keep a reader across a change of the switch.
    @ObservationIgnored private var turn = 0
    /// Downloading or being removed: the store's own word is final until then.
    @ObservationIgnored private var busy: Set<SecondEar.Language> = []
    /// The controller confirms a language only once it has the take's text. At the start it is the
    /// last one of the time before (`LastLanguage`).
    @ObservationIgnored var last: SecondEar.Language?
    /// On a small Mac we can keep one reader warm even before the first
    /// confirmation. Having its files open says nothing about the language.
    @ObservationIgnored private var resident: SecondEar.Language?

    /// Another call with another model for a language puts that one in its place, as
    /// soon as `refresh` has looked for its file.
    ///
    /// - Parameter folder: where the speech models are.
    func open(_ models: [SecondEarModel], in folder: URL, downloader: any ModelDownloading) {
        for old in self.models where !models.contains(old) {
            let language = old.language
            ears[language]?.rest()
            ears[language] = nil
            unopened[language] = nil
            prepared[language] = nil
            states[language] = nil
            downloaded[language] = nil
            stores[language] = nil
        }
        self.models = models
        self.folder = folder
        for model in models {
            guard let manifest = model.manifest,
                  let layout = try? ModelInstallLayout(manifest: manifest, root: folder) else { continue }
            downloaded[model.language] = SecondEarModel.primaryModelFile(in: manifest).flatMap {
                try? layout.destination(for: $0, inside: layout.engineDirectory)
            }
            stores[model.language] = ModelStore(manifest: manifest, layout: layout, downloader: downloader)
        }
    }

    /// With 500 words it wrote names nobody had said (4 in 20,226 words), with 100 none.
    static let mostRussianWords = 100

    /// The person's own words, the newest last. They can arrive before the
    /// first reader, or while it is off.
    func setRussianVocabulary(_ terms: [String]) {
        let newest = Array(terms.suffix(Self.mostRussianWords))
        guard russianVocabulary != newest else { return }
        russianVocabulary = newest
        ears[.russian]?.setVocabulary(newest)
    }

    // MARK: What there is

    func state(of language: SecondEar.Language) -> ModelState { states[language] ?? .notInstalled }

    /// Whether Ramble can download it here. Placeholder manifests have no public
    /// address yet and return `false`, and so does a Mac without room for it.
    func canDownload(_ language: SecondEar.Language) -> Bool {
        guard stores[language] != nil, SecondEarModel.isPossible(memory: memory) else { return false }
        return models.first { $0.language == language }?.canDownload ?? false
    }

    /// What its button downloads.
    func megabytes(of language: SecondEar.Language) -> Int {
        let bytes = models.first { $0.language == language }?.manifest?.totalByteCount ?? 0
        return Int((bytes + 500_000) / 1_000_000)
    }

    /// Whether Settings speaks of it: something of it is here, or it can be had
    /// and the person knows the language. English is always shown where this Mac
    /// can download it, because whispers and "Read my lips" use it even on Macs
    /// whose system and keyboards carry no "en" code.
    func isShown(_ language: SecondEar.Language) -> Bool {
        guard let state = states[language] else { return false }
        return state != .notInstalled
            || canDownload(language) && (language == .english || known.contains(language) || spoken.contains(language))
    }

    var shown: [SecondEar.Language] { SecondEar.Language.allCases.filter { isShown($0) } }
    var isAnyShown: Bool { !shown.isEmpty }

    /// The ones Home may offer: the person dictates in the language, and there
    /// is nothing of it yet.
    var offered: [SecondEar.Language] {
        guard isEnabled else { return [] }
        return SecondEar.Language.allCases.filter {
            states[$0] == .notInstalled && canDownload($0) && spoken.contains($0)
        }
    }

    /// Whether any dictation would be read again.
    var isAnyReady: Bool { states.values.contains(where: \.isReady) }

    /// Looks at the disk, and at what the person speaks.
    func refresh() async {
        guard let folder, SecondEarModel.isPossible(memory: memory) else { return }
        let person = person()
        known = SecondEarOffer.known(from: person.languages)
        for model in models where !busy.contains(model.language) {
            // The pack owns installation and recovery. An independent
            // reader must leave its staging and rollback directories alone.
            let found = await stores[model.language]?.inspectInstalledState() ?? .notInstalled
            // Meanwhile the person may have pressed its button.
            guard !busy.contains(model.language) else { continue }
            if found.isReady, let file = downloaded[model.language] {
                use(file, for: model.language)
            } else if let file = model.placedFile(inModels: folder) {
                use(file, for: model.language)
            } else {
                if model.language == .english { hasEnglishEyes = false }
                ears[model.language] = nil
                unopened[model.language] = nil
                states[model.language] = AppState.keepingFailure(state(of: model.language), over: found)
            }
        }
        restAllButOne()
        await onChange()
        // Only an offer depends on it.
        guard models.contains(where: { states[$0.language] == .notInstalled && canDownload($0.language) }) else { return }
        let dictations = person.dictations
        spoken = await Task.detached { SecondEarOffer.spoken(in: dictations, isEnglish: SecondEars.isEnglish) }.value
    }

    private func use(_ file: URL, for language: SecondEar.Language, warming: Bool = false) {
        if language == .english { lookForEnglishEyes(beside: file) }
        let isNew = ears[language]?.file != file
        let stamp = SecondEarFileStamp(of: file)
        guard warming || isNew || !state(of: language).isReady || prepared[language] != stamp else { return }
        let ready = ModelState.ready(directory: file.deletingLastPathComponent())
        guard isEnabled else {
            unopened[language] = file
            // Keep a known failure visible until we can check the file again.
            if isNew {
                ears[language] = nil
                states[language] = ready
            }
            return
        }
        if isNew {
            let ear = makeEar(language, file)
            ears[language] = ear
            if language == .russian {
                ear.setVocabulary(russianVocabulary)
                leadingEar = makeLeading(ear)
            } else if language == .english {
                ear.setCafeAddonMode(englishCafeAddonMode)
            }
        }
        if !warming { states[language] = ready }
        prepared[language] = stamp
        ears[language]?.prepare { [weak self, turn] isWhole in
            guard !isWhole else { return }
            Task { @MainActor in
                guard let self, self.ears[language]?.file == file, self.prepared[language] == stamp,
                      !self.busy.contains(language) else { return }
                self.states[language] = .repairRequired("the file is not the published one")
                // A file seen while off can replace one still being checked.
                // Check it on the new turn, or leave it unopened until then.
                if turn != self.turn {
                    self.use(file, for: language)
                    if self.isEnabled { self.restAllButOne() }
                }
                await self.onChange()
            }
        }
    }

    // MARK: Getting and removing one

    func install(_ language: SecondEar.Language) {
        guard let store = stores[language], busy.insert(language).inserted else { return }
        unopened[language] = nil
        let wasDamaged = state(of: language).requiresRepair
        Task {
            let latest = await store.refreshState()
            if !latest.isReady || wasDamaged {
                let states = await store.states()
                let monitor = Task { @MainActor in
                    for await state in states { self.states[language] = state }
                }
                if latest.isReady || latest.requiresRepair { await store.repair() } else { await store.install() }
                monitor.cancel()
                await monitor.value
            }
            // The store's own last word: a look at the disk after a failure
            // would erase the reason before anyone could read it.
            states[language] = await store.currentState()
            // A new file under the same name is another file.
            ears[language] = nil
            busy.remove(language)
            await refresh()
        }
    }

    func cancelInstall(_ language: SecondEar.Language) {
        guard busy.contains(language), let store = stores[language] else { return }
        Task { await store.cancelInstall() }
    }

    func remove(_ language: SecondEar.Language) {
        guard let store = stores[language], busy.insert(language).inserted else { return }
        let removedFile = ears[language]?.file ?? unopened[language] ?? downloaded[language]
        unopened[language] = nil
        ears[language]?.rest()
        ears[language] = nil
        states[language] = .deleting
        Task {
            await store.delete()
            if language == .english, let removedFile, !FileManager.default.fileExists(atPath: removedFile.path) {
                _ = try? ScribeCafeAddon.removeSidecars(beside: removedFile)
            }
            states[language] = await store.currentState()
            busy.remove(language)
            await refresh()
        }
    }

    // MARK: Being asked

    /// What a dictation may ask, for every language that is ready.
    var readers: [SecondEar.Language: SecondEarSource.Reader] {
        guard isEnabled else { return [:] }
        var readers: [SecondEar.Language: SecondEarSource.Reader] = [:]
        for language in ears.keys where state(of: language).isReady {
            readers[language] = { [weak self, turn] samples, first in
                await self?.read(samples, knowing: first, language, turn: turn)
            }
        }
        return readers
    }

    /// What the English one hears of a whisper: a quiet take is turned up as it is for Ramble's
    /// own model (`QuietTake`). Without that it loses more words of a whisper that hardly stands
    /// over the room.
    nonisolated static func turnedUp(_ samples: [Float]) -> [Float] { QuietTake().raised(samples) }

    /// The English one with the certainty of each word, if it is ready.
    var sureEnglish: (@Sendable ([Float]) async -> [TwoReaders.Word]?)? {
        guard isEnabled, ears[.english] is CohereSecondEar, state(of: .english).isReady else { return nil }
        return { [weak self, turn] samples in
            await self?.askSure(turn: turn) { await $0.readWithCertainty(Self.turnedUp(samples)) }
        }
    }

    /// What the English one thinks of other sentences (`LipTeam`), if it is ready.
    var englishJudge: (@Sendable ([String], [Float]) async -> [LipListeners.Judged]?)? {
        guard sureEnglish != nil else { return nil }
        return { [weak self, turn] sentences, samples in
            await self?.askSure(turn: turn) { await $0.judge(sentences, in: Self.turnedUp(samples)) }
        }
    }

    /// What the English one hears while it follows the person's voice (`LipTeam`). Nil
    /// where it knows no voices.
    func englishFollowing(
        _ person: @escaping @Sendable (_ samples: [Float]) async -> SpeakerConditioning?
    ) -> (@Sendable (_ english: String, _ samples: [Float]) async -> String?)? {
        guard sureEnglish != nil, hearsVoicesInEnglish else { return nil }
        return { [weak self, turn] english, samples in
            // Voice Lock knows the voice as the microphone hears it.
            guard let whom = await person(samples) else { return nil }
            return await self?.askSure(turn: turn) {
                await $0.read(Self.turnedUp(samples), knowing: english, speakerConditioning: whom, isWhispered: true)
            }
        }
    }

    /// The same while it sees their lips, too (`LipListeners.seeing`). The `layers` taught it to.
    func englishSeeing(
        with layers: URL, _ person: @escaping @Sendable (_ samples: [Float]) async -> SpeakerConditioning?
    ) -> (@Sendable (_ english: String, _ sight: LipSight, _ samples: [Float]) async -> String?)? {
        guard sureEnglish != nil, hearsVoicesInEnglish else { return nil }
        return { [weak self, turn] english, sight, samples in
            guard let whom = await person(samples) else { return nil }
            return await self?.askSure(turn: turn) {
                await $0.readSeeing(
                    Self.turnedUp(samples), knowing: english, speakerConditioning: whom, sight: sight, layers: layers
                )
            }
        }
    }

    /// Whisper-only readers that keep non-whisper add-ons (such as the English
    /// café `.orlora` sidecar) off on whispered takes.
    var whisperReaders: [SecondEar.Language: SecondEarSource.Reader] {
        guard isEnabled, ears[.english] != nil, state(of: .english).isReady else { return [:] }
        return [.english: { [weak self, turn] samples, first in
            await self?.read(samples, knowing: first, .english, turn: turn) {
                await $0.readWhisper(samples, knowing: first)
            }
        }]
    }

    /// The English one for a whisper in another language it knows, if it is ready and has its lesson.
    /// - Parameter personal: the languages of the person's keyboards and system.
    func tongue(personal: [String]) -> WhisperTongue? {
        guard hearsVoicesInEnglish else { return nil }
        return WhisperTongue(personal: Set(personal), judge: Self.language) { [weak self, turn] samples, first, voice, language in
            // Without him everybody's words would pass for his.
            guard let person = SpeakerConditioning(voice) else { return nil }
            return await self?.read(samples, knowing: first, .english, turn: turn) {
                await $0.readWhisper(samples, knowing: first, person: person, language: language)
            }
        }
    }

    /// The helper languages currently enabled and ready to read audio by themselves.
    var readyLanguages: Set<SecondEar.Language> {
        guard isEnabled else { return [] }
        return Set(ears.keys.filter { state(of: $0).isReady && mayWriteAlone($0) })
    }

    /// Whether the Russian one here is `TheWhisperEar`: it writes down strangers and
    /// noise as well, so its words go in only where Ramble's own model hears them too.
    var russianNeverWritesAlone: Bool { ears[.russian] is TheWhisperEar }
    private func mayWriteAlone(_ language: SecondEar.Language) -> Bool { language != .russian || !russianNeverWritesAlone }

    /// Reads `samples` without Voice Lock, for an explicit "Read again without
    /// the Lock" retry when Voice 5.1 had no word. Splits audio longer than
    /// `SecondEarSource.longestTake` into bounded pieces and fails the whole
    /// reading if any piece fails.
    func readWithoutLock(_ samples: [Float], language: SecondEar.Language) async -> String? {
        guard isEnabled, state(of: language).isReady, ears[language] != nil, mayWriteAlone(language),
              !samples.isEmpty else { return nil }
        let turn = self.turn
        return await LoudEmptyTake.readInPieces(samples) { slice in
            if language == .english {
                if let clean = await self.read(slice, knowing: "", .english, turn: turn, clean: {
                    await $0.readClean(slice, knowing: "", person: nil)
                }) {
                    return clean
                }
                guard !Task.isCancelled else { return nil }
                return await self.read(slice, knowing: "", .english, turn: turn)
            }
            return await self.read(slice, knowing: "", language, turn: turn)
        }
    }

    /// The English one as it writes for a reader; see `LeadingEnglish`. `voice` is
    /// what the Lock knows of a sound: where the lesson for that lies beside the
    /// English one, it writes only what the person says. `unseen` is the person for a
    /// sound whose voices the reading itself has looked at.
    func cleanEnglish(
        voice: LeadingEarSource.Listener?,
        unseen: @escaping @Sendable (_ mark: [Float]) async -> SpeakerConditioning?
    ) -> LeadingEnglishSource? {
        guard isEnabled, ears[.english] != nil, state(of: .english).isReady else { return nil }
        @Sendable func conditioning(_ person: LeadingEnglishSource.Person?) async -> SpeakerConditioning? {
            switch person {
            case nil: nil
            case .known(let voice): SpeakerConditioning(voice)
            case .unseen(let mark): await unseen(mark)
            }
        }
        return LeadingEnglishSource(
            voice: hearsVoicesInEnglish ? voice : nil,
            hearAhead: { [weak self, turn] samples, person in
                let whom = await conditioning(person)
                guard person == nil || whom != nil else { return }
                await self?.hearAhead(samples, person: whom, turn: turn)
            },
            readWhisper: { [weak self, turn] samples, first, person in
                let whom = await conditioning(person)
                guard person == nil || whom != nil else { return nil }
                return await self?.read(samples, knowing: first, .english, turn: turn) {
                    await $0.readCleanWhisper(samples, knowing: first, person: whom)
                }
            },
            hearAheadWhisper: { [weak self, turn] samples, person in
                let whom = await conditioning(person)
                guard person == nil || whom != nil else { return }
                await self?.hearAheadWhisper(samples, person: whom, turn: turn)
            },
            read: { [weak self, turn] samples, first, person in
                let whom = await conditioning(person)
                // Without him everybody's words would pass for his.
                guard person == nil || whom != nil else { return nil }
                return await self?.read(samples, knowing: first, .english, turn: turn) {
                    await $0.readClean(samples, knowing: first, person: whom)
                }
            }
        )
    }

    /// Opens what tells whether a mouth is that of the voice. Without it nobody reads lips.
    @ObservationIgnored var loadEnglishGuard: CohereSecondEar.GuardLoader = {
        OreEnglishGuard(file: $0, eyesSHA256: $1)
    }

    /// The matched helper has not qualified for ordinary dictation.
    /// A private build can replay it from an isolated sibling folder.
    var experimentalPictures: EnglishPictureLesson? {
        #if arch(arm64) && RAMBLE_PAIRED_PICTURES_TRIAL
        guard ProcessInfo.processInfo.environment["RAMBLE_ENGLISH_PICTURES"] == "matched60",
              let ear = ears[.english] as? CohereSecondEar else { return nil }
        return .matched60(at: ear.file.deletingLastPathComponent().appending(path: "Matched60"))
        #else
        return nil
        #endif
    }

    /// Choose the lip file from the same inventory, even when this take needs no helper.
    func englishEyes(ifNeeded: Bool, lesson: EnglishPictureLesson? = nil) -> EnglishEyesSource? {
        guard ifNeeded, hearsVoicesInEnglish, let ear = ears[.english] as? CohereSecondEar else {
            if let file = unopened[.english] ?? ears[.english]?.file { lookForEnglishEyes(beside: file) }
            return nil
        }
        let unavailable: @Sendable () -> Void = { EngineNotes.note("English helper eyes unavailable") }
        let found = ear.hasEyesFiles(unavailable: unavailable)
        if hasEnglishEyes != found { hasEnglishEyes = found }
        guard found else { return nil }
        return EnglishEyesSource(
            open: { [weak self, weak ear, loadEnglishGuard] digest in
                guard let ear else { return nil }
                let judge = await ear.openEyes(
                    digest: digest, lesson: lesson, load: loadEnglishGuard, unavailable: unavailable
                )
                await self?.englishEyesOpened(judge != nil)
                return judge
            },
            read: { [weak self, turn] samples, first, voice, pictures, offset in
                await self?.read(samples, knowing: first, .english, turn: turn) { reader in
                    await (reader as? CohereSecondEar)?.readWithEyes(
                        samples, knowing: first, voice: voice, pictures: pictures, sampleOffset: offset
                    )
                }
            }
        )
    }

    /// Keep the reader, lesson and camera model chosen for this take. Replacing
    /// the reader or disabling it invalidates a result already in flight.
    func installedWhisperTeacher(eyes: LipReadingPolicy.LocalModelPath) -> EnglishEyesSource.WhisperPermission? {
        guard hearsVoicesInEnglish, let ear = ears[.english] as? CohereSecondEar,
              let files = ear.installedWhisperFiles(camera: URL(filePath: eyes.path)) else { return nil }
        return { [weak self, weak ear, turn] in
            guard let self, let ear, self.turn == turn, self.hearsVoicesInEnglish,
                  (self.ears[.english] as? CohereSecondEar) === ear else { return false }
            return files()
        }
    }

    /// The files with which the English one reads lips, too. They know one lip
    /// file, the shared one, so while they are here that one opens for everybody.
    private(set) var hasEnglishEyes = false
    /// They are here and did not open.
    private var refusedEnglishEyes = false
    /// The English one follows the person's voice, and could not follow the lips.
    var lacksEnglishEyes: Bool { hearsVoicesInEnglish && (!hasEnglishEyes || refusedEnglishEyes) }

    private func lookForEnglishEyes(beside file: URL) {
        let found = CohereSecondEar.hasEyesFiles(beside: file)
        if hasEnglishEyes != found { hasEnglishEyes = found }
    }

    func englishEyesOpened(_ didOpen: Bool) {
        if refusedEnglishEyes == didOpen { refusedEnglishEyes = !didOpen }
    }

    /// Whether the English one is ready and has its lesson.
    var hearsVoicesInEnglish: Bool { isEnabled && state(of: .english).isReady && ears[.english]?.hearsVoices == true }

    /// The take already chose its reader at key-down.
    private func hearAhead(_ samples: [Float], person: SpeakerConditioning?, turn: Int) async {
        guard isEnabled, turn == self.turn else { return }
        await ears[.english]?.hearAhead(samples, person: person)
    }

    private func hearAheadWhisper(_ samples: [Float], person: SpeakerConditioning?, turn: Int) async {
        guard isEnabled, turn == self.turn else { return }
        await ears[.english]?.hearAheadWhisper(samples, person: person)
    }

    /// Whether the Russian one is ready and has its lesson.
    var canLead: Bool { isEnabled && state(of: .russian).isReady && leadingEar?.isHere == true }

    /// Whether the dictation that begins now will most likely be an English one.
    var isWrittenNext: Bool { next == .english }

    /// What a Russian dictation with Voice Lock is led by, where the lesson lies
    /// beside the Russian one. `voice` is what the Lock knows of a take.
    func leading(voice: @escaping LeadingEarSource.Listener) -> LeadingEarSource? {
        guard canLead else { return nil }
        return LeadingEarSource(voice: voice) { [weak self, turn] samples, pieces, voice in
            await self?.readLeading(samples, pieces: pieces, voice: voice, turn: turn)
        }
    }

    private func readLeading(
        _ samples: [Float], pieces: [Range<Int>], voice: LeadingEarSource.Voice, turn: Int
    ) async -> [[ASRResult.Word]]? {
        guard isEnabled, turn == self.turn, let ear = ears[.russian], let leadingEar else { return nil }
        restAllButOne(keeping: .russian)
        let words = await leadingEar.read(samples, pieces: pieces, voice: voice)
        // As in `read`: the switch can go off before the read begins.
        if !isEnabled { ear.rest() }
        guard !Task.isCancelled, turn == self.turn, ears[.russian] === ear else { return nil }
        return words
    }

    /// A dictation begins: what it will most likely ask is brought into memory
    /// while the person speaks, so that nobody waits for the disk afterwards.
    func prepare() {
        guard isEnabled else { return }
        let ready = ears.filter { state(of: $0.key).isReady }
        let warm = (last ?? resident).flatMap { ready[$0] == nil ? nil : $0 } ?? next
        if SecondEarModel.mayStayOpenTogether(memory: memory) {
            for (language, ear) in ready { use(ear.file, for: language, warming: true) }
        } else if let warm, let ear = ready[warm] {
            if resident != warm { restAllButOne(keeping: warm) }
            use(ear.file, for: warm, warming: true)
        }
        if ready[.russian] != nil, SecondEarModel.mayStayOpenTogether(memory: memory) || warm == .russian {
            leadingEar?.prepare()
        }
        if recheckReplacements() {
            restAllButOne()
            Task { await onChange() }
        }
    }

    /// A file rejected during warm-up is no longer among the ready ones.
    /// Someone can replace it by hand without reopening Settings.
    private func recheckReplacements() -> Bool {
        var changed = false
        for (language, ear) in ears where state(of: language).requiresRepair && !busy.contains(language) {
            guard let stamp = SecondEarFileStamp(of: ear.file), stamp != prepared[language] else { continue }
            use(ear.file, for: language)
            changed = true
        }
        return changed
    }

    /// Frees temporary CPU and shared Metal scratch buffers after a pause while
    /// keeping the mapped models ready.
    func trimMemory() { ears.values.forEach { $0.trimMemory() } }

    /// Each reader queues this behind any preparation already under way.
    func rest() { ears.values.forEach { $0.rest() } }

    private func read(
        _ samples: [Float], knowing first: String, _ language: SecondEar.Language, turn: Int,
        clean: ((any SecondEarReading) async -> String?)? = nil
    ) async -> String? {
        guard isEnabled, turn == self.turn, let ear = ears[language] else { return nil }
        restAllButOne(keeping: language)
        let text = if let clean { await clean(ear) } else { await ear.read(samples, knowing: first) }
        // The switch can go off before the read reaches the reader's queue.
        if !isEnabled { ear.rest() }
        // A quick off and on leaves the switch on, but revokes this answer, even a blank.
        // So does removing the model or another file in its place, meanwhile.
        guard !Task.isCancelled, turn == self.turn, ears[language] === ear else { return nil }
        return text
    }

    private func askSure<Answer: Sendable>(
        turn: Int, _ ask: @Sendable (CohereSecondEar) async -> Answer?
    ) async -> Answer? {
        guard isEnabled, turn == self.turn, let ear = ears[.english] as? CohereSecondEar else { return nil }
        restAllButOne(keeping: .english)
        let answer = await ask(ear)
        if !isEnabled { ear.rest() }
        guard !Task.isCancelled, turn == self.turn, ears[.english] === ear else { return nil }
        return answer
    }

    private var next: SecondEar.Language? {
        let ready = SecondEar.Language.allCases.filter { ears[$0] != nil && state(of: $0).isReady }
        return last.flatMap { ready.contains($0) ? $0 : nil } ?? ready.first
    }

    private func restAllButOne(keeping reader: SecondEar.Language? = nil) {
        guard !SecondEarModel.mayStayOpenTogether(memory: memory) else { return }
        resident = reader ?? next
        for (language, ear) in ears where language != resident { ear.rest() }
    }

    // MARK: English

    /// Whether the system takes a text in Latin letters for English. It was
    /// measured with this number: it finds 98.5 to 99.7 of 100 English
    /// dictations and takes 2 of 1,000 in 25 other languages for English.
    nonisolated static func isEnglish(_ text: String) -> Bool { language(of: text) == "en" }

    /// The language of a text such as "it", where the system is sure of it: one of `among`,
    /// or any at all where that is empty.
    nonisolated static func language(of text: String, among: Set<String> = []) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = among.map(NLLanguage.init(rawValue:))
        recognizer.processString(text)
        guard let best = recognizer.languageHypotheses(withMaximum: 1).first, best.value >= 0.8 else { return nil }
        return best.key.rawValue
    }
}
