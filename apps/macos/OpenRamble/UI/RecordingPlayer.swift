import AVFoundation
import AppKit
import Foundation

/// Streams the original recording through a mono mixer. The file separates
/// microphone and system audio for recognition, not for left and right ears.
@MainActor
final class RecordingPlayer: ObservableObject {
    @Published private(set) var loadedID: UUID?
    @Published private(set) var isPlaying = false
    @Published private(set) var currentTime: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var failedToLoad = false
    @Published private(set) var videoFailedToLoad = false
    @Published private(set) var videoPlayer: AVPlayer?
    @Published private(set) var videoPreviewImage: NSImage?

    private let engine: AVAudioEngine
    private let player = AVAudioPlayerNode()
    private let monoMixer = AVAudioMixerNode()
    private let speakers: Speakers
    private var file: AVAudioFile?
    /// The way from the file to the speakers is there. It is made for the first
    /// Play.
    private var isWired = false
    /// The sound output was asked and has not answered. Until it has, nothing
    /// here may touch the engine: the call would wait with it.
    private var isWaking = false
    /// What to play once it answers. Only the last wish counts, and a pause
    /// takes it back.
    private var wish: (() -> Void)?
    /// Says that the sound could not be played, when no answer comes.
    private var patience: Task<Void, Never>?
    /// The file that is heard: the film, or the sound where there is none.
    private var loadedFile: URL?
    private var startFrame: AVAudioFramePosition = 0
    private var scheduleID = UUID()
    private var tick: Timer?
    private var sliceStopTask: Task<Void, Never>?
    /// Where a film will stand once it is open. Nil when none is being opened.
    private var filmStart: TimeInterval?
    private(set) var videoTimeObserver: Any?
    nonisolated(unsafe) private var configurationObserver: NSObjectProtocol?

    static let skipInterval: TimeInterval = 15

