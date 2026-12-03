import DictationCore
import Foundation
import LocalASR
import Observation
import OpenRambleKit
import UIKit

/// Recording a take and turning it into words.
///
/// One take records at a time; any number can be written behind it, one after
/// another. A take is in the store from the moment recording starts, so the
/// app being ended mid-sentence leaves its audio behind to be written on the
/// next launch rather than losing it.
///
/// While a take records, `LiveWriting` hears the same audio and puts the words
/// on the page as they are spoken, so when the take stops most of it is
/// already written.
@MainActor
@Observable
final class Dictation {
    enum Phase: Equatable {
        case idle
        case starting
        case recording(since: Date)
    }

    enum Notice: Hashable {
        case copied
        case microphoneDenied
        case message(String)
    }

    private(set) var phase: Phase = .idle
    /// The voice's loudness, newest last, sampled twenty times a second.
    private(set) var levels: [Float] = Array(repeating: 0, count: Dictation.levelCount)
    /// Takes whose words are being written right now.
    private(set) var writing: Set<Take.ID> = []
    /// Progress (0...1) for long files being written chunk by chunk.
    private(set) var progress: [Take.ID: Double] = [:]
    private(set) var notice: Notice?
    /// Changes each time a take's words arrive, for the haptic.
    private(set) var wordsArrived = 0
    /// The take whose words arrived last, which the history marks as kept.
    private(set) var lastWritten: Take.ID?
    private(set) var isModelOpen = false
    /// The page being written while the person speaks.
    private(set) var live: LiveWriting?
    /// What the page showed when a take stopped, or words recognized so far
    /// from a long audio file, before its final words arrive.
    private(set) var drafts: [Take.ID: String] = [:]
    /// Whether the person can see the page. Without a reader a running take
    /// is still written piece by piece, and nothing is recognized just to be shown.
    var hasReader = false {
        didSet {
            live?.hasReader = hasReader
            updateIdleTimer()
            if hasReader, !oldValue, isModelOpen {
                Task { await writeUnfinished() }
            }
        }
    }

    /// Copy each take's words when they arrive, so they are ready to paste.
    var copiesEachTake: Bool {
        didSet { defaults.set(copiesEachTake, forKey: Self.copiesKey) }
    }

    /// Opt-in on-device CoreSpotlight indexing for takes on this iPhone.
    var spotlightIndexingEnabled: Bool {
        didSet {
            defaults.set(spotlightIndexingEnabled, forKey: Self.spotlightKey)
            if spotlightIndexingEnabled {
                for take in store.takes where take.hasWords {
                    SpotlightIndexer.indexTake(id: take.id, text: take.text, date: take.recordedAt)
                }
            } else {
                SpotlightIndexer.removeAll()
            }
        }
    }

    /// Take ID requested from an iOS Spotlight search tap.
    var pendingSpotlightTakeID: Take.ID?

    let store: TakeStore
    private let writer: Writer
    private let recorder: any VoiceRecording
    private let liveActivity: LiveActivityController?
    private let defaults: UserDefaults
    private var current: Take?
    private var listening: Task<Void, Never>?
    private var polish = Polish()
    private var metering: Task<Void, Never>?
    private var noticeToken = 0
    private var activeWrites: [Take.ID: Task<Writer.Words, any Error>] = [:]
    private var backgroundPaused: Set<Take.ID> = []
    private var writeTail: Task<Void, Never>?
    private var drainingShared = false
    private var pendingKeyboardReturn = false
    private var cachedSnippets: [VoiceSnippet] = []

    static let levelCount = 56
    static let copiesKey = "copiesEachTake"
    static let spotlightKey = "spotlightIndexingEnabled"
    /// Shorter than this is a tap, not a take.
    static let shortestTake: TimeInterval = 0.5

    init(
        store: TakeStore,
        writer: Writer,
        recorder: any VoiceRecording,
        liveActivity: LiveActivityController? = LiveActivityController(),
        defaults: UserDefaults = .standard
    ) {
        self.store = store
        self.writer = writer
        self.recorder = recorder
        self.liveActivity = liveActivity
        self.defaults = defaults
        copiesEachTake = defaults.object(forKey: Self.copiesKey) as? Bool ?? true
        spotlightIndexingEnabled = defaults.bool(forKey: Self.spotlightKey)
        self.recorder.onInterruption = { [weak self] in
            Task { await self?.finish() }
        }
    }

    var isRecording: Bool {
        if case .recording = phase { return true }
        return false
    }

    /// Whether a take can start without asking for the microphone first.
    var canRecordUnasked: Bool { recorder.isAllowed }

