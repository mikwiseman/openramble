import CoreAudio
import DictationAudio
import DictationCore
import Foundation
import Observation
import RambleCore

/// Recognizes one kept page of the game and cleans text for the end screen.
protocol GameRecognizing: Sendable {
    /// Recognizer's own text before the pipeline, or `nil` if recognition failed.
    /// `deviceUID` is the microphone UID that captured `samples`, resolved off
    /// the main actor when the microphone opened.
    func recognize(samples: [Float], withVoice: Bool, deviceUID: String?) async -> String?
    /// Snapshot the pipeline here. Both readings run on the writing queue.
    @MainActor func cleaner() -> @Sendable (String) -> String
}

/// Resolved microphone device and its stable Voice Lock UID, computed off the
/// main actor so Bluetooth queries never stall UI or hotkey delivery.
struct GameInputSelection: Sendable {
    let deviceID: AudioDeviceID?
    let deviceUID: String?
}

/// Runs one session of "Reed aloud": microphone capture at 16 kHz, 50 ms
/// framing into `FfiGame`, speaker output through `GameNoiseOutput`, and
/// sequential background recognition of kept pages.
///
/// The sound of a page is in memory only, until its words are written or the
/// game is left. Nothing is written to disk, History, statistics, the
/// dictionary, the clipboard, or any log.
@MainActor
@Observable
final class GameRunner: GameRunning {
    /// Capture rate expected from `MicrophoneAudioSource`, in Hz.
    nonisolated static let sampleRate = 16_000
    /// Exact microphone sample count per game frame (50 ms at 16 kHz).
    nonisolated static let frameSamples = 800
    /// Absolute sample level counted as clipped.
    nonisolated static let clipThreshold = 0.999
    /// Preference key storing the index of the story that comes next.
    nonisolated static let nextStoryPreferenceKey = "voiceGameNextStory"
    /// An open microphone that gives nothing for so long is lost, and the game
    /// halts. The first block may take twice that: headphones have to wake.
    nonisolated static let defaultStreamStallTimeout: Duration = .seconds(2.5)

    /// Every game's microphone opens and closes here, also that of a runner
    /// that was left meanwhile. Headphones can take seconds for either.
    private nonisolated static let microphoneQueue = DispatchQueue(
        label: "is.waiwai.dictation.game-mic",
        qos: .userInitiated
    )
    private nonisolated static let writingQueue = DispatchQueue(label: "is.waiwai.dictation.game-writing")

    let language: AppLanguage
    let stories: [FfiStory]
    let availableRounds: [GameRound]
    let whisperSets: [FfiWhisperSet]
    let twoSets: [FfiTwoLanguageSet]
    /// Whether the Whisper round passes Voice Lock speaker conditioning.
    /// `false` when launched ungated (before Voice Lock is enrolled).
    let usesVoiceLock: Bool
    private(set) var round: GameRound = .noise
    private(set) var story: Int
    private(set) var whisperSet = 0
    private(set) var twoSet = 0
    private(set) var view: FfiGameView?
    private(set) var outcome: FfiGameOutcome?
    private(set) var whisperView: FfiWhisperView?
    private(set) var whisperOutcome: FfiWhisperOutcome?
    private(set) var oneLine: WhisperPair?
    private(set) var twoView: FfiTwoView?
    private(set) var twoOutcome: FfiTwoOutcome?
    private(set) var writing = 0
    private(set) var isStarting = false
    private(set) var problem: String?
    /// Count of 800-sample frames fed to the active round in the current run.
    @ObservationIgnored private(set) var consumedFrameCount = 0
    /// In-memory marks of takes kept during the current round (spoken/whispered
    /// and language-change places). Cleared on `leave()`; never written or sent.
    @ObservationIgnored private(set) var keptMarks: [FfiTakeMark] = []

    /// The round that comes back when a visit to another one is over.
    @ObservationIgnored private var roundAfterVisit: GameRound?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let storyKey: String
    @ObservationIgnored private let resolveInput: @Sendable () -> GameInputSelection
    @ObservationIgnored private let makeMicrophone: @Sendable (AudioDeviceID?) -> any MeetingAudioSource
    @ObservationIgnored private let output: any GameNoiseOutput
    @ObservationIgnored private let recognizer: any GameRecognizing
    @ObservationIgnored private let requestMicrophoneAccess: @MainActor () -> Task<Bool, Never>
    @ObservationIgnored private let microphoneBusyReason: @MainActor () -> String?
    @ObservationIgnored private let streamStallTimeout: Duration?
    @ObservationIgnored private var input: GameInput?
    @ObservationIgnored private var captureTask: Task<Void, Never>?
    @ObservationIgnored private var stallTask: Task<Void, Never>?
    @ObservationIgnored private var writeTask: Task<Void, Never>?
    @ObservationIgnored var scorePage: @Sendable (FfiGame, FfiGameEvent) -> [FfiGameEffect] = { $0.step(event: $1) }
    @ObservationIgnored private var alignment: Alignment?
    @ObservationIgnored var onLeave: (() -> Void)?