    init(engine: AVAudioEngine = AVAudioEngine(), speakers: Speakers = Speakers()) {
        self.engine = engine
        self.speakers = speakers
        engine.attach(player)
        engine.attach(monoMixer)
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.outputChanged() }
        }
    }

    deinit {
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
    }

    /// Loading the same recording does not reset its position. AVAudioFile
    /// reads only the header here; even a long meeting starts without making
    /// another file or loading the recording into memory.
    ///
    /// The same one in another file is loaded again and stays where it was: a
    /// dictation that was continued, or a recording whose sound was packed.
    func load(id: UUID, url: URL?, videoURL: URL? = nil) {
        let heard = videoURL ?? url
        guard loadedID != id || loadedFile != heard else { return }
        let isSame = loadedID == id
        let place = isSame && currentTime < duration - 0.05 ? currentTime : 0
        let goesOn = isSame && isPlaying
        unload()
        loadedID = id
        loadedFile = heard
        loadAudio(url)
        if let videoURL {
            loadVideo(id: id, url: videoURL)
        }
        if place > 0 { seek(to: place) }
        if goesOn { toggle() }
    }

    func unload() {
        sliceStopTask?.cancel()
        sliceStopTask = nil
        stopTicking()
        scheduleID = UUID()
        stopEngine()
        if let videoTimeObserver, let videoPlayer {
            videoPlayer.removeTimeObserver(videoTimeObserver)
        }
        videoTimeObserver = nil
        videoPlayer?.pause()
        videoPlayer = nil
        videoPreviewImage = nil
        file = nil
        filmStart = nil
        loadedID = nil
        loadedFile = nil
        isPlaying = false
        currentTime = 0
        duration = 0
        failedToLoad = false
        videoFailedToLoad = false
    }

    func toggle() {
        sliceStopTask?.cancel()
        sliceStopTask = nil
        guard file != nil || videoPlayer != nil else { return }
        if isPlaying {
            pause()
        } else {
            if currentTime >= duration - 0.05 { seek(to: 0) }
            if videoPlayer != nil { playVideo() } else { playAudio() }
        }
    }

    func pause() {
        sliceStopTask?.cancel()
        sliceStopTask = nil
        guard isPlaying else { return }
        if videoPlayer != nil {
            updateVideoTime()
            videoPlayer?.pause()
        } else {
            takeBackTheWish()
            if isAtHand {
                updateTime()
                stand(at: currentTime)
                engine.pause()
            }
        }
        isPlaying = false
        stopTicking()
    }

    func seek(to time: TimeInterval) {
        guard file != nil || videoPlayer != nil else { return }
        if videoPlayer != nil {
            if filmStart != nil { filmStart = max(0, time) }
            let target = max(0, min(duration, time))
            videoPlayer?.seek(to: CMTime(seconds: target, preferredTimescale: 600)) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.currentTime = target
                }
            }
            currentTime = max(0, min(duration, time))
            let resume = isPlaying
            isPlaying = false
            stopTicking()
            if resume, currentTime < duration { playVideo() }
            return
        }
        let resume = isPlaying
        stand(at: time)
        isPlaying = false
        stopTicking()
        if resume, currentTime < duration {
            playAudio()
        } else {
            takeBackTheWish()
            if isAtHand { engine.pause() }
        }
    }

    func skip(by seconds: TimeInterval) {
        if isPlaying { updateTime() }
        seek(to: currentTime + seconds)
    }

    /// Plays a bounded slice (for example ~0.6s padded around a tapped word)
    /// and stops cleanly at `range.upperBound`.
    func playSlice(range: Range<TimeInterval>) {
        guard file != nil || videoPlayer != nil else { return }
        sliceStopTask?.cancel()
        sliceStopTask = nil
        let start = max(0, min(duration, range.lowerBound))
        let end = max(start, min(duration, range.upperBound))
        let span = end - start
        guard span > 0 else { return }

        if let videoPlayer {
            if filmStart != nil { filmStart = start }
            let target = CMTime(seconds: start, preferredTimescale: 600)
            videoPlayer.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
            currentTime = start
            playVideo()
            let activeID = loadedID
            sliceStopTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(Int((span * 1_000).rounded(.up))))
                guard !Task.isCancelled, let self, self.loadedID == activeID else { return }
                self.pause()
            }
            return
        }

        guard let file else { return }
        let sampleRate = file.processingFormat.sampleRate
        let startFramePos = AVAudioFramePosition(start * sampleRate)
        let maxRemaining = max(0, file.length - startFramePos)
        let count = AVAudioFrameCount(min(Double(maxRemaining), max(1, span * sampleRate)))
        guard count > 0 else { return }
        currentTime = start
        withTheSpeakers { [weak self] in self?.scheduleSlice(of: file, from: startFramePos, count: count, end: end) }
    }

    private func scheduleSlice(
        of file: AVAudioFile, from startFramePos: AVAudioFramePosition, count: AVAudioFrameCount, end: TimeInterval
    ) {
        let id = UUID()
        scheduleID = id
        startFrame = startFramePos
        player.stop()
        player.scheduleSegment(
            file,
            startingFrame: startFramePos,
            frameCount: count,
            at: nil,
            completionCallbackType: .dataPlayedBack
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.scheduleID == id else { return }
                self.isPlaying = false
                self.stopTicking()
                self.engine.pause()
                // The next Play goes on from the end of the slice.
                self.stand(at: end)
            }
        }
    }

    /// From where it stands to the end, also after a slice.
    private func playAudio() {
        withTheSpeakers { [weak self] in self?.scheduleTheRest() }
    }

    // MARK: - The speakers

    /// The engine can be used: its way is made, and no question is open.
    private var isAtHand: Bool { isWired && !isWaking }

    /// Schedules and plays once the engine runs. Starting it asks the sound
    /// output of the Mac, which can take its time or never answer, so that
    /// happens beside the main thread, and the window goes on living.
    private func withTheSpeakers(_ schedule: @escaping () -> Void) {
        isPlaying = true
        // An output that went away ends what was scheduled for it.
        scheduleID = UUID()
        if isAtHand, engine.isRunning {
            schedule()
            begin()
            return
        }
        wish = schedule
        guard let file else { return failed() }
        waitForAnAnswer()
        guard !isWaking else { return }
        isWaking = true
        let way = SoundWay(engine: engine, player: player, mixer: monoMixer, file: file, isWired: isWired)
        // A test that renders by itself has no output to wait for.
        guard !engine.isInManualRenderingMode else { return answered(speakers.open(way), for: way) }
        // A sound that nobody waits for any more keeps this thread and no other.
        DispatchQueue.global(qos: .userInitiated).async { [speakers, weak self] in
            let runs = speakers.open(way)
            Task { @MainActor [weak self] in
                guard let self else { return way.engine.stop() }
                self.answered(runs, for: way)
            }
        }
    }

    private func answered(_ runs: Bool, for way: SoundWay) {
        isWaking = false
        isWired = runs
        guard let wish else { return stopEngine() }
        guard way.file === file else {
            // Another sound was opened meanwhile, and Play was pressed there.
            stopEngine()
            return withTheSpeakers(wish)
        }
        guard runs else { return failed() }
        // Headphones that came or went in this moment stopped it again.
        guard engine.isRunning else { return withTheSpeakers(wish) }
        takeBackTheWish()
        wish()
        begin()
    }

    private func begin() {
        player.play()
        failedToLoad = false
        isPlaying = true
        startTicking()
    }

    private func failed() {
        takeBackTheWish()
        failedToLoad = true
        isPlaying = false
        stopTicking()
    }

    private func takeBackTheWish() {
        wish = nil
        patience?.cancel()
        patience = nil
    }

    /// Counted from the first press. An output that starts and stops at once is
    /// asked again and again, and that ends too.
    private func waitForAnAnswer() {
        guard patience == nil else { return }
        patience = Task { @MainActor [weak self, speakers] in
            try? await Task.sleep(for: speakers.patience)
            guard !Task.isCancelled, let self, self.isWaking else { return }
            self.failed()
        }
    }

    private func playVideo() {
        guard let videoPlayer else { return }
        videoPlayer.play()
        failedToLoad = false
        isPlaying = true
        startTicking()
    }

    private func loadAudio(_ url: URL?) {
        guard let url, let file = try? AVAudioFile(forReading: url), file.length > 0 else {
            failedToLoad = true
            return
        }
        self.file = file
        duration = Double(file.length) / file.processingFormat.sampleRate
        stand(at: 0)
    }

    private func stopEngine() {
        takeBackTheWish()
        guard isAtHand else { return }
        isWired = false
        player.stop()
        engine.stop()
    }

    private func loadVideo(id: UUID, url: URL) {
        guard let asset = try? LocalRecordingAsset.make(url: url) else {
            videoFailedToLoad = true
            return
        }
        let item = AVPlayerItem(asset: asset)
        let video = AVPlayer(playerItem: item)
        video.actionAtItemEnd = .pause
        videoPlayer = video
        filmStart = 0
        videoTimeObserver = video.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.1, preferredTimescale: 600),
            queue: .main
        ) { [weak self, weak video] time in
            guard video != nil else { return }
            Task { @MainActor [weak self] in
                // Until the film is open its clock says nothing yet.
                guard let self, self.loadedID == id, self.filmStart == nil else { return }
                self.currentTime = max(0, time.seconds.isFinite ? time.seconds : 0)
            }
        }
        Task { @MainActor [weak self, weak video] in
            guard let self, self.loadedID == id, let video else { return }
            let loadedDuration = try? await asset.load(.duration)
            guard self.videoPlayer === video else { return }
            if let loadedDuration, loadedDuration.seconds.isFinite, loadedDuration.seconds > 0 {
                self.duration = loadedDuration.seconds
                // A screen take uses the muxed movie as its one playback
                // source. Keep the WAV around for transcription and export,
                // but do not route it through a second audio graph.
                self.file = nil
                self.stopEngine()
                // Someone may have asked for a place, or pressed Play, before
                // its length was known.
                let place = min(self.filmStart ?? 0, self.duration)
                self.currentTime = place
                self.videoPlayer = video
                // AVPlayerLayer intentionally stays black until it has a
                // decoded frame. Prime the item at that place so opening
                // a saved recording never looks like a failed black movie.
                if !self.isPlaying { video.pause() }
                await video.seek(
                    to: CMTime(seconds: place, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero
                )
                guard self.videoPlayer === video else { return }
                self.filmStart = nil
                // The page shows it only while the film stands at its start.
                let preview = await Self.makePreviewImage(from: url)
                guard self.videoPlayer === video else { return }
                self.videoPreviewImage = preview
            } else {
                let place = self.filmStart ?? 0
                self.filmStart = nil
                if let observer = self.videoTimeObserver {
                    video.removeTimeObserver(observer)
                    self.videoTimeObserver = nil
                }
                self.videoFailedToLoad = true
                self.videoPlayer = nil
                // The sound alone stands where the film was asked to.
                self.seek(to: place)
            }
        }
    }

    private static func makePreviewImage(from url: URL) async -> NSImage? {
        let image: CGImage? = await Task.detached(priority: .utility) { () -> CGImage? in
            guard let asset = try? LocalRecordingAsset.make(url: url) else { return nil }
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 1_280, height: 1_280)
            return try? generator.copyCGImage(at: .zero, actualTime: nil)
        }.value
        guard let image else { return nil }
        return NSImage(cgImage: image, size: .zero)
    }

    /// The next Play goes on from there.
    private func stand(at time: TimeInterval) {
        guard let file else { return }
        scheduleID = UUID()
        if isAtHand { player.stop() }
        startFrame = AVAudioFramePosition(max(0, min(duration, time)) * file.processingFormat.sampleRate)
        currentTime = Double(startFrame) / file.processingFormat.sampleRate
    }

    private func scheduleTheRest() {
        guard let file else { return }
        stand(at: currentTime)
        let id = scheduleID
        let remaining = file.length - startFrame
        guard remaining > 0 else { return }
        player.scheduleSegment(
            file, startingFrame: startFrame, frameCount: AVAudioFrameCount(remaining),
            at: nil, completionCallbackType: .dataPlayedBack
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                // Stop, seek and loading another file also complete an old
                // schedule. Only the one still playing may finish the UI.
                guard let self, self.scheduleID == id else { return }
                self.currentTime = self.duration
                self.isPlaying = false
                self.stopTicking()
                self.engine.pause()
            }
        }
    }

    private func updateTime() {
        // Until the output has asked for its first sound, the node has a time
        // without a number in it, and turning that into the player's time
        // throws an Objective-C exception, which Swift cannot catch.
        guard isAtHand, let file, let renderTime = player.lastRenderTime, renderTime.isSampleTimeValid,
              let time = player.playerTime(forNodeTime: renderTime), time.isSampleTimeValid else { return }
        currentTime = min(duration, Double(startFrame) / file.processingFormat.sampleRate
            + Double(time.sampleTime) / time.sampleRate)
    }

    private func outputChanged() {
        guard videoPlayer == nil else { return }
        // While the output is being asked, what follows the answer starts anew.
        guard file != nil, !isWaking else { return }
        // Configuration changes stop the engine and clear scheduled audio.
        // Every Play schedules what follows its place.
        if isPlaying { playAudio() }
    }

    private func startTicking() {
        stopTicking()
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.videoPlayer != nil { self.updateVideoTime() } else { self.updateTime() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        tick = timer
    }

    private func stopTicking() {
        tick?.invalidate()
        tick = nil
    }

    private func updateVideoTime() {
        guard filmStart == nil, let time = videoPlayer?.currentTime().seconds, time.isFinite else { return }
        currentTime = min(duration, max(0, time))
        if duration > 0, currentTime >= duration - 0.05 {
            isPlaying = false
            stopTicking()
        }
    }
}

