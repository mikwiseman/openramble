import DictationCore
import Foundation
import LocalASR
import Observation

/// Bridges `VoicePackStore` to `AppState` and the Voice/Settings views.
///
/// Nothing is downloaded that nobody asked for: `installMissing()` answers a
/// button and `switchOn(_:)` a switch. One download runs at a time, the others
/// wait for their turn. `AppState` hears when files land or are removed.
@MainActor
@Observable
final class VoicePackController {
    private(set) var snapshot = VoicePackSnapshot()
    private(set) var plan = VoiceBundlePlan(onlyMyVoice: false, readsMyLips: false)
    /// Cached primary ready files per item so synchronous callers (such as
    /// `resolvedEyesModelPath()`) can read them without awaiting the actor.
    private(set) var readyFiles: [VoiceBundleItem: URL] = [:]

    /// What was asked for and isn't here yet, the oldest first.
    private(set) var asked: [[VoiceBundleItem]] = [] { didSet { keepWishes() } }
    /// What is being stopped or deleted.
    private var leaving: Set<VoiceBundleItem> = []
    /// Why a language's model did not come, for its row. The layers have none, and nobody reads theirs.
    private(set) var problems: [VoiceBundleItem: String] = [:]

    /// The files that follow "Only me" and "Read my lips", as one row.
    private static let helpers: [VoiceBundleItem] = [.cleaner, .lips, .lipReader]
    /// What comes behind the lips and goes with them, and is named nowhere (`SeeingLayersRule`).
    private static let layers: [VoiceBundleItem] = [.seeingLayers]

    /// Of the helpers alone. A language's model has its own row and its own switch.
    var summary: VoiceBundleSummary {
        let helpers = offered.only(Set(Self.helpers), beside: .seeingLayers)
        let wait = asked.first { !Set(Self.helpers).isDisjoint(with: $0) && $0 != fetched }
        return (wait.map(helpers.waiting) ?? helpers).summary(for: obtainable, formatError: ModelStatus.message(for:))
    }

    /// Which of the two models for Russian its row and its switch are about.
    private(set) var russian = VoiceBundleItem.russianHelper

    /// The other one may stay on the Mac, but it doesn't go on coming.
    func useRussian(_ item: VoiceBundleItem) {
        let before = russian
        guard item != before else { return }
        giveUp { $0 == [before] }
        russian = item
    }

    func item(for language: SecondEar.Language) -> VoiceBundleItem {
        language == .russian ? russian : VoiceBundleItem(language)
    }

    /// How far the model for `language` is.
    func model(for language: SecondEar.Language) -> LanguageModelState {
        let item = item(for: language)
        // The last click counts, also while an earlier one is still being carried out.
        if leaving.contains(item) { return asked.contains([item]) ? .waiting(isNext: mayFetchModels()) : .removing }
        switch snapshot.states[item] ?? .notInstalled {
        case let .ready(isManaged): return .on(isManaged: isManaged)
        case .deleting: return .removing
        case let .downloading(received, total): return .downloading(receivedBytes: received, totalBytes: total)
        case .verifying: return .verifying
        case .repairRequired where !asked.contains([item]): return .damaged(problems[item])
        case .notInstalled, .failed, .repairRequired:
            if asked.contains([item]) { return .waiting(isNext: mayFetchModels()) }
            return problems[item].map(LanguageModelState.failed) ?? .off
        }
    }

    /// What its switch downloads.
    func megabytes(for language: SecondEar.Language) -> Int {
        VoiceBundleSummary.megabytes(snapshot.byteCounts[item(for: language)] ?? 0)
    }

    func isOnItsWay(_ item: VoiceBundleItem) -> Bool {
        asked.contains { $0.contains(item) } || snapshot.states[item]?.isBusy == true
    }

    /// Several files that somebody wanted with one click, as one download.
    func download(of items: [VoiceBundleItem]) -> OneDownload {
        var all = OneDownload()
        for item in items {
            let bytes = snapshot.byteCounts[item] ?? 0
            all.total += bytes
            switch snapshot.states[item] ?? .notInstalled {
            case .ready: all.received += bytes
            case let .downloading(received, _):
                all.received += received
                all.isOnItsWay = true
            case .verifying:
                all.received += bytes
                all.isOnItsWay = true
                all.isChecking = true
            case .notInstalled, .repairRequired, .failed, .deleting:
                if isOnItsWay(item) {
                    all.isOnItsWay = true
                } else {
                    all.missing += bytes
                    all.problem = all.problem ?? problem(of: item)
                }
            }
        }
        return all
    }

