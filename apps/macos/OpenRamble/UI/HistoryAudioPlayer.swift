import AVFoundation

/// A sound that is open and can be heard.
@MainActor
protocol HeardSound: AnyObject {
    var duration: TimeInterval { get }
    var currentTime: TimeInterval { get set }
    func play() -> Bool
    func pause()
    func stop()
    /// Asked once, when the sound has come to its end by itself.
    var ended: (@MainActor () -> Void)? { get set }
}

/// Plays the kept sound of one dictation at a time. A sound that is paused
/// keeps its place, until another one plays or its page is left.
@MainActor
final class HistoryAudioPlayer: ObservableObject {
    /// The dictation that is heard now.
    @Published private(set) var playingID: UUID?
    /// The dictation whose sound is open: it plays, or waits where it was paused.
    @Published private(set) var openID: UUID?
    /// The dictation whose sound did not open: the page says so instead of a
    /// button that does nothing.
    @Published private(set) var unreadableID: UUID?
    private var sound: (any HeardSound)?
    private var sliceStopTask: Task<Void, Never>?
    private let opening: (URL) -> (any HeardSound)?

    init(opening: @escaping (URL) -> (any HeardSound)? = { FileSound($0) }) {
        self.opening = opening
    }

    /// How much of a dictation has been heard, 0 to 1, and `nil` while its sound
    /// is not open. Cheap enough to ask for every picture.
    func heard(_ id: UUID) -> Double? {
        guard openID == id, let sound, sound.duration > 0 else { return nil }
        return min(1, max(0, sound.currentTime / sound.duration))
    }

    func toggle(_ id: UUID, url: URL) {
        if playingID == id {
            pause()
        } else {
            play(id, url: url)
        }
    }

    /// Plays from `share` of the sound, 0 to 1, or from where it was paused.
    func play(_ id: UUID, url: URL, from share: Double? = nil) {
        endSlice()
        if openID != id {
            stop()
            open(url, of: id)
        }
        guard let sound else { return }
        if let share { sound.currentTime = min(1, max(0, share)) * sound.duration }
        playingID = sound.play() ? id : nil
    }

    func pause() {
        endSlice()
        sound?.pause()
        playingID = nil
    }

    /// Plays a bounded slice (e.g. ~0.6s padded around a clicked word) and stops cleanly.
    func playSlice(_ id: UUID, url: URL, range: Range<TimeInterval>) {
        stop()
        open(url, of: id)
        guard let sound else { return }
        let maxEnd = sound.duration > 0 ? sound.duration : range.upperBound
        let start = max(0, min(maxEnd, range.lowerBound))
        let end = max(start, min(maxEnd, range.upperBound))
        let span = max(0.1, end - start)
        sound.currentTime = start
        playingID = sound.play() ? id : nil
        sliceStopTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int((span * 1_000).rounded(.up))))
            guard !Task.isCancelled, let self, self.playingID == id else { return }
            self.stop()
        }
    }

    func stop() {
        endSlice()
        sound?.ended = nil
        sound?.stop()
        sound = nil
        openID = nil
        playingID = nil
    }

    func stopIfPlaying(_ id: UUID) {
        guard openID == id else { return }
        stop()
    }

    private func open(_ url: URL, of id: UUID) {
        sound = opening(url)
        sound?.ended = { [weak self] in self?.stop() }
        unreadableID = sound == nil ? id : nil
        openID = sound == nil ? nil : id
    }

    private func endSlice() {
        sliceStopTask?.cancel()
        sliceStopTask = nil
    }
}

/// A sound file that macOS plays.
@MainActor
private final class FileSound: NSObject, HeardSound, AVAudioPlayerDelegate {
    private let player: AVAudioPlayer
    var ended: (@MainActor () -> Void)?

    init?(_ url: URL) {
        guard let player = try? AVAudioPlayer(contentsOf: url) else { return nil }
        self.player = player
        super.init()
        player.delegate = self
    }

    var duration: TimeInterval { player.duration }
    var currentTime: TimeInterval {
        get { player.currentTime }
        set { player.currentTime = newValue }
    }

    func play() -> Bool { player.play() }
    func pause() { player.pause() }
    func stop() { player.stop() }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully: Bool) {
        Task { @MainActor [weak self] in self?.ended?() }
    }
}