    @ObservationIgnored private var game: FfiGame?
    @ObservationIgnored private var whisperGame: FfiWhisperGame?
    @ObservationIgnored private var twoGame: FfiTwoLanguagesGame?
    @ObservationIgnored private var currentWind: Double = 0
    /// Incremented on `leave()` and on starting a new story so late recognition
    /// results or frames from an abandoned run belong to nobody.
    @ObservationIgnored private var runID: UInt64 = 0
    @ObservationIgnored private var activeDeviceUID: String?
    @ObservationIgnored private var recordingPage: Int?
    @ObservationIgnored private var recordingMark: FfiTakeMark?
    @ObservationIgnored private var openPage = PageAudio()
    /// Kept pages that wait for their words. The first is being written.
    @ObservationIgnored private var pendingWrites: [KeptPage] = []
    @ObservationIgnored private var hasSavedAdvance = false
    /// A halt has asked for silence, and nothing has started the noise since.
    @ObservationIgnored private var isNoiseEnding = false
    /// The page that went best over the goose so far, for the end.
    @ObservationIgnored private var bestGoose: (understood: Int, texts: GooseTexts?)?

    init(
        language: AppLanguage,
        dictationLanguages: [String] = [],
        stories: [FfiStory]? = nil,
        whisperSets: [FfiWhisperSet]? = nil,
        twoSets: [FfiTwoLanguageSet]? = nil,
        whisperOnly: Bool = false,
        usesVoiceLock: Bool = true,
        defaults: UserDefaults = .standard,
        storyKey: String = GameRunner.nextStoryPreferenceKey,
        resolveInput: @escaping @Sendable () -> GameInputSelection = { GameInputSelection(deviceID: nil, deviceUID: nil) },
        makeMicrophone: @escaping @Sendable (AudioDeviceID?) -> any MeetingAudioSource,
        output: any GameNoiseOutput,
        recognizer: any GameRecognizing,
        requestMicrophoneAccess: @escaping @MainActor () -> Task<Bool, Never>,
        microphoneBusyReason: @escaping @MainActor () -> String? = { nil },
        streamStallTimeout: Duration? = GameRunner.defaultStreamStallTimeout
    ) {
        self.language = language
        self.usesVoiceLock = usesVoiceLock
        let loadedStories = whisperOnly ? [] : (stories ?? gameStories(language: language.rawValue))
        self.stories = loadedStories
        let loadedWhisper = whisperSets ?? gameWhisperSets(language: language.rawValue)
        self.whisperSets = loadedWhisper
        let pair = whisperOnly ? nil : GameRules.twoLanguagePair(dictationLanguages: dictationLanguages)
        let loadedTwo = whisperOnly ? [] : (twoSets ?? pair.map { gameTwoLanguageSets(from: $0.from, to: $0.to) } ?? [])
        self.twoSets = loadedTwo
        var rounds: [GameRound] = whisperOnly ? [] : [.noise]
        if !loadedWhisper.isEmpty { rounds.append(.whisper) }
        if !loadedTwo.isEmpty { rounds.append(.twoLanguages) }
        self.availableRounds = rounds
        if whisperOnly, !loadedWhisper.isEmpty {
            self.round = .whisper
        }
        self.defaults = defaults
        self.storyKey = storyKey
        self.story = Self.savedStoryIndex(in: defaults, key: storyKey, count: loadedStories.count)
        self.resolveInput = resolveInput
        self.makeMicrophone = makeMicrophone
        self.output = output
        self.recognizer = recognizer
        self.requestMicrophoneAccess = requestMicrophoneAccess
        self.microphoneBusyReason = microphoneBusyReason
        self.streamStallTimeout = streamStallTimeout
    }

    deinit {
        captureTask?.cancel()
        stallTask?.cancel()
        input?.close()
        writeTask?.cancel()
        output.stop()
    }

