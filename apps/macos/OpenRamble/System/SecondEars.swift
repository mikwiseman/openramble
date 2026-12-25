import DictationCore
import Foundation
import LocalASR
import NaturalLanguage
import Observation

/// The recognizer a dictation is read with once more; see `OreSecondEar` and
/// `CohereSecondEar`.
protocol SecondEarReading: Sendable {
    var file: URL { get }
    func prepare(isWhole: (@Sendable (Bool) -> Void)?)
    /// `first` is what Ramble's own model wrote for the same samples.
    func read(_ samples: [Float], knowing first: String) async -> String?
    func rest()
}

extension OreSecondEar: SecondEarReading {
    /// It reads a take in one go and has no use for them.
    func read(_ samples: [Float], knowing _: String) async -> String? { await read(samples) }
}
extension CohereSecondEar: SecondEarReading {}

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
        case .russian: OreSecondEar(file: file)
        case .english: CohereSecondEar(file: file)
        }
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
    @ObservationIgnored private var ears: [SecondEar.Language: any SecondEarReading] = [:]
    /// Which version of the file the last preparation was for.
    @ObservationIgnored private var prepared: [SecondEar.Language: SecondEarFileStamp] = [:]
    /// Files found or due for another check while off, including new downloads.
    @ObservationIgnored private var unopened: [SecondEar.Language: URL] = [:]
    /// A long take can keep a reader across a change of the switch.
    @ObservationIgnored private var turn = 0
    /// Downloading or being removed: the store's own word is final until then.
    @ObservationIgnored private var busy: Set<SecondEar.Language> = []
    /// The one that was asked last. The next dictation is most likely for it too.
    @ObservationIgnored private var last: SecondEar.Language?

    /// - Parameter folder: where the speech models are.
    func open(_ models: [SecondEarModel], in folder: URL, downloader: any ModelDownloading) {
        self.models = models
        self.folder = folder
        for model in models {
            guard let manifest = model.manifest,
                  let layout = try? ModelInstallLayout(manifest: manifest, root: folder) else { continue }
            downloaded[model.language] = manifest.files.first.flatMap {
                try? layout.destination(for: $0, inside: layout.engineDirectory)
            }
            stores[model.language] = ModelStore(manifest: manifest, layout: layout, downloader: downloader)
        }
    }

    // MARK: What there is

    func state(of language: SecondEar.Language) -> ModelState { states[language] ?? .notInstalled }

    /// Whether Ramble can download it. If not, it can't bring it back either.
    func canDownload(_ language: SecondEar.Language) -> Bool { stores[language] != nil }

    /// What its button downloads.
    func megabytes(of language: SecondEar.Language) -> Int {
        let bytes = models.first { $0.language == language }?.manifest?.totalByteCount ?? 0
        return Int((bytes + 500_000) / 1_000_000)
    }

    /// Whether Settings speaks of it: something of it is here, or it can be had
    /// and the person knows the language.
    func isShown(_ language: SecondEar.Language) -> Bool {
        guard let state = states[language] else { return false }
        return state != .notInstalled || canDownload(language) && (known.contains(language) || spoken.contains(language))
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
            let found = await stores[model.language]?.refreshState() ?? .notInstalled
            // Meanwhile the person may have pressed its button.
            guard !busy.contains(model.language) else { continue }
            if found.isReady, let file = downloaded[model.language] {
                use(file, for: model.language)
            } else if let file = model.placedFile(inModels: folder) {
                use(file, for: model.language)
            } else {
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
        if isNew { ears[language] = makeEar(language, file) }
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
        unopened[language] = nil
        ears[language]?.rest()
        ears[language] = nil
        states[language] = .deleting
        Task {
            await store.delete()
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

    /// A dictation begins: what it will most likely ask is brought into memory
    /// while the person speaks, so that nobody waits for the disk afterwards.
    func prepare() {
        guard isEnabled else { return }
        let ready = ears.filter { state(of: $0.key).isReady }
        guard !ready.isEmpty else { return }
        if SecondEarModel.mayStayOpenTogether(memory: memory) {
            for (language, ear) in ready { use(ear.file, for: language, warming: true) }
        } else if let next, let ear = ready[next] {
            use(ear.file, for: next, warming: true)
        }
    }

    /// Each reader queues this behind any preparation already under way.
    func rest() { ears.values.forEach { $0.rest() } }

    private func read(
        _ samples: [Float], knowing first: String, _ language: SecondEar.Language, turn: Int
    ) async -> String? {
        guard isEnabled, turn == self.turn, let ear = ears[language] else { return nil }
        last = language
        restAllButOne()
        let text = await ear.read(samples, knowing: first)
        // The switch can go off before the read reaches the reader's queue.
        if !isEnabled { ear.rest() }
        return text
    }

    private var next: SecondEar.Language? {
        let ready = SecondEar.Language.allCases.filter { ears[$0] != nil && state(of: $0).isReady }
        return last.flatMap { ready.contains($0) ? $0 : nil } ?? ready.first
    }

    private func restAllButOne() {
        guard !SecondEarModel.mayStayOpenTogether(memory: memory) else { return }
        for (language, ear) in ears where language != next { ear.rest() }
    }

    // MARK: English

    /// Whether the system takes a text in Latin letters for English. It was
    /// measured with this number: it finds 98.5 to 99.7 of 100 English
    /// dictations and takes 2 of 1,000 in 25 other languages for English.
    nonisolated static func isEnglish(_ text: String) -> Bool {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        return (recognizer.languageHypotheses(withMaximum: 1)[.english] ?? 0) >= 0.8
    }
}
