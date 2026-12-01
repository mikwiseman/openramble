import DictationCore
import Foundation
import LocalASR
import Observation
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
    private(set) var notice: Notice?
    /// Changes each time a take's words arrive, for the haptic.
    private(set) var wordsArrived = 0
    private(set) var isModelOpen = false
    /// The page being written while the person speaks.
    private(set) var live: LiveWriting?
    /// What the page showed when a take stopped, for the moment before its
    /// final words arrive.
    private(set) var drafts: [Take.ID: String] = [:]
    /// Whether the person can see the page. Without a reader a running take
    /// is still written piece by piece, and nothing is recognized just to be shown.
    var hasReader = false {
        didSet { live?.hasReader = hasReader }
    }

    /// Copy each take's words when they arrive, so they are ready to paste.
    var copiesEachTake: Bool {
        didSet { defaults.set(copiesEachTake, forKey: Self.copiesKey) }
    }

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

    static let levelCount = 56
    static let copiesKey = "copiesEachTake"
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
            await writeUnfinished()
        } catch {
            show(.message("The voice model could not be opened. Remove it in Settings and download it again."))
        }
    }

    func modelWasRemoved() async {
        isModelOpen = false
        await writer.unload()
    }

    /// The person's own words changed: the cleanup writes them their way from
    /// now on, and the engine leans toward them while it decodes.
    func learn(_ replacements: [DictionaryReplacement]) {
        polish = Polish(replacements: replacements)
        let terms = Self.vocabulary(from: replacements)
        Task { await writer.know(terms) }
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

    // MARK: - Writing

    /// Writes a take's words: after recording, for a file, or after a
    /// failure. `heard` is what the page heard while the take was spoken;
    /// without it the take's file is recognized whole.
    func write(
        _ id: Take.ID, since stoppedAt: ContinuousClock.Instant = .now, heard: LiveWriting.Heard? = nil,
        copies: Bool = true
    ) async {
        defer { drafts[id] = nil }
        guard var take = store.take(id), !writing.contains(id) else { return }
        guard let audio = store.audioURL(for: take) else {
            take.state = .failed("The recording is missing.")
            store.update(take)
            liveActivity?.failed(duration: take.duration)
            return
        }
        writing.insert(id)
        defer { writing.remove(id) }
        take.state = .writing
        store.update(take)

        // Writing finishes even if the person leaves the app straight away.
        let background = UIApplication.shared.beginBackgroundTask(withName: "Writing a take")
        defer { UIApplication.shared.endBackgroundTask(background) }

        do {
            let words: Writer.Words
            if let heard {
                let polish = polish
                words = Writer.Words(
                    text: await Task.detached { polish(heard.text, words: heard.words) }.value,
                    heard: heard.words.map(TimedWord.init),
                    audioDuration: take.duration
                )
            } else {
                words = try await writer.write(fileURL: audio, polish: polish)
            }
            take.text = words.text
            take.state = words.text.isEmpty ? .silent : .written
            if take.duration == 0 { take.duration = words.audioDuration }
            take.writtenIn = Self.seconds(stoppedAt.duration(to: .now))
            store.update(take)
            store.setTimes(words.heard, for: take.id)
            let copied = copies && take.hasWords && copiesEachTake && take.source == .microphone
            if copied {
                Clipboard.copy(take.text)
                show(.copied)
            }
            wordsArrived += 1
            liveActivity?.written(wordCount: Self.wordCount(take.text), copied: copied, duration: take.duration)
        } catch {
            take.state = .failed(Self.describe(error))
            store.update(take)
            liveActivity?.failed(duration: take.duration)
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

    /// Opens an audio file the person chose and writes it like a take.
    /// Returns the take as it ended, written or not.
    @discardableResult
    func open(file: URL) async -> Take? {
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        var take = Take(duration: 0, state: .writing, source: .file)
        let ext = file.pathExtension.isEmpty ? "audio" : file.pathExtension.lowercased()
        let destination = store.newAudioURL(for: take.id, extension: ext)
        do {
            try FileManager.default.copyItem(at: file, to: destination)
        } catch {
            show(.message("That file could not be opened. \(Self.describe(error))"))
            return nil
        }
        take.audioFileName = destination.lastPathComponent
        store.insert(take)
        await write(take.id)
        return store.take(take.id)
    }

    func copy(_ take: Take) {
        guard take.hasWords else { return }
        Clipboard.copy(take.text)
        show(.copied)
    }

    private func writeUnfinished() async {
        for take in store.unfinished where take.id != current?.id {
            await write(take.id)
        }
    }

    // MARK: - Helpers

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
            case .unsupportedAudioFormat:
                return "This audio could not be read."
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
        return error.localizedDescription
    }
}