    /// Every sample of the player still in memory, for tests: the open page and
    /// those that wait for their words.
    var retainedAudioSampleCount: Int {
        pendingWrites.reduce(openPage.count) { $0 + $1.audio.count }
    }

    /// Measures one 800-sample frame: loudness in dB (floored at -120) and the
    /// fraction of samples at or above `clipThreshold`.
    static func measureFrame(_ samples: [Float]) -> (level: Double, clipped: Double) {
        guard !samples.isEmpty else { return (-120, 0) }
        var sumSq = 0.0
        var clipped = 0
        for sample in samples {
            let value = Double(sample)
            guard value.isFinite else { continue }
            sumSq += value * value
            if abs(value) >= clipThreshold { clipped += 1 }
        }
        let power = sumSq / Double(samples.count)
        let level = power > 0 ? max(-120, 10 * log10(power)) : -120
        return (level, Double(clipped) / Double(samples.count))
    }

    // MARK: - GameRunning

    private var isOnFront: Bool {
        view == nil && whisperView == nil && twoView == nil
    }

    private var isActiveOver: Bool {
        switch round {
        case .noise: view?.scene == .over
        case .whisper: whisperView?.scene == .over
        case .twoLanguages: twoView?.scene == .over
        }
    }

    private var isActivePaused: Bool {
        switch round {
        case .noise: view?.scene == .paused
        case .whisper: whisperView?.scene == .paused
        case .twoLanguages: twoView?.scene == .paused
        }
    }

    func chooseRound(_ next: GameRound) {
        guard isOnFront, !isStarting, availableRounds.contains(next) else { return }
        round = next
        roundAfterVisit = nil
    }

    /// Shows this round once and leaves the person's own choice as it was: it is
    /// back as soon as the game is left.
    func visit(_ next: GameRound) {
        let own = roundAfterVisit ?? round
        chooseRound(next)
        if round != own { roundAfterVisit = own }
    }

    func choose(_ index: Int) {
        guard isOnFront, !isStarting else { return }
        switch round {
        case .noise:
            if stories.indices.contains(index) { story = index }
        case .whisper:
            if whisperSets.indices.contains(index) { whisperSet = index }
        case .twoLanguages:
            if twoSets.indices.contains(index) { twoSet = index }
        }
    }

    func tryOneLine() {
        guard !isStarting, round != .twoLanguages, whisperSets.indices.contains(whisperSet),
              isOnFront || (isActiveOver && oneLine != nil) else { return }
        let set = whisperSets[whisperSet]
        let previous = whisperView?.lines.first { $0.delivery == .whispered }?.understood?.filter { $0 }.count
        guard let pair = WhisperPair(set: set, previousMatches: previous), isMicrophoneFree() else { return }
        if !isOnFront { end() }
        runID &+= 1
        round = .whisper
        oneLine = pair
        whisperGame = FfiWhisperGame(pages: [pair.page], language: set.language)
        openMicrophone(resuming: false)
    }

    func begin() {
        guard !isStarting else { return }
        let isNextSet: Bool
        if !isOnFront {
            guard isActiveOver else { return }
            isNextSet = true
        } else {
            isNextSet = false
        }
        guard isMicrophoneFree() else { return }

        switch round {
        case .noise:
            guard !stories.isEmpty else { return }
            let targetStory = isNextSet ? (story + 1) % stories.count : story
            if isNextSet {
                end()
                story = targetStory
            }
            runID &+= 1
            game = FfiGame(pages: stories[story].pages, language: language.rawValue)

        case .whisper:
            guard !whisperSets.isEmpty else { return }
            let targetSet = isNextSet ? (whisperSet + 1) % whisperSets.count : whisperSet
            if isNextSet {
                end()
                round = .whisper
                whisperSet = targetSet
            }
            runID &+= 1
            let set = whisperSets[whisperSet]
            oneLine = nil
            whisperGame = FfiWhisperGame(pages: set.pages, language: set.language)

        case .twoLanguages:
            guard !twoSets.isEmpty else { return }
            let targetSet = isNextSet ? (twoSet + 1) % twoSets.count : twoSet
            if isNextSet {
                end()
                round = .twoLanguages
                twoSet = targetSet
            }
            runID &+= 1
            let set = twoSets[twoSet]
            twoGame = FfiTwoLanguagesGame(pages: set.pages)
        }
        openMicrophone(resuming: false)
    }

