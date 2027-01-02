import AVFAudio
import DictationCore
import LocalASR
import Observation
import OpenRambleKit
import os
import UIKit

/// A take spoken into the keyboard and written there, without leaving the app
/// the person is typing in.
///
/// The same path as a take in OpenRamble itself: the sound is brought to
/// 16 kHz and written to the take's file as it is heard (`AudioSink`), the
/// words are written while the person speaks (`LiveWriting`), by the same
/// engine with the same model, cleaned up with the same dictionary. Three
/// things differ. The microphone is a page (`WebMicrophone`). The engine works
/// on two CPU threads and is never handed more than twenty seconds at once
/// (`Stretches`), because a keyboard is allowed far less memory than an app.
/// And the take waits in the shared container (`KeyboardTakes`) until the app
/// next opens and files it with the others.
///
/// Setup and recording failures are reported in the keyboard.
@MainActor
@Observable
final class InPlaceDictation {
    enum Phase: Equatable {
        case idle
        /// The microphone is opening.
        case starting
        case listening
        /// The take is over and its last words are on their way.
        case writing
    }

    enum Outcome: Equatable {
        /// The words, for the cursor, and the take they are of.
        case words(String, of: UUID)
        /// Nothing for the cursor, and a sentence when there is one to say.
        case nothing(String?)
    }

    private(set) var phase = Phase.idle
    private(set) var startProblem: String?
    @ObservationIgnored private var windowSeconds: Int?
    /// The words of the take being spoken.
    private(set) var live: LiveWriting?
    /// How loud the voice is now, 0 to 1, for the reeds.
    var loudness: Double {
        guard phase == .listening, let take else { return 0 }
        return ReedField.loudness(decibels: Double(take.sink.decibels) + WebMicrophone.quieter)
    }
    /// Counts the takes whose words arrived.
    private(set) var wordsArrived = 0
    /// The microphone went away in the middle of a take.
    @ObservationIgnored var onLost: (() -> Void)?
    /// Words finished after the keyboard left the field they were spoken for.
    @ObservationIgnored var onUnplaced: ((String, UUID) -> Void)?

    /// Shorter than this is a slip of the thumb, not a take.
    static let shortestTake: TimeInterval = 0.5
    /// The engine's threads: the two fast cores, and room left for the page.
    static let threads = 2
    /// The keyboard may be told that it appeared before its first picture is
    /// on the screen. This long after, the picture is.
    private static let firstPicture: Duration = .milliseconds(50)

    @ObservationIgnored private let microphone = WebMicrophone()
    @ObservationIgnored private let writer = Writer(
        transcriber: LocalTranscriber(engine: OreAdapter(gpuEnabled: false))
    )
    /// The person's dictionary and snippets, as the app last saved them.
    @ObservationIgnored private var book = VisitWords()
    private var polish: Polish { book.polish(from: { KeyboardBridge.loadWords() }) }
    /// Where the page goes, and the models found when the keyboard came up.
    @ObservationIgnored private weak var home: UIView?
    @ObservationIgnored private var modelsAtArrival: [URL] = []
    @ObservationIgnored private var gettingReady: Task<Void, Never>?
    /// The model being opened, or open. Once for all the takes of one visit.
    @ObservationIgnored private var opening: Task<Void, any Error>?
    @ObservationIgnored private var openToken = 0
    @ObservationIgnored private var modelLoaded = false
    @ObservationIgnored private var idleMonitor: Task<Void, Never>?
    @ObservationIgnored private var take: Running?
    @ObservationIgnored private(set) var isAway = true
    /// The take was let go of while its microphone was still opening.
    @ObservationIgnored private var letGo = false

    private struct Running {
        let id: UUID
        let folder: URL
        let audio: URL
        let recordedAt: Date
        let sink: AudioSink
        let listening: Task<Void, Never>
    }

    init() {
        microphone.onEnd = { [weak self] in self?.onLost?() }
    }

    /// The keyboard is coming up in `view`, with these models on the iPhone.
    /// Nothing is opened yet: the keys come first (`getReady`). A press that
    /// is quicker than that opens what it needs itself (`start`).
    func arrive(in view: UIView, models: [URL]) {
        isAway = false
        home = view
        modelsAtArrival = models
        book.arrive()
        #if DEBUG
        microphone.replay = KeyboardBridge.bridgeDirectory()
            .flatMap { FileManager.default.contents(atPath: $0.appending(path: "replay.wav").path) }
        #endif
    }