/// What sound goes through. Only the one call that waits for the output uses
/// it beside the main thread, and nobody else touches it until that is back.
struct SoundWay: @unchecked Sendable {
    let engine: AVAudioEngine
    let player: AVAudioPlayerNode
    let mixer: AVAudioMixerNode
    let file: AVAudioFile
    let isWired: Bool
}

/// The sound output of the Mac.
struct Speakers: Sendable {
    /// Bluetooth headphones take a few seconds to wake.
    var patience: Duration = .seconds(10)
    /// Connects the way and starts it. Returns whether it runs, or never.
    var open: @Sendable (SoundWay) -> Bool = { way in
        if !way.isWired {
            let format = way.file.processingFormat
            guard let mono = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 1) else { return false }
            way.engine.connect(way.player, to: way.mixer, format: format)
            way.engine.connect(way.mixer, to: way.engine.mainMixerNode, format: mono)
            // Core Audio uses equal-power gains when downmixing stereo. Leave
            // enough headroom for two simultaneous full-scale voices.
            way.mixer.outputVolume = format.channelCount == 2 ? sqrt(0.5) : 1
            // Leave the main mixer's output format to macOS so it follows a
            // change between speakers and headphones.
        }
        if !way.engine.isRunning { try? way.engine.start() }
        return way.engine.isRunning
    }
}