    func say(_ wish: GameWish) {
        if isStarting, wish != .halt { return }
        if alignment != nil, wish != .halt {
            if alignment?.wish == nil { alignment?.wish = wish }
            return
        }
        switch wish {
        case .again:
            switch round {
            case .noise:
                guard let game else { return }
                apply(game.step(event: .again))
            case .whisper:
                guard let whisperGame else { return }
                applyWhisper(whisperGame.step(event: .again))
            case .twoLanguages:
                guard let twoGame else { return }
                applyTwo(twoGame.step(event: .again))
            }
            refreshView()
        case .next:
            switch round {
            case .noise:
                guard let game else { return }
                apply(game.step(event: .next))
            case .whisper:
                guard let whisperGame else { return }
                applyWhisper(whisperGame.step(event: .next))
            case .twoLanguages:
                guard let twoGame else { return }
                applyTwo(twoGame.step(event: .next))
            }
            refreshView()
        case .alone:
            guard round == .noise, let game else { return }
            apply(game.step(event: .alone))
            refreshView()
        case .halt:
            haltActiveGame()
        case .resume:
            resumeGame()
        }
    }

    func overTheGoose() async -> GooseTexts? {
        let mine = runID
        // The last pages may still be in writing, the goose's among them.
        while runID == mine, let task = writeTask {
            await task.value
        }
        guard runID == mine, view?.scene == .over else { return nil }
        return bestGoose?.texts
    }

    /// Halts any live game or pending start, recording `reason` as the problem
    /// shown on the paused screen (for example when microphone access is revoked).
    func haltWithProblem(_ reason: String) {
        if !isActiveOver {
            problem = reason
        }
        haltActiveGame()
    }

    /// A capture, sleep or lost output cuts even a fade already in progress.
    func interrupt() {
        output.stop()
        haltActiveGame(immediate: true)
    }

    func leave() {
        end()
        if let roundAfterVisit { round = roundAfterVisit }
        roundAfterVisit = nil
        onLeave?()
    }

    /// This run is over. Another one may follow it on the same page, and then
    /// the game isn't left.
    private func end() {
        output.stop()
        runID &+= 1
        stopMicrophone()
        writeTask?.cancel()
        writeTask = nil
        clearRunState()
        story = Self.savedStoryIndex(in: defaults, key: storyKey, count: stories.count)
    }

    func wind() -> Double {
        currentWind
    }

    func loud(_ guest: FfiGuest) -> Double {
        output.loud(guest)
    }

    func observeOutput(_ visible: Bool) {
        output.observeOutput(visible)
    }

    // MARK: - Session lifecycle

    private func clearRunState() {
        alignment = nil
        game = nil
        whisperGame = nil
        twoGame = nil
        view = nil
        outcome = nil
        whisperView = nil
        whisperOutcome = nil
        oneLine = nil
        twoView = nil
        twoOutcome = nil
        writing = 0
        isStarting = false
        problem = nil
        currentWind = 0
        consumedFrameCount = 0
        activeDeviceUID = nil
        recordingPage = nil
        recordingMark = nil
        openPage = PageAudio()
        pendingWrites.removeAll(keepingCapacity: false)
        keptMarks.removeAll(keepingCapacity: false)
        hasSavedAdvance = false
        isNoiseEnding = false
        bestGoose = nil
    }

    private func haltActiveGame(immediate: Bool = false) {
        stopMicrophone()
        currentWind = 0
        switch round {
        case .noise:
            guard let game else { return }
            alignment?.wish = nil
            if alignment != nil, let current = view, current.scene != .paused, current.scene != .over {
                alignment?.halt = true
                recordingPage = nil
                recordingMark = nil
                openPage = PageAudio()
                view = FfiGameView(
                    scene: .paused, page: current.page, of: current.of, guests: current.guests,
                    isNoisy: false, inked: 0, hint: nil, wind: 0, lines: current.lines
                )
                if !immediate { output.setVolume(0, seconds: 0.3) }
            } else if view?.scene != .paused, view?.scene != .over {
                apply(game.step(event: .halt))
                refreshView()
            }
            guard !isNoiseEnding else { return }
            isNoiseEnding = true
            if view?.scene == .over { output.setVolume(0, seconds: 0.3) }
            if !immediate { output.pause(after: 0.3) }

        case .whisper:
            guard let whisperGame else { return }
            if whisperView?.scene != .paused, whisperView?.scene != .over {
                applyWhisper(whisperGame.step(event: .halt))
                refreshView()
            }

        case .twoLanguages:
            guard let twoGame else { return }
            if twoView?.scene != .paused, twoView?.scene != .over {
                applyTwo(twoGame.step(event: .halt))
                refreshView()
            }
        }
    }