    /// Why it isn't here, in words.
    private func problem(of item: VoiceBundleItem) -> String? {
        if item.language != nil { return problems[item] }
        guard case let .failed(reason, _) = summary.phase else { return nil }
        return reason
    }

    /// The plan without the files that nobody can get yet.
    private var obtainable: VoiceBundlePlan {
        plan.obtainable(states: offered.states, canDownload: offered.canDownload)
    }

    /// Whether a file is on this Mac or can be downloaded.
    func canHave(_ item: VoiceBundleItem) -> Bool {
        item.isObtainable(states: offered.states, canDownload: offered.canDownload)
    }

    /// A lip reader that would never be asked is not offered. What is here already
    /// can be repaired anywhere.
    private var offered: VoicePackSnapshot {
        let isHere = (snapshot.states[.lipReader] ?? .notInstalled) != .notInstalled
        return isHere || isMacBook && offersLipReader ? snapshot : snapshot.withoutOffering(.lipReader)
    }

    /// The lips only take part in a whisper that the MacBook's own three microphones heard,
    /// aimed at the person, which no Intel Mac does.
    @ObservationIgnored var isMacBook = EarlyAccess.isOffered && ThisMac.isMacBook

    /// False in a version in which the lips rest.
    @ObservationIgnored var offersLipReader = true

    /// Whether any extra model is on this Mac or can be downloaded. Where none
    /// is, no sentence in the app speaks of them.
    var canHaveAny: Bool { VoiceBundleItem.allCases.contains(where: canHave) }

    @ObservationIgnored var computePlan: @MainActor () -> VoiceBundlePlan = {
        VoiceBundlePlan(onlyMyVoice: false, readsMyLips: false)
    }
    /// Whether a language's model may be fetched: Ramble's own comes first, since
    /// nothing can be dictated without it.
    @ObservationIgnored var mayFetchModels: @MainActor () -> Bool = { true }
    @ObservationIgnored var onExtraModelsRemoved: @MainActor () -> Void = {}
    @ObservationIgnored var onFilesChanged: @MainActor (_ lipsChanged: Bool) async -> Void = { _ in }
    /// The lip reader was downloaded, or deleted.
    @ObservationIgnored var onLipReader: @MainActor (_ isHere: Bool) -> Void = { _ in }

    @ObservationIgnored private var store: VoicePackStore?
    @ObservationIgnored private var hasLooked = false
    @ObservationIgnored private var watchTask: Task<Void, Never>?
    @ObservationIgnored private var fetching: Task<Void, Never>?
    /// What `fetching` is for.
    private var fetched: [VoiceBundleItem]?
    /// The person stopped what `fetching` is for. What was asked for since then counts.
    @ObservationIgnored private var isGivenUp = false
    @ObservationIgnored private var removing: Task<Void, Never>?
    @ObservationIgnored private var removals = 0
    /// Languages whose files were read whole already, because the engine refused them.
    @ObservationIgnored private var doubted: Set<SecondEar.Language> = []

    /// Where the languages stay that were switched on and aren't here yet: a
    /// download takes minutes, and an update or a restart can come in between.
    @ObservationIgnored var wishes: UserDefaults?
    static let wishesKey = "modelsOnTheirWay"
    @ObservationIgnored private var knowsWishes = false

    deinit {
        watchTask?.cancel()
        fetching?.cancel()
        removing?.cancel()
    }

    func open(modelsRoot: URL, downloader: any ModelDownloading, cleanerOwnerFileURL: URL? = nil) {
        open(VoicePackStore(modelsRoot: modelsRoot, downloader: downloader, cleanerOwnerFileURL: cleanerOwnerFileURL))
    }

    func open(_ store: VoicePackStore) {
        watchTask?.cancel()
        self.store = store
        updatePlan()
        watchTask = Task { @MainActor [weak self] in
            let stream = await store.snapshots()
            for await next in stream {
                guard let self, !Task.isCancelled else { break }
                self.snapshot = next
            }
        }
    }