    /// The keyboard appeared. As soon as its keys are on the screen, the page
    /// and the model are opened, so the first take of a visit shows its words
    /// as soon as the next one does. Without a model neither is of any use.
    func getReady() {
        gettingReady?.cancel()
        let models = modelsAtArrival
        guard !isAway, !models.isEmpty else { return }
        gettingReady = Task { [weak self] in
            try? await Task.sleep(for: Self.firstPicture)
            guard !Task.isCancelled, let self, !isAway, let home else { return }
            microphone.attach(to: home)
            // Read now, so that no press waits for it.
            _ = polish
            if opening == nil,
               let seconds = KeyboardMemory.maxSeconds(headroom: Int(os_proc_available_memory())) {
                windowSeconds = seconds
                _ = open(models)
            }
        }
    }

    /// The keyboard went away. A take in progress ends here and is kept; the
    /// model is put down.
    func leave() {
        isAway = true
        gettingReady?.cancel()
        // A new field can appear before this task runs. Stop only the
        // departing take, even when the new keyboard is already visible.
        if phase == .starting { letGo = true }
        let departing = take?.id
        Task {
            if let departing, take?.id == departing {
                if case let .words(text, id) = await finish() {
                    onUnplaced?(text, id)
                }
            } else if phase == .starting, letGo, microphone.isOpening {
                await microphone.stop()
            } else {
                await rest()
            }
        }
    }