    private func resumeGame() {
        guard !isStarting, isActivePaused, isMicrophoneFree() else { return }
        switch round {
        case .noise: guard game != nil else { return }
        case .whisper: guard whisperGame != nil else { return }
        case .twoLanguages: guard twoGame != nil else { return }
        }
        openMicrophone(resuming: true)
    }

    /// Says who has the microphone. A finished story stays to be read then.
    private func isMicrophoneFree() -> Bool {
        guard let reason = microphoneBusyReason() else { return true }
        isStarting = false
        problem = reason
        return false
    }

    /// One input per attempt. The same identity fences the permission reply,
    /// the open, every callback, the watchdog and the output route.
    private func openMicrophone(resuming: Bool) {
        problem = nil
        isStarting = true
        isNoiseEnding = false
        let input = GameInput()
        self.input = input
        output.watchRoute { [weak self, weak input] in
            guard let self, let input, self.input === input else { return }
            self.interrupt()
        }
        // A key in this same turn can take the app's pending grant.
        let grant = requestMicrophoneAccess()
        captureTask = Task { @MainActor [weak self, input, resolveInput, makeMicrophone, output] in
            guard !Task.isCancelled else { return }
            let granted = await grant.value
            guard !Task.isCancelled, self?.input === input else { return }
            guard granted else {
                self?.failedToOpen(L10n.tr("The microphone is off for Ramble."))
                return
            }
            guard self?.isMicrophoneFree() == true else {
                self?.interrupt()
                return
            }
            do {
                let uid = try await input.open(resolveInput, makeMicrophone) { [weak self, weak input] failure in
                    Task { @MainActor [weak self, weak input] in
                        guard let self, let input, self.input === input else { return }
                        self.haltWithProblem(Self.stoppedFailureMessage(failure))
                    }
                }
                await self?.waitForAlignment()
                guard !Task.isCancelled, self?.input === input else { return }
                guard self?.isMicrophoneFree() == true else {
                    self?.interrupt()
                    return
                }
                let (stream, continuation) = AsyncStream<MicEvent>.makeStream()
                input.listen(continuation, output: output)
                self?.opened(input, uid: uid, resuming: resuming)
                for await event in stream {
                    await self?.waitForAlignment()
                    guard !Task.isCancelled, self?.input === input else { break }
                    self?.handle(event)
                }
            } catch {
                guard self?.input === input else { return }
                self?.failedToOpen(Self.startFailureMessage(error))
            }
        }
    }

    private func failedToOpen(_ reason: String) {
        output.stop()
        stopMicrophone()
        if isOnFront {
            game = nil
            whisperGame = nil
            oneLine = nil
            twoGame = nil
        }
        problem = reason
    }