    func updatePlan() {
        plan = computePlan()
    }

    func refresh() async {
        updatePlan()
        guard let store else { return }
        let seen = await store.refresh()
        // Another store may have been opened meanwhile, and this one is over.
        guard store === self.store else { return }
        snapshot = seen
        // What lies there at the first look is news for the rest of the app, but
        // the engine found it by itself when it loaded.
        let isFirstLook = !hasLooked
        let beforeLips = readyFiles[.lips]
        await syncReadyFiles(from: store)
        if readyFiles[.lips] != beforeLips {
            await onFilesChanged(!isFirstLook)
        }
        takeUpWishes()
    }

    /// What was switched on before Ramble quit and never came starts again.
    private func takeUpWishes() {
        guard let wishes, !knowsWishes else { return }
        knowsWishes = true
        let languages = (wishes.stringArray(forKey: Self.wishesKey) ?? []).compactMap(SecondEar.Language.init(rawValue:))
        for language in languages where readyFiles[item(for: language)] == nil { switchOn(language) }
        keepWishes()
    }

    private func keepWishes() {
        guard let wishes, knowsWishes else { return }
        let languages = asked.joined().compactMap { $0.language?.rawValue }
        if languages.isEmpty {
            wishes.removeObject(forKey: Self.wishesKey)
        } else {
            wishes.set(languages, forKey: Self.wishesKey)
        }
    }

    /// Starts one combined download for every missing item in the current plan.
    /// Must only be invoked from an explicit button press.
    /// - Parameter only: What the button named, where it isn't all of them.
    func installMissing(only named: Set<VoiceBundleItem>? = nil) {
        updatePlan()
        let wanted = obtainable.wanted.filter { named?.contains($0) ?? true }
        guard store != nil, leaving.isDisjoint(with: wanted), !wanted.isEmpty,
              !asked.contains(where: { !Set($0).isDisjoint(with: wanted) }) else { return }
        asked.append(wanted)
        goOn()
    }

    func cancelInstall() {
        giveUp { !Set(Self.helpers).isDisjoint(with: $0) }
    }

    func removeInstalled() {
        guard asked.allSatisfy(Set(Self.helpers).isDisjoint(with:)) else { return }
        onExtraModelsRemoved()
        stopSeeingLayers()
        remove(Self.helpers + Self.layers) { [weak self] in self?.onExtraModelsRemoved() }
    }

    // MARK: What lets the English model see the lips

    /// What the click that turns the lips on downloads beside the models that their card names.
    /// Whoever agreed to it once and didn't get it isn't asked again before Ramble starts anew.
    var comesAlongWithTheLips: [VoiceBundleItem] {
        guard problems[.seeingLayers] == nil,
              SeeingLayersRule.comeAlong(here: Set(readyFiles.keys), canDownload: offered.canDownload) else { return [] }
        return Self.layers
    }

    /// Fetches it once both models are here. Without it the lips are read as before, so nothing
    /// is said about it, also if it doesn't come. The next click on the lips tries again.
    func fetchSeeingLayers() {
        updatePlan()
        // By the files and not by the states: an older message of the store can still come in when a
        // download is over, and then the layers would never come.
        guard store != nil, !asked.contains(Self.layers), leaving.isDisjoint(with: SeeingLayersRule.models + Self.layers),
              SeeingLayersRule.isTheirTurn(in: plan, here: Set(readyFiles.keys), canDownload: offered.canDownload)
        else { return }
        asked.append(Self.layers)
        goOn()
    }

    func stopSeeingLayers() {
        giveUp { $0 == Self.layers }
    }

    // MARK: A language's model

    /// The person switched it on: it comes as soon as it is its turn.
    func switchOn(_ language: SecondEar.Language) {
        let item = item(for: language)
        guard store != nil, canHave(item), !asked.contains([item]) else { return }
        problems[item] = nil
        doubted.remove(language)
        asked.append([item])
        goOn()
    }

    /// The person switched it off: what is on its way stops, and what is here goes,
    /// a damaged one that was about to come anew too.
    func switchOff(_ language: SecondEar.Language) {
        let item = item(for: language)
        problems[item] = nil
        giveUp { $0 == [item] }
        if SeeingLayersRule.models.contains(item) { stopSeeingLayers() }
        remove([item]) {}
    }