    /// Starts a take with one of `models`, looked up for this press. False
    /// when the keyboard cannot listen here: there is no model, too little
    /// memory, or no microphone.
    func start(with models: [URL]) async -> Bool {
        startProblem = nil
        idleMonitor?.cancel()
        idleMonitor = nil
        guard phase == .idle, !isAway else { return false }
        guard !models.isEmpty else {
            startProblem = String(localized: "Open Ramble once to download the speech model.")
            return false
        }
        // The press may be quicker than `getReady`.
        if let home { microphone.attach(to: home) }
        let fresh = KeyboardMemory.maxSeconds(headroom: Int(os_proc_available_memory()), modelOpen: modelLoaded)
        if opening == nil || modelLoaded {
            windowSeconds = fresh
        } else if let fresh {
            windowSeconds = min(windowSeconds ?? fresh, fresh)
        } else {
            windowSeconds = nil
        }
        guard let folder = KeyboardTakes.folder(), let seconds = windowSeconds else {
            if windowSeconds == nil, opening != nil { await unloadModel() }
            startProblem = String(localized: "Not enough memory. Close other apps and try again.")
            return false
        }
        let id = UUID()
        let audio = KeyboardTakes.audioURL(for: id, in: folder)
        let (heard, continuation) = AsyncStream<[Float]>.makeStream()
        guard let sink = try? AudioSink(url: audio, continuation: continuation) else {
            // The file could not be made, and a full disk is why.
            startProblem = String(localized: "There isn’t enough free space on this \(DeviceName.current).")
            return false
        }
        sink.onFull = { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.take?.id == id else { return }
                self.onLost?()
            }
        }
        phase = .starting
        letGo = false
        let ready = open(models)
        microphone.onSound = { samples, rate in try? sink.receive(samples, rate: rate) }
        var failure: (any Error)?
        do {
            // The first time, the system asks the person whether the keyboard
            // may listen, and waits for the answer.
            let asked = AVAudioApplication.shared.recordPermission != .undetermined
            try await microphone.start(patience: asked ? .seconds(4) : .seconds(60))
        } catch {
            failure = error
        }
        // A take can be let go of in the moment its microphone opens. Then
        // nothing failed, and there is no take either.
        guard failure == nil, !letGo, !sink.isFull else {
            // Open, and not wanted any more. Closed here, so that the next
            // take cannot start before this microphone is shut.
            if failure == nil { await microphone.stop() }
            _ = sink.close()
            KeyboardTakes.remove(id, in: folder)
            phase = .idle
            await rest()
            // Let go of before the microphone was open: nothing was asked for.
            if !letGo, sink.isFull {
                startProblem = String(localized: "There isn’t enough free space on this \(DeviceName.current).")
            } else if !letGo, !(failure is CancellationError) {
                startProblem = String(localized: "Microphone unavailable. Check microphone access and try again.")
            }
            return false
        }
        let writer = writer
        let quiet = QuietTake()
        // The marks the engine adds afterwards would come and go in a look
        // into speech. At a breath they stay: the take may end with that look.
        let hear: @Sendable (Bool, [Float], @escaping @Sendable () -> Bool) async throws -> ASRResult = {
            marks, samples, shouldYield in
            try await ready.value
            return try await Stretches.hear(
                quiet.raised(samples), maxSeconds: seconds,
                hasSpeechAfter: { try await writer.hasSpeech(after: $0, in: $1) }, shouldYield: shouldYield
            ) {
                try await writer.hear($0, marks: marks, shouldYield: $1)
            }
        }
        let live = LiveWriting(
            listen: { try await hear(true, $0, $1) },
            look: { try await hear(false, $0, $1) },
            hasSpeech: { try await writer.hasSpeech(after: $0, in: $1) },
            maxSeconds: seconds, polish: polish
        )
        self.live = live
        take = Running(
            id: id, folder: folder, audio: audio, recordedAt: .now, sink: sink,
            listening: Task { for await samples in heard { live.hear(samples) } }
        )
        phase = .listening
        return true
    }

    /// Ends the take and answers with its words.
    func finish() async -> Outcome {
        let outcome = await end()
        if isAway {
            await rest()
        } else {
            // Trim temporary scratch if headroom is tight, and start battery-safe idle timer.
            let headroom = Int(os_proc_available_memory())
            if KeyboardSessionPolicy.decision(idleSeconds: 0, headroomBytes: headroom, isModelOpen: opening != nil) == .trimScratch {
                await writer.trimMemory()
            }
            scheduleIdleSessionLifecycle()
        }
        return outcome
    }

    /// Invoked on `UIInputViewController.didReceiveMemoryWarning()`: frees scratch
    /// buffers (`ore_session_trim`) immediately without killing an idle warm session
    /// unless memory headroom falls below the keyboard's minimum budget.
    func handleMemoryWarning() {
        guard phase == .idle, opening != nil else { return }
        Task { [weak self] in
            guard let self, self.phase == .idle, self.opening != nil else { return }
            let headroom = Int(os_proc_available_memory())
            if headroom > 0 && KeyboardMemory.maxSeconds(headroom: headroom, modelOpen: self.modelLoaded) == nil {
                await self.unloadModel()
            } else {
                await self.writer.trimMemory()
            }
        }
    }

    // File retries use the full twenty-second decoder. Under a smaller memory
    // budget the saved audio is retried by the app on its next visit instead.
    private var secondsAllowFileRetry: Bool { windowSeconds == Stretches.longest }

    private func end() async -> Outcome {
        if phase == .starting {
            // `start()` is still waiting for the microphone, and now makes no
            // take. One that is opening is told to stop; one that opened in
            // this moment is closed by `start()`.
            letGo = true
            if microphone.isOpening { await microphone.stop() }
            return .nothing(nil)
        }
        guard phase == .listening, let take else { return .nothing(nil) }
        self.take = nil
        phase = .writing
        await microphone.stop()
        let duration = TimeInterval(take.sink.close()) / TimeInterval(WaveFileWriter.sampleRate)
        let stoppedAt = ContinuousClock.now
        let live = live
        defer {
            self.live = nil
            phase = .idle
        }
        guard duration >= Self.shortestTake else {
            live?.cancel()
            KeyboardTakes.remove(take.id, in: take.folder)
            if take.sink.isFull {
                return .nothing(String(localized: "There isn’t enough free space on this \(DeviceName.current)."))
            }
            return .nothing(String(localized: "Recording too short. Try again."))
        }
        // The microphone is closed, so its stream ends: wait until the page
        // has heard all of it, then ask for the last words.
        await take.listening.value
        let polish = polish
        var words: Writer.Words?
        if let heard = await live?.finish() {
            words = Writer.Words(
                text: await Task.detached { polish(heard.text, words: heard.words) }.value,
                heard: heard.words.map(TimedWord.init),
                audioDuration: duration
            )
        } else if secondsAllowFileRetry && duration > FilePiecePlanner.wholeSeconds {
            // Speech that never paused. Its file is long enough to be cut into
            // pieces the keyboard has room for.
            words = try? await writer.write(fileURL: take.audio, fromKeyboard: true, polish: polish)
        }
        guard let words else {
            // The recording is in its file, and the app writes it when it
            // next opens. The engine is opened afresh for the next take.
            await unloadModel()
            return .nothing(String(localized: "Couldn’t write here. The dictation is saved in Ramble."))
        }
        let passed = stoppedAt.duration(to: .now).components
        try? KeyboardTakes.save(
            KeyboardTakes.Note(
                id: take.id, recordedAt: take.recordedAt, duration: duration, text: words.text, heard: words.heard,
                writtenIn: TimeInterval(passed.seconds) + TimeInterval(passed.attoseconds) / 1e18
            ),
            in: take.folder
        )
        wordsArrived += 1
        return words.text.isEmpty ? .nothing(String(localized: "No speech detected")) : .words(words.text, of: take.id)
    }

    // MARK: - The model

    /// The installed model's folder, in the container the app shares.
    /// Prefers the current manifest and falls back to any verified previous
    /// mobile model so offline keyboard dictation survives an app upgrade.
    static func models() -> [URL] {
        guard let current = try? ModelManifest.bundled(),
              let root = SharedModel.root()
        else { return [] }
        let previous = (try? ModelManifest.bundledPreviousList()) ?? []
        return ([current] + previous).compactMap {
            ModelInstallLayout.readyEngineDirectory(manifests: [$0], root: root)
        }
    }

    /// Updates the Quick Style profile immediately for the next/live keyboard take.
    func setToneProfile(_ profile: ToneProfile) {
        book.choose(profile)
    }

    /// Opens the model while the microphone opens, so neither waits for the other.
    private func open(_ models: [URL]) -> Task<Void, any Error> {
        if let opening {
            // The model may outlive a visit to the keyboard. Refresh the book even then.
            return Task { [writer, polish] in
                try await opening.value
                await writer.know(polish)
            }
        }
        let writer = writer
        let book = polish
        let languages = KeyboardBridge.loadLanguages()
        openToken += 1
        let token = openToken
        let task = Task { @MainActor [weak self] in
            try await writer.prepareFirstAvailable(models)
            await writer.setActiveCPUThreads(Self.threads)
            await writer.know(book)
            await writer.expect(languages)
            await writer.warmUp()
            guard let self, self.openToken == token else { return }
            self.modelLoaded = true
            if !self.isAway, self.phase == .idle { self.scheduleIdleSessionLifecycle() }
        }
        opening = task
        return task
    }

    /// Battery-safe idle session timer: trims scratch after `idleTrimAfter`
    /// and puts the engine to sleep after `idleSleepAfter` when unused.
    private func scheduleIdleSessionLifecycle() {
        idleMonitor?.cancel()
        guard !isAway, phase == .idle, opening != nil else { return }
        idleMonitor = Task { @MainActor [weak self] in
            let trimWait = KeyboardSessionPolicy.idleTrimAfter
            let sleepGap = max(1, KeyboardSessionPolicy.idleSleepAfter - trimWait)
            try? await Task.sleep(for: .seconds(trimWait))
            guard !Task.isCancelled, let self, !self.isAway, self.phase == .idle, self.opening != nil else { return }
            let decision1 = KeyboardSessionPolicy.decision(
                idleSeconds: trimWait,
                headroomBytes: Int(os_proc_available_memory()),
                isModelOpen: self.opening != nil
            )
            if decision1 == .trimScratch {
                await self.writer.trimMemory()
            }
            try? await Task.sleep(for: .seconds(sleepGap))
            guard !Task.isCancelled, !self.isAway, self.phase == .idle, self.opening != nil else { return }
            let decision2 = KeyboardSessionPolicy.decision(
                idleSeconds: KeyboardSessionPolicy.idleSleepAfter,
                headroomBytes: Int(os_proc_available_memory()),
                isModelOpen: self.opening != nil
            )
            if decision2 == .sleepEngine {
                await self.unloadModel()
            }
        }
    }

    private func unloadModel() async {
        openToken += 1
        opening = nil
        modelLoaded = false
        await writer.unload()
    }

    /// Puts the model down once the keyboard is away and nothing is being written.
    private func rest() async {
        idleMonitor?.cancel()
        idleMonitor = nil
        guard isAway, phase == .idle, opening != nil else { return }
        await unloadModel()
    }
}
