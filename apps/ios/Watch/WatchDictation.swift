import Foundation
import Observation
import WatchKit

/// A dictation on the watch: it records, and the iPhone writes.
@MainActor
@Observable
final class WatchDictation {
    enum Stage: Equatable {
        case ready
        case listening(since: Date)
        /// Recorded, and the iPhone has not said yet that it has it.
        case waiting
        /// Safe on the iPhone. `writing` while its words are on the way.
        case kept(writing: Bool)
        case words(String)
        case noWords
        case notYourVoice
        case notAllowed
        case didNotStart
    }

    private(set) var stage = Stage.ready
    /// Recordings the iPhone has not confirmed.
    private(set) var waiting = 0
    /// The iPhone can answer right now.
    private(set) var isPhoneNear = false

    var isListening: Bool { if case .listening = stage { true } else { false } }

    @ObservationIgnored private let shelf: WatchShelf?
    @ObservationIgnored private let recorder = WatchRecorder()
    @ObservationIgnored private let link = WatchLink()
    @ObservationIgnored private var recording: WatchClip?
    /// The clip this page tells about: the last one recorded here.
    @ObservationIgnored private var shown: UUID?
    @ObservationIgnored private var starting = false
    /// Tapped again while the microphone was still opening.
    @ObservationIgnored private var letGo = false
    /// Not `Date`: the watch may set its clock while it records.
    @ObservationIgnored private var started = ContinuousClock.now
    /// As on the iPhone.
    private static let shortest = Duration.seconds(0.5)

    init() {
        shelf = try? WatchShelf.standard()
        recorder.onEnd = { [weak self] in self?.stop() }
        link.onReady = { [weak self] in self?.sendWaiting() }
        link.onAnswer = { [weak self] in self?.take($0) }
        link.open()
        sendWaiting()
        #if DEBUG
        showForPicture()
        #endif
    }

    #if DEBUG
    @ObservationIgnored private var picturedWaiting: Int?

    /// `-stage words -words "…"`: one state of the page, to look at it.
    private func showForPicture() {
        let words = UserDefaults.standard.string(forKey: "words") ?? ""
        switch UserDefaults.standard.string(forKey: "stage") {
        case "waiting": stage = .waiting
        case "writing": stage = .kept(writing: true)
        case "kept": stage = .kept(writing: false)
        case "words": stage = .words(words)
        case "noWords": stage = .noWords
        case "notYourVoice": stage = .notYourVoice
        case "notAllowed": stage = .notAllowed
        case "didNotStart": stage = .didNotStart
        case "ready": picturedWaiting = Int(words)
        case "listening": Task { await start() }
        case "dictation":
            Task {
                await start()
                try? await Task.sleep(for: .seconds(4))
                stop()
            }
        default: break
        }
    }
    #endif

    func toggle() async {
        if isListening { stop() } else if starting { letGo.toggle() } else { await start() }
    }

    func start() async {
        guard !isListening, !starting else { return }
        starting = true
        letGo = false
        defer { starting = false }
        guard let shelf else { return fail(.didNotStart) }
        // Named before the microphone opens, timed from when it is open.
        let clip = WatchClip()
        do {
            try await recorder.start(to: shelf.url(of: clip))
        } catch WatchRecorder.Failure.notAllowed {
            return fail(.notAllowed)
        } catch {
            return fail(.didNotStart)
        }
        recording = clip
        shown = clip.id
        started = .now
        stage = .listening(since: .now)
        WKInterfaceDevice.current().play(.start)
        if letGo { stop() }
    }

    func stop() {
        guard isListening, let shelf, let clip = recording else { return }
        recorder.stop()
        recording = nil
        // Two taps by mistake: there is nothing in it, and nothing to wait for.
        guard started.duration(to: .now) >= Self.shortest else {
            try? FileManager.default.removeItem(at: shelf.url(of: clip))
            stage = .ready
            WKInterfaceDevice.current().play(.stop)
            return
        }
        stage = .waiting
        WKInterfaceDevice.current().play(.stop)
        sendWaiting()
        // The file held no sound at all, so it left the shelf unsent.
        if !shelf.clips().contains(where: { $0.id == clip.id }) { fail(.didNotStart) }
    }

    /// How loud the voice is, 0 to 1.
    func loudness() -> Double { isListening ? ReedField.loudness(decibels: recorder.decibels()) : 0 }

    func sendWaiting() {
        isPhoneNear = link.isNear
        guard let shelf else { return }
        shelf.removeEmpty(except: recording?.id)
        let clips = shelf.clips(except: recording?.id)
        waiting = clips.count
        #if DEBUG
        if let picturedWaiting { waiting = picturedWaiting }
        #endif
        link.send(clips, from: shelf)
    }

    func finishBackgroundWork() async { await link.hasNothingMore() }

    private func fail(_ problem: Stage) {
        stage = problem
        WKInterfaceDevice.current().play(.failure)
    }

    private func take(_ answer: WatchAnswer) {
        // Any answer means that the iPhone has the sound.
        shelf?.remove(answer.id)
        waiting = shelf?.clips(except: recording?.id).count ?? 0
        guard answer.id == shown, !isListening else { return }
        switch answer {
        case let .kept(_, writing):
            // The words may have overtaken it. `writing: false` after
            // `writing: true` means that the iPhone stopped before any words.
            if stage == .waiting || stage == .kept(writing: true) { stage = .kept(writing: writing) }
        case let .words(_, text):
            stage = .words(text)
            WKInterfaceDevice.current().play(.success)
        case .noWords:
            stage = .noWords
        case .notYourVoice:
            stage = .notYourVoice
        }
    }
}