    private func opened(_ input: GameInput, uid: String?, resuming: Bool) {
        isStarting = false
        activeDeviceUID = uid
        switch round {
        case .noise:
            guard let game else { return }
            output.start(language: language)
            if resuming { apply(game.step(event: .resume)) }
        case .whisper:
            guard let whisperGame else { return }
            if resuming { applyWhisper(whisperGame.step(event: .resume)) }
        case .twoLanguages:
            guard let twoGame else { return }
            if resuming { applyTwo(twoGame.step(event: .resume)) }
        }
        refreshView()
        guard self.input === input, let timeout = streamStallTimeout else { return }
        let openedAt = ContinuousClock.now
        stallTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: min(timeout / 2, .milliseconds(250)))
                guard !Task.isCancelled, self?.input === input else { return }
                let last = input.lastBlockAt
                let limit = last == nil ? timeout * 2 : timeout
                guard (last ?? openedAt).duration(to: .now) >= limit else { continue }
                self?.haltWithProblem(
                    L10n.tr("No audio is arriving from the microphone. Check that your headset is connected to this Mac.")
                )
                return
            }
        }
    }

    private func stopMicrophone() {
        input?.close()
        input = nil
        captureTask?.cancel()
        alignment?.capture?.resume()
        alignment?.capture = nil
        captureTask = nil
        stallTask?.cancel()
        stallTask = nil
        isStarting = false
        activeDeviceUID = nil
    }

    private func handle(_ event: MicEvent) {
        switch event {
        case let .frame(samples, played):
            guard !isActivePaused, !isActiveOver else { return }
            consumedFrameCount += 1
            let (level, clipped) = Self.measureFrame(samples)
            if recordingPage != nil { openPage.append(samples, level: level) }
            switch round {
            case .noise:
                guard let game else { return }
                let effects = game.step(event: .frame(level: level, clipped: clipped, played: played))
                apply(effects)
            case .whisper:
                guard let whisperGame else { return }
                let effects = whisperGame.step(
                    event: .audioFrame(samples: samples, sampleRate: UInt32(Self.sampleRate))
                )
                applyWhisper(effects)
            case .twoLanguages:
                guard let twoGame else { return }
                let effects = twoGame.step(event: .frame(level: level, clipped: clipped))
                applyTwo(effects)
            }
            refreshView()
        }
    }

    private func enqueueKeep(page: Int, mark: FfiTakeMark?) {
        recordingPage = nil
        recordingMark = nil
        if let mark { keptMarks.append(mark) }
        pendingWrites.append(KeptPage(page: page, audio: openPage, deviceUID: activeDeviceUID, mark: mark))
        openPage = PageAudio()
        writing += 1
        if writeTask == nil {
            let mine = runID
            writeTask = Task<Void, Never> { @MainActor [weak self] in
                guard let self else { return }
                await self.drainWrites(for: mine)
            }
        }
    }

    private func applyWhisper(_ effects: [FfiWhisperEffect]) {
        for effect in effects {
            switch effect {
            case let .begin(take, mark):
                recordingPage = Int(take)
                recordingMark = mark
                openPage = PageAudio()
            case let .drop(take):
                if recordingPage == Int(take) {
                    recordingPage = nil
                    recordingMark = nil
                    openPage = PageAudio()
                }
            case let .keep(take, mark):
                enqueueKeep(page: Int(take), mark: mark)
            }
        }
    }

    private func applyTwo(_ effects: [FfiTwoEffect]) {
        for effect in effects {
            switch effect {
            case let .begin(page, mark):
                recordingPage = Int(page)
                recordingMark = mark
                openPage = PageAudio()
            case let .drop(page):
                if recordingPage == Int(page) {
                    recordingPage = nil
                    recordingMark = nil
                    openPage = PageAudio()
                }
            case let .keep(page, mark):
                enqueueKeep(page: Int(page), mark: mark)
            }
        }
    }

    private func apply(_ effects: [FfiGameEffect]) {
        for effect in effects {
            switch effect {
            case let .guests(shares, seconds):
                output.setGuests(shares, seconds: seconds)
            case let .volume(volume, seconds):
                output.setVolume(volume, seconds: seconds)
            case let .begin(page):
                recordingPage = Int(page)
                recordingMark = nil
                openPage = PageAudio()
            case let .drop(page):
                if recordingPage == Int(page) {
                    recordingPage = nil
                    recordingMark = nil
                    openPage = PageAudio()
                }
            case let .keep(page):
                enqueueKeep(page: Int(page), mark: nil)
            }
        }
    }

    /// Borrow just one piece across an await. Leaving drops the rest of the
    /// queue, including the unvisited part of the page being written.
    private func write(run: UInt64, withVoice: Bool) async -> [String]? {
        var index = 0
        var words: [String] = []
        while runID == run, let samples = pendingWrites.first?.audio.piece(index) {
            guard let heard = await recognizer.recognize(
                samples: samples, withVoice: withVoice, deviceUID: pendingWrites.first?.deviceUID
            ), runID == run else { return nil }
            if !heard.isEmpty { words.append(heard) }
            index += 1
        }
        guard runID == run, index > 0 else { return nil }
        return words
    }

    /// All calls on one game share a lock. Let the stream buffer frames
    /// while the writer holds it. Stopping also wakes the one reader.
    private struct Alignment {
        var capture: CheckedContinuation<Void, Never>?
        var wish: GameWish?
        var halt = false
    }

    private func waitForAlignment() async {
        while alignment != nil, !Task.isCancelled {
            await withCheckedContinuation { alignment?.capture = $0 }
        }
    }

    private func onWritingQueue<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { done in
            Self.writingQueue.async { done.resume(returning: work()) }
        }
    }

    private func drainWrites(for run: UInt64) async {
        while runID == run, let page = pendingWrites.first?.page {
            let withVoice = round == .whisper ? usesVoiceLock : true
            let words = await write(run: run, withVoice: withVoice)
            guard runID == run else { return }
            switch round {
            case .noise:
                guard let game else { return }
                let goose = view?.lines[page].guests.last == .goose
                var without: [String]?
                if goose, words != nil {
                    without = await write(run: run, withVoice: false)
                    guard runID == run else { return }
                }
                pendingWrites.removeFirst()
                alignment = Alignment()
                let (text, effects) = await onWritingQueue { [scorePage] in
                    let text = words?.joined(separator: " ")
                    return (text, scorePage(game, .written(page: UInt32(page), words: text)))
                }
                guard runID == run, let pending = alignment else { return }
                alignment = nil
                pending.capture?.resume()
                apply(effects)
                if pending.halt { apply(game.step(event: .halt)) }
                refreshView()
                if let wish = pending.wish { say(wish) }
                if goose, let text, let bits = view?.lines[page].understood {
                    let score = bits.filter { $0 }.count
                    if score > (bestGoose?.understood ?? -1) {
                        var texts: GooseTexts?
                        if let without {
                            let clean = recognizer.cleaner()
                            texts = await onWritingQueue {
                                GooseTexts(withVoice: clean(text), without: clean(without.joined(separator: " ")))
                            }
                            guard runID == run else { return }
                        }
                        bestGoose = (score, texts)
                    }
                }

            case .whisper:
                guard let whisperGame else { return }
                pendingWrites.removeFirst()
                let text = words?.joined(separator: " ")
                let effects = await onWritingQueue {
                    whisperGame.step(event: .written(take: UInt32(page), words: text))
                }
                guard runID == run else { return }
                // Only the short play shows both strings, exactly as scored.
                if page == 0 { oneLine?.aloud = text }
                if page == 1 { oneLine?.whispered = text }
                applyWhisper(effects)
                refreshView()

            case .twoLanguages:
                guard let twoGame else { return }
                pendingWrites.removeFirst()
                let text = words?.joined(separator: " ")
                let effects = await onWritingQueue {
                    twoGame.step(event: .written(page: UInt32(page), words: text))
                }
                guard runID == run else { return }
                applyTwo(effects)
                refreshView()
            }
            writing -= 1
        }
        if runID == run { writeTask = nil }
    }

    private func refreshView() {
        switch round {
        case .noise:
            guard let game else { return }
            let next = game.view()
            currentWind = min(1, max(0, next.wind))
            let reachedOver = next.scene == .over && view?.scene != .over
            if view != next { view = next }
            if next.scene == .over {
                let nextOutcome = game.outcome()
                if outcome != nextOutcome { outcome = nextOutcome }
                if reachedOver {
                    stopMicrophone()
                    output.pause(after: 1.2)
                    advanceSavedStoryIfNeeded()
                }
            }

        case .whisper:
            guard let whisperGame else { return }
            let next = whisperGame.view()
            currentWind = min(1, max(0, next.wind))
            let reachedOver = next.scene == .over && whisperView?.scene != .over
            if whisperView != next { whisperView = next }
            if next.scene == .over {
                let nextOutcome = whisperGame.outcome()
                if whisperOutcome != nextOutcome { whisperOutcome = nextOutcome }
                if reachedOver { stopMicrophone() }
            }

        case .twoLanguages:
            guard let twoGame else { return }
            let next = twoGame.view()
            currentWind = min(1, max(0, next.wind))
            let reachedOver = next.scene == .over && twoView?.scene != .over
            if twoView != next { twoView = next }
            if next.scene == .over {
                let nextOutcome = twoGame.outcome()
                if twoOutcome != nextOutcome { twoOutcome = nextOutcome }
                if reachedOver { stopMicrophone() }
            }
        }
    }

    private func advanceSavedStoryIfNeeded() {
        guard !hasSavedAdvance, !stories.isEmpty else { return }
        hasSavedAdvance = true
        let next = (story + 1) % stories.count
        defaults.set(next, forKey: storyKey)
    }

    // MARK: - Helpers

    private static func savedStoryIndex(in defaults: UserDefaults, key: String, count: Int) -> Int {
        guard count > 0 else { return 0 }
        let stored = defaults.integer(forKey: key)
        return ((stored % count) + count) % count
    }

    private static func startFailureMessage(_ error: Error) -> String {
        guard let failure = error as? MeetingSourceFailure else {
            return L10n.tr("Couldn't start the microphone: %@.", error.localizedDescription)
        }
        switch failure {
        case .unavailable:
            return L10n.tr("Ramble cannot find a microphone.")
        case let .startFailed(message), let .conversionFailed(message):
            return L10n.tr("Couldn't start the microphone: %@.", CaptureHealth.localizedDetail(message))
        case .configurationChanged:
            return L10n.tr("Couldn't start the microphone: %@.", L10n.tr("the device changed"))
        }
    }

    private static func stoppedFailureMessage(_ failure: MeetingSourceFailure) -> String {
        let detail: String
        switch failure {
        case let .unavailable(message), let .startFailed(message), let .conversionFailed(message):
            detail = CaptureHealth.localizedDetail(message)
        case .configurationChanged:
            detail = L10n.tr("the device changed")
        }
        return L10n.tr("The microphone stopped (%@).", detail)
    }

    // MARK: - Supporting types

    /// Split at a quiet frame between eight and eleven seconds. Leave at
    /// least a second for the next piece. Never gate out quiet words or use
    /// the recognizer's uninterruptible long-recording path.
    private struct PageAudio {
        private static let pieceFrames = 240
        private var pieces: [[Float]] = []
        private var tail: [Float] = []
        private var levels: [Double] = []
        private(set) var count = 0

        mutating func append(_ samples: [Float], level: Double) {
            tail.append(contentsOf: samples)
            count += samples.count
            levels.append(level)
            guard levels.count == Self.pieceFrames else { return }
            let cut = (160...220).min { levels[$0] < levels[$1] } ?? 200
            let split = cut * GameRunner.frameSamples
            pieces.append(Array(tail.prefix(split)))
            tail = Array(tail.dropFirst(split))
            levels.removeFirst(cut)
        }

        func piece(_ index: Int) -> [Float]? {
            if pieces.indices.contains(index) { return pieces[index] }
            return index == pieces.count && !tail.isEmpty ? tail : nil
        }
    }

    private struct KeptPage {
        let page: Int
        let audio: PageAudio
        let deviceUID: String?
        let mark: FfiTakeMark?
    }

    private enum MicEvent: Sendable {
        case frame(samples: [Float], played: Double)
    }

    /// Only the microphone queue touches the source. Closing the gate never
    /// waits for a driver, even when start has already installed a callback.
    private final class GameInput: @unchecked Sendable {
        private var source: (any MeetingAudioSource)?
        private let lock = NSLock()
        private var closed = false
        private var accepting = false
        private var continuation: AsyncStream<MicEvent>.Continuation?
        private var output: (any GameNoiseOutput)?
        private var pending: [Float] = []
        private var last: ContinuousClock.Instant?

        var lastBlockAt: ContinuousClock.Instant? { lock.withLock { last } }

        func open(
            _ resolve: @escaping @Sendable () -> GameInputSelection,
            _ make: @escaping @Sendable (AudioDeviceID?) -> any MeetingAudioSource,
            onFailure: @escaping @Sendable (MeetingSourceFailure) -> Void
        ) async throws -> String? {
            try await withCheckedThrowingContinuation { done in
                GameRunner.microphoneQueue.async { [self] in
                    do {
                        try checkOpen()
                        let selection = resolve()
                        try checkOpen()
                        let source = make(selection.deviceID)
                        try checkOpen()
                        self.source = source
                        try source.start(
                            onBlock: { [weak self] in self?.receive($0.samples) },
                            onFailure: onFailure
                        )
                        done.resume(returning: selection.deviceUID)
                    } catch {
                        done.resume(throwing: error)
                    }
                }
            }
        }

        private func checkOpen() throws {
            if lock.withLock({ closed }) { throw CancellationError() }
        }

        func listen(_ continuation: AsyncStream<MicEvent>.Continuation, output: any GameNoiseOutput) {
            lock.withLock {
                self.continuation = continuation
                self.output = output
                accepting = true
            }
        }

        func close() {
            let stream = lock.withLock { () -> AsyncStream<MicEvent>.Continuation? in
                accepting = false
                closed = true
                pending = []
                output = nil
                defer { continuation = nil }
                return continuation
            }
            stream?.finish()
            GameRunner.microphoneQueue.async { [self] in
                source?.stop()
                source = nil
            }
        }

        private func receive(_ samples: [Float]) {
            guard !samples.isEmpty else { return }
            lock.withLock {
                guard accepting, let continuation, let output else { return }
                last = .now
                pending.append(contentsOf: samples)
                var start = 0
                while pending.count - start >= GameRunner.frameSamples {
                    let end = start + GameRunner.frameSamples
                    continuation.yield(.frame(samples: Array(pending[start..<end]), played: output.currentPlayed()))
                    start = end
                }
                if start > 0 { pending = Array(pending.dropFirst(start)) }
            }
        }
    }
}