    /// The take being recorded, which the list does not show yet.
    var recordingID: Take.ID? { current?.id }

    // MARK: - The model

    func modelBecameReady(at directory: URL) async {
        do {
            try await writer.prepare(modelDirectory: directory)
            isModelOpen = true
            syncKeyboardSnapshot()
            await writeUnfinished()
        } catch {
            show(.message("The voice model could not be opened. Remove it in Settings and download it again."))
        }
    }

    func modelWasRemoved() async {
        isModelOpen = false
        syncKeyboardSnapshot()
        for task in activeWrites.values { task.cancel() }
        activeWrites.removeAll()
        await writer.unload()
    }

    /// Updates whether the recognizer may use Metal GPU (allowed only while
    /// active in the foreground; background takes run on NEON CPU).
    func handleApplicationState(active: Bool) {
        writer.setGPUEnabledImmediately(active)
    }

    /// Cuts off Metal immediately, waits for any in-flight GPU chunk to finish
    /// under a background task assertion, and releases temporary scratch
    /// buffers before iOS suspends the process.
    func handleBackgrounded() {
        writer.setGPUEnabledImmediately(false)
        let allowance = BackgroundAllowance(name: "Release recognizer memory") {}
        Task { [writer] in
            await writer.trimMemory()
            allowance.end()
        }
    }

    /// Releases temporary CPU/GPU scratch buffers and positional caches on iOS
    /// memory warnings while keeping the memory-mapped model open.
    func handleMemoryWarning() {
        Task { [writer] in
            await writer.trimMemory()
        }
    }

    /// Applies the iPhone CPU thread policy for Low Power Mode and thermal state.
    func applyComputePolicy(lowPowerMode: Bool, thermalState: ProcessInfo.ThermalState) {
        let limit = MobileComputePolicy.cpuThreadLimit(lowPowerMode: lowPowerMode, thermalState: thermalState)
        Task { [writer] in
            await writer.setActiveCPUThreads(limit)
        }
    }

    /// The person's own words and voice snippets changed: the cleanup applies
    /// them from now on, and the engine leans toward dictionary spellings.
    func learn(_ replacements: [DictionaryReplacement], snippets: [VoiceSnippet] = []) {
        cachedSnippets = snippets
        polish = Polish(replacements: replacements, snippets: snippets)
        let terms = Self.vocabulary(from: replacements)
        Task { await writer.know(terms) }
        syncKeyboardSnapshot()
    }

    /// Starts recording when invoked from the OpenRamble iOS Dictation Keyboard.
    /// When the take finishes writing, its text is staged in the shared App Group
    /// container so switching back inserts it at the active cursor.
    func startForKeyboard() async {
        pendingKeyboardReturn = true
        if phase == .idle {
            await start()
        }
    }

    func syncKeyboardSnapshot() {
        let recent = store.takes
            .filter { $0.hasWords }
            .suffix(6)
            .reversed()
            .map { KeyboardBridge.RecentTake(id: $0.id, text: $0.text, recordedAt: $0.recordedAt) }
        let snippets = cachedSnippets.map {
            KeyboardBridge.Snippet(id: $0.id, trigger: $0.trigger, expansion: $0.expansion)
        }
        KeyboardBridge.saveSnapshot(
            KeyboardBridge.Snapshot(recentTakes: recent, snippets: snippets, isModelReady: isModelOpen)
        )
    }