    /// The engine refused the file of a model that counts as whole here. A disk
    /// can lose a part of a file and keep its size and time, and then the row
    /// would go on saying "on". So the file is read whole, once.
    func doubt(_ language: SecondEar.Language) {
        guard let store, case .on(isManaged: true) = model(for: language),
              doubted.insert(language).inserted else { return }
        let item = item(for: language)
        Task { @MainActor [weak self] in
            let next = await store.readEveryByte(of: item)
            self?.snapshot = next
            await self?.syncReadyFiles(from: store)
        }
    }

    // MARK: One after the other

    /// Fetches what is next, if nothing is on its way already.
    func goOn() {
        guard let store, fetching == nil, removing == nil,
              let next = asked.first(where: { mayFetchModels() || $0.allSatisfy { $0.language == nil } })
        else { return }
        fetched = next
        isGivenUp = false
        let beforeLips = readyFiles[.lips], beforeReader = readyFiles[.lipReader]
        fetching = Task { @MainActor [weak self] in
            let outcome = await store.install(next)
            guard let self else { return }
            // Stopped in the moment it arrived: the person's last word counts.
            if self.isGivenUp, !self.asked.contains(next), outcome == .completed { _ = await store.remove(next) }
            // A repair that failed leaves the damaged files, and the row says so.
            self.snapshot = outcome == .completed ? await store.currentSnapshot() : await store.refresh()
            // Switched off and on again meanwhile, it still has its turn before it.
            if !self.isGivenUp { self.asked.removeAll { $0 == next } }
            self.fetched = nil
            for item in next where item.language != nil || Self.layers.contains(item) {
                self.problems[item] = Self.problem(of: outcome)
            }
            await self.syncReadyFiles(from: store)
            if self.readyFiles[.lipReader] != beforeReader { self.onLipReader(self.readyFiles[.lipReader] != nil) }
            await self.onFilesChanged(self.readyFiles[.lips] != beforeLips)
            self.fetching = nil
            if !Set(next).isDisjoint(with: SeeingLayersRule.models) { self.fetchSeeingLayers() }
            self.goOn()
        }
    }

    private func giveUp(_ isIt: ([VoiceBundleItem]) -> Bool) {
        let isOnItsWay = fetched.map(isIt) == true
        asked.removeAll(where: isIt)
        guard isOnItsWay, let store else { return }
        isGivenUp = true
        Task { await store.cancelInstall() }
    }

    private func remove(_ items: [VoiceBundleItem], then: @escaping @MainActor () -> Void) {
        guard let store else { return }
        let before = removing, beforeLips = readyFiles[.lips], beforeReader = readyFiles[.lipReader]
        removals += 1
        let mine = removals
        leaving.formUnion(items)
        removing = Task { @MainActor [weak self] in
            await before?.value
            let left = await store.remove(items)
            guard let self else { return }
            self.snapshot = left
            then()
            await self.syncReadyFiles(from: store)
            if self.readyFiles[.lipReader] != beforeReader { self.onLipReader(self.readyFiles[.lipReader] != nil) }
            await self.onFilesChanged(self.readyFiles[.lips] != beforeLips)
            // Another one may have been removed after it, and still be going.
            guard self.removals == mine else { return }
            self.leaving = []
            self.removing = nil
            self.goOn()
        }
    }

    private static func problem(of outcome: VoicePackInstallOutcome) -> String? {
        switch outcome {
        case .completed, .nothingToInstall, .cancelled: nil
        case .placeholderBlocked: L10n.tr("no public download address is published yet")
        case let .notEnoughDiskSpace(required, available):
            ModelStatus.message(for: .notEnoughDiskSpace(requiredBytes: required, availableBytes: available))
        case let .failed(_, error): ModelStatus.message(for: error)
        }
    }

    private func syncReadyFiles(from store: VoicePackStore) async {
        var files: [VoiceBundleItem: URL] = [:]
        for item in VoiceBundleItem.allCases {
            if let file = await store.readyPrimaryFile(for: item) {
                files[item] = file
            }
        }
        readyFiles = files
        hasLooked = true
    }
}
