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
        if isListening { stop() } else { await start() }
    }

    func start() async {
        guard !isListening, !starting else { return }
        starting = true
        defer { starting = false }
        guard let shelf else { return fail(.didNotStart) }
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
        stage = .listening(since: clip.recordedAt)
        WKInterfaceDevice.current().play(.start)
    }

    func stop() {
        guard isListening else { return }
        recorder.stop()
        recording = nil
        stage = .waiting
        WKInterfaceDevice.current().play(.stop)
        sendWaiting()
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
        }
    }
}