    /// The written forms the engine is told about: what the person taught,
    /// each once, without the entries marked as text-only. The Mac's rule.
    static func vocabulary(from replacements: [DictionaryReplacement]) -> [String] {
        var seen = Set<String>()
        return replacements
            .filter { !$0.noAcousticBoost }
            .map(\.written)
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    // MARK: - Recording

    func toggle() async {
        switch phase {
        case .idle: await start()
        case .recording: await finish()
        case .starting: break
        }
    }

    func start() async {
        guard phase == .idle else { return }
        phase = .starting
        let draft = Take(duration: 0, state: .writing)
        let url = store.newAudioURL(for: draft.id)
        let heard: AsyncStream<[Float]>
        do {
            heard = try await recorder.start(to: url)
        } catch RecordingError.microphoneDenied {
            phase = .idle
            show(.microphoneDenied, for: nil)
            return
        } catch {
            phase = .idle
            show(.message("The microphone did not start. \(Self.describe(error))"))
            return
        }
        var take = draft
        take.audioFileName = url.lastPathComponent
        store.insert(take)
        current = take
        let since = Date.now
        phase = .recording(since: since)
        notice = nil
        liveActivity?.listening(since: since)
        startMetering()
        Task { await writer.warmUp() }
        let live = LiveWriting(
            listen: { [writer] samples, shouldYield in try await writer.hear(samples, shouldYield: shouldYield) },
            polish: polish
        )
        live.hasReader = hasReader
        self.live = live
        listening = Task {
            for await samples in heard { live.hear(samples) }
        }
    }

    func finish() async {
        guard case .recording = phase, var take = current else { return }
        stopMetering()
        take.duration = recorder.stop()
        let stoppedAt = ContinuousClock.now
        let live = live
        let listening = listening
        self.live = nil
        self.listening = nil
        current = nil
        phase = .idle
        guard take.duration >= Self.shortestTake else {
            live?.cancel()
            store.delete(take.id)
            liveActivity?.cancel()
            show(.message("Too short to hear anything."))
            return
        }
        store.update(take)
        liveActivity?.writing(duration: take.duration)
        // The recorder has stopped, so its stream ends: wait until the page
        // has heard all of it, then ask for the last words.
        await listening?.value
        if let shown = live?.text, !shown.isEmpty { drafts[take.id] = shown }
        let heard = await live?.finish()
        await write(take.id, since: stoppedAt, heard: heard)
    }

    /// Stops recording and throws the take away.
    func discard() {
        guard isRecording, let take = current else { return }
        stopMetering()
        recorder.discard()
        live?.cancel()
        live = nil
        listening = nil
        store.delete(take.id)
        current = nil
        phase = .idle
        liveActivity?.cancel()
    }

    /// Deletes a take, cancelling any in-flight transcription for it first.
    func delete(_ id: Take.ID) {
        activeWrites[id]?.cancel()
        activeWrites[id] = nil
        backgroundPaused.remove(id)
        progress[id] = nil
        drafts[id] = nil
        store.delete(id)
        SpotlightIndexer.remove(identifiers: [SpotlightIndexer.takeIdentifier(for: id)])
    }

    // MARK: - Writing

    /// Writes a take's words: after recording, for a file, or after a
    /// failure. `heard` is what the page heard while the take was spoken;
    /// without it the take's file is recognized whole.
    func write(
        _ id: Take.ID, since stoppedAt: ContinuousClock.Instant = .now, heard: LiveWriting.Heard? = nil,
        copies: Bool = true
    ) async {
        guard store.take(id) != nil, !writing.contains(id) else { return }
        if heard != nil {
            await performWrite(id, since: stoppedAt, heard: heard, copies: copies)
            return
        }
        // Serialize file writes so multiple big files run one after another
        // instead of competing for the engine and memory.
        let previous = writeTail
        let job = Task { @MainActor [weak self] in
            await previous?.value
            guard let self else { return }
            await self.performWrite(id, since: stoppedAt, heard: nil, copies: copies)
        }
        writeTail = job
        await job.value
    }

    private func performWrite(
        _ id: Take.ID,
        since stoppedAt: ContinuousClock.Instant,
        heard: LiveWriting.Heard?,
        copies: Bool
    ) async {
        defer {
            drafts[id] = nil
            progress[id] = nil
            activeWrites[id] = nil
            backgroundPaused.remove(id)
            updateIdleTimer()
        }
        guard var take = store.take(id), !writing.contains(id) else { return }
        guard let audio = store.audioURL(for: take) else {
            take.state = .failed("The recording is missing.")
            store.update(take)
            liveActivity?.failed(duration: take.duration)
            return
        }
        writing.insert(id)
        updateIdleTimer()
        defer {
            writing.remove(id)
            updateIdleTimer()
        }
        take.state = .writing
        store.update(take)

        // Writing finishes if the person switches away briefly; if a long file
        // outlives iOS's background allowance, pause cleanly rather than letting
        // the system terminate the app, and resume on return to the foreground.
        let background = BackgroundAllowance(name: "Writing a take") { [weak self] in
            Task { @MainActor [weak self] in
                self?.pauseForBackground(id)
            }
        }
        defer { background.end() }

        let polish = polish
        let writer = writer
        let onProgress: @Sendable (FileTranscriptionProgress) -> Void = { [weak self] update in
            Task { @MainActor [weak self] in
                self?.applyProgress(update, to: id)
            }
        }
        let work = Task<Writer.Words, any Error> {
            if let heard {
                return Writer.Words(
                    text: await Task.detached { polish(heard.text, words: heard.words) }.value,
                    heard: heard.words.map(TimedWord.init),
                    audioDuration: take.duration
                )
            }
            return try await writer.write(fileURL: audio, polish: polish, onProgress: onProgress)
        }
        activeWrites[id] = work

        do {
            let words = try await work.value
            guard var current = store.take(id) else { return }
            current.text = words.text
            current.state = words.text.isEmpty ? .silent : .written
            if current.duration == 0 { current.duration = words.audioDuration }
            current.writtenIn = Self.seconds(stoppedAt.duration(to: .now))
            store.update(current)
            store.setTimes(words.heard, for: current.id)
            if spotlightIndexingEnabled, current.hasWords {
                SpotlightIndexer.indexTake(id: current.id, text: current.text, date: current.recordedAt)
            }
            syncKeyboardSnapshot()
            let forKeyboard = pendingKeyboardReturn && current.hasWords
            pendingKeyboardReturn = false
            if forKeyboard {
                KeyboardBridge.writePendingInsertion(current.text)
            }
            let copied = copies && current.hasWords && copiesEachTake && current.source == .microphone
            if copied {
                Clipboard.copy(current.text)
                show(forKeyboard ? .message("Ready for your keyboard. Return to your app to insert.") : .copied)
            } else if forKeyboard {
                show(.message("Ready for your keyboard. Return to your app to insert."))
            }
            wordsArrived += 1
            if current.hasWords { lastWritten = current.id }
            liveActivity?.written(wordCount: Self.wordCount(current.text), copied: copied, duration: current.duration)
        } catch {
            // If deleted mid-write or paused because iOS background time ran out,
            // keep the take quiet (.writing) so returning to the app resumes it.
            guard var current = store.take(id) else { return }
            if backgroundPaused.contains(id) {
                current.state = .writing
                store.update(current)
                return
            }
            current.state = .failed(Self.describe(error))
            store.update(current)
            liveActivity?.failed(duration: current.duration)
        }
    }

    private func pauseForBackground(_ id: Take.ID) {
        guard writing.contains(id) else { return }
        backgroundPaused.insert(id)
        activeWrites[id]?.cancel()
    }

    private func applyProgress(_ update: FileTranscriptionProgress, to id: Take.ID) {
        guard writing.contains(id) else { return }
        if update.fraction > 0 {
            progress[id] = update.fraction
        }
        if update.audioDuration > 0, var take = store.take(id), take.duration == 0 {
            take.duration = update.audioDuration
            store.update(take)
        }
        if !update.text.isEmpty {
            drafts[id] = update.text
        }
    }

    /// Recognizes a take's recording once more: its words came out wrong, or
    /// the person has taught the app a word since. The new words replace the
    /// old ones, edits included, which is why the page asks first. The
    /// clipboard is left alone. If it fails, the take keeps the words it had.
    func writeAgain(_ id: Take.ID) async {
        guard let before = store.take(id), before.state != .writing else { return }
        await write(id, copies: false)
        guard before.state == .written, case .failed = store.take(id)?.state else { return }
        store.update(before)
        show(.message("The take could not be written again. Its words are as they were."), for: 3)
    }

    /// Opens an audio or video file the person chose or shared and writes it
    /// like a take. Returns the take as it ended, written or queued.
    @discardableResult
    func open(file: URL) async -> Take? {
        let takeID = UUID()
        let audioFolder = store.audioFolder
        let stagedName: String
        do {
            stagedName = try await Self.stageImportedFile(from: file, id: takeID, into: audioFolder)
        } catch {
            show(.message("That file could not be opened. \(Self.describe(error))"), for: 3.5)
            return nil
        }
        let take = Take(id: takeID, duration: 0, state: .writing, audioFileName: stagedName, source: .file)
        store.insert(take)
        // A file shared on cold launch can arrive before the model finishes
        // opening. Leave it queued as `.writing` so `modelBecameReady` picks
        // it up automatically instead of failing immediately.
        guard isModelOpen else {
            return store.take(take.id)
        }
        await write(take.id)
        return store.take(take.id)
    }

    /// Imports every audio or video file left by the Share Extension in the
    /// shared App Group container.
    func importPendingSharedFiles(container: URL? = nil) async {
        guard !drainingShared else { return }
        drainingShared = true
        defer { drainingShared = false }
        let pending = SharedImports.listPending(container: container)
        for url in pending {
            _ = await open(file: url)
        }
    }

    func reportFilePickerFailure(_ error: any Error) {
        show(.message("That file could not be opened. \(Self.describe(error))"), for: 3.5)
    }

    func copy(_ take: Take) {
        guard take.hasWords else { return }
        Clipboard.copy(take.text)
        show(.copied)
    }

    private func writeUnfinished() async {
        for take in store.unfinished where take.id != current?.id && !writing.contains(take.id) {
            await write(take.id)
        }
    }

    // MARK: - Helpers

    /// Coordinates reading an external file off the main thread so iCloud Drive
    /// and File Provider items materialize cleanly without freezing the UI.
    /// Files already copied into our Inbox or PendingImports are moved in O(1)
    /// rather than duplicated on disk.
    private nonisolated static func stageImportedFile(
        from source: URL,
        id: Take.ID,
        into audioFolder: URL
    ) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }

            let manager = FileManager.default
            let shouldMove = Self.isOwnedTemporaryLocation(source)
            var coordinatorError: NSError?
            var fileError: Error?
            var destinationName = ""

            let coordinator = NSFileCoordinator()
            coordinator.coordinate(readingItemAt: source, options: [], error: &coordinatorError) { coordinated in
                let ext = SharedImports.inferExtension(for: coordinated, preferred: source.pathExtension)
                let destination = audioFolder.appending(path: "\(id.uuidString).\(ext)")
                do {
                    try? manager.removeItem(at: destination)
                    if shouldMove && coordinated.standardizedFileURL == source.standardizedFileURL {
                        try manager.moveItem(at: coordinated, to: destination)
                    } else {
                        try manager.copyItem(at: coordinated, to: destination)
                        if shouldMove { try? manager.removeItem(at: source) }
                    }
                    try? manager.setAttributes([
                        .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication,
                    ], ofItemAtPath: destination.path)
                    destinationName = destination.lastPathComponent
                } catch {
                    fileError = error
                }
            }
            if let fileError { throw fileError }
            if let coordinatorError { throw coordinatorError }
            guard !destinationName.isEmpty else { throw CocoaError(.fileReadUnknown) }
            return destinationName
        }.value
    }

    private nonisolated static func isOwnedTemporaryLocation(_ url: URL) -> Bool {
        let components = url.standardizedFileURL.pathComponents
        if let inboxIndex = components.lastIndex(of: "Inbox"),
           inboxIndex > 0,
           components[inboxIndex - 1] == "Documents" {
            return true
        }
        if components.contains(SharedImports.pendingFolderName) {
            return true
        }
        return false
    }

    private func updateIdleTimer() {
        // Keep the screen awake while a long file is being transcribed in the
        // foreground so auto-lock does not interrupt a 1-hour import.
        UIApplication.shared.isIdleTimerDisabled = hasReader && !writing.isEmpty
    }

    private func startMetering() {
        metering?.cancel()
        metering = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                var levels = self.levels
                levels.removeFirst()
                levels.append(self.recorder.level())
                self.levels = levels
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    private func stopMetering() {
        metering?.cancel()
        metering = nil
        levels = Array(repeating: 0, count: Self.levelCount)
    }

    func showMessage(_ text: String) {
        show(.message(text), for: 2.6)
    }

    private func show(_ notice: Notice, for seconds: Double? = 1.8) {
        self.notice = notice
        noticeToken += 1
        guard let seconds else { return }
        let token = noticeToken
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, self.noticeToken == token else { return }
            self.notice = nil
        }
    }

    func dismissNotice() {
        notice = nil
    }

    static func wordCount(_ text: String) -> Int {
        text.split { $0.isWhitespace || $0.isNewline }.count
    }

    static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    static func describe(_ error: any Error) -> String {
        if let error = error as? ASREngineError {
            switch error {
            case let .unsupportedAudioFormat(detail):
                if detail.contains("emptyFile") {
                    return "This file has no sound in it."
                }
                return "This audio format could not be read."
            case .modelsNotLoaded, .modelsUnavailable:
                return "The voice model is not open."
            case .cancelled:
                return "Writing was stopped."
            default:
                return "The words could not be written."
            }
        }
        if error is Writer.Failure { return "The voice model is not open yet." }
        if case let RecordingError.couldNotStart(reason) = error { return reason }
        let ns = error as NSError
        if (ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteOutOfSpaceError)
            || (ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOSPC)) {
            return "There isn’t enough free space on this phone."
        }
        return error.localizedDescription
    }
}

/// Manages one `UIApplication` background task with a guaranteed expiration
/// handler so long transcriptions never trigger a system watchdog termination.
@MainActor
private final class BackgroundAllowance {
    private var id: UIBackgroundTaskIdentifier = .invalid

    init(name: String, onExpire: @escaping @Sendable () -> Void) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            onExpire()
            Task { @MainActor [weak self] in
                self?.end()
            }
        }
    }

    func end() {
        guard id != .invalid else { return }
        let current = id
        id = .invalid
        UIApplication.shared.endBackgroundTask(current)
    }
}
