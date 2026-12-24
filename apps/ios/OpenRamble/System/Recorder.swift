import AVFoundation
import DictationCore
import Foundation
import LocalASR

/// Something that records a take into a file and lets the app hear it meanwhile.
@MainActor
protocol VoiceRecording: AnyObject {
    /// Starts writing 16 kHz mono PCM to `url`. The stream hands over the same
    /// audio as it is heard, and ends when recording stops.
    func start(to url: URL) async throws -> AsyncStream<[Float]>
    /// Stops and returns the seconds recorded. The file is complete when this returns.
    func stop() -> TimeInterval
    /// Stops and deletes the file.
    func discard()
    /// How loud the voice is right now, in decibels under the loudest there is.
    func decibels() -> Float
    /// Called when no more sound arrives: the system's audio was started
    /// afresh, or the file takes no more.
    var onInterruption: (() -> Void)? { get set }
    /// Called with `true` when somebody else takes the microphone (a call,
    /// Siri, an alarm), and with `false` when they are done with it.
    var onBreak: ((_ isTaken: Bool) -> Void)? { get set }
    /// Takes the microphone back after a break and goes on with the same file.
    /// Throws while somebody else still has it.
    func goOn() throws
    /// Why the file took no more sound, when that is what ended the take.
    var writeFailure: (any Error)? { get }
    /// Whether recording can start without asking the person first, which
    /// an intent running in the background cannot do.
    var isAllowed: Bool { get }
    /// Stable identifier of the active input route (built-in mic, AirPods,
    /// wired headset) so Voice Lock fails open cleanly on microphone switches.
    var activeInputDeviceUID: String? { get }
    /// Whether capture is temporarily paused mid-take without closing the file.
    var isPaused: Bool { get }
    /// Pauses or resumes audio capture cleanly mid-take.
    func setPaused(_ paused: Bool)
    /// Prefers the iPhone's built-in microphone over Bluetooth HFP AirPods mic
    /// so walking/running stays crisp and stereo A2DP output stays intact.
    var preferBuiltInMicOverAirPods: Bool { get set }
    /// Ducks background audio while recording and restores it on stop.
    var duckBackgroundAudio: Bool { get set }
}

extension VoiceRecording {
    var writeFailure: (any Error)? { nil }
    var onBreak: ((Bool) -> Void)? {
        get { nil }
        set {}
    }
    func goOn() throws {}
}

/// The iPhone's microphone.
///
/// One path for the audio: the microphone's buffers are brought to the rate
/// the engine needs (16 kHz mono), written to the take's file as they arrive,
/// and handed to the app, which writes the words while the person is still
/// speaking. The file is whole at every moment (`WaveFileWriter`), so a take
/// survives the app being ended mid-sentence.
@MainActor
final class MicrophoneRecorder: VoiceRecording {
    var onInterruption: (() -> Void)?
    var onBreak: ((Bool) -> Void)?
    /// Somebody else has the microphone, and the engine stands still.
    private var isTaken = false
    private(set) var writeFailure: (any Error)?
    var preferBuiltInMicOverAirPods: Bool = false
    var duckBackgroundAudio: Bool = true
    private var engine = AVAudioEngine()
    /// The system's audio was started afresh. What was made before stays silent.
    private var needsNewEngine = false
    private var sink: AudioSink?
    private var url: URL?
    private var observers: [any NSObjectProtocol] = []
    private var mediaPolicy = MediaAutoPausePolicy()

    init() {
        // Heard for as long as the app runs, also while nothing is recorded.
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.needsNewEngine = true }
        }
    }

    var isAllowed: Bool {
        AVAudioApplication.shared.recordPermission == .granted
    }

    var isPaused: Bool {
        sink?.isPaused ?? false
    }

    var activeInputDeviceUID: String? {
        AVAudioSession.sharedInstance().currentRoute.inputs.first?.uid
    }

    func setPaused(_ paused: Bool) {
        sink?.isPaused = paused
    }

    func start(to url: URL) async throws -> AsyncStream<[Float]> {
        guard await AVAudioApplication.requestRecordPermission() else {
            throw RecordingError.microphoneDenied
        }
        if needsNewEngine {
            engine = AVAudioEngine()
            needsNewEngine = false
        }
        let session = AVAudioSession.sharedInstance()
        let availableInputs = (session.availableInputs ?? []).map {
            IOSAudioRoutePlanner.descriptor(
                for: $0,
                isDefault: $0.uid == session.currentRoute.inputs.first?.uid,
                isOutput: false
            )
        }
        let activeOutput = session.currentRoute.outputs.first.map {
            IOSAudioRoutePlanner.descriptor(for: $0, isDefault: true, isOutput: true)
        }
        let plan = IOSAudioRoutePlanner.plan(
            preferBuiltInMicOverAirPods: preferBuiltInMicOverAirPods,
            duckBackgroundAudio: duckBackgroundAudio,
            availableInputs: availableInputs,
            activeOutput: activeOutput
        )
        _ = mediaPolicy.onDictationStarted(
            isMediaActivelyPlaying: session.isOtherAudioPlaying,
            outputRoute: plan.outputRoute
        )
        do {
            try session.setCategory(.playAndRecord, mode: .spokenAudio, options: plan.sessionOptions)
            // Asked again: the session lists plugged-in microphones only once
            // it may record.
            let inputs = session.availableInputs ?? []
            if IOSAudioRoutePlanner.usesPhoneMicrophone(
                preferBuiltInMicOverAirPods: preferBuiltInMicOverAirPods,
                inputs: inputs.map { IOSAudioRoutePlanner.descriptor(for: $0) }
            ), let builtIn = inputs.first(where: { $0.portType == .builtInMic }) {
                try? session.setPreferredInput(builtIn)
            } else {
                try? session.setPreferredInput(nil)
            }
            // A call that is shown as a banner then takes the microphone only
            // when it is answered, not while it rings.
            try? session.setPrefersNoInterruptionsFromSystemAlerts(true)
            try session.setActive(true)
        } catch {
            mediaPolicy.reset()
            throw RecordingError.couldNotStart(error.localizedDescription)
        }
        let (stream, continuation) = AsyncStream<[Float]>.makeStream()
        let sink: AudioSink
        do {
            sink = try AudioSink(url: url, continuation: continuation)
            sink.onFull = { [weak self, weak sink] error in
                Task { @MainActor [weak self, weak sink] in
                    guard let self, let sink, self.sink === sink else { return }
                    self.writeFailure = error
                    self.onInterruption?()
                }
            }
            try listen(with: sink)
        } catch {
            continuation.finish()
            try? FileManager.default.removeItem(at: url)
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            mediaPolicy.reset()
            if let error = error as? RecordingError { throw error }
            throw RecordingError.couldNotStart(error.localizedDescription)
        }
        self.sink = sink
        self.url = url
        writeFailure = nil
        observe(session)
        return stream
    }

    func goOn() throws {
        guard isTaken, let sink else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setActive(true)
        } catch let error as NSError where error.code == AVAudioSession.ErrorCode.cannotInterruptOthers.rawValue {
            // Off the screen iOS gives the microphone only to an app that
            // lets the others play on.
            try session.setCategory(
                session.category, mode: session.mode, options: session.categoryOptions.union(.mixWithOthers)
            )
            try session.setActive(true)
        }
        // The engine that was cut off can stay silent.
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        engine = AVAudioEngine()
        needsNewEngine = false
        try listen(with: sink)
        isTaken = false
        observe(session)
    }

    func stop() -> TimeInterval {
        let frames = end()
        return Double(frames) / Double(WaveFileWriter.sampleRate)
    }

    func discard() {
        _ = end()
        if let url { try? FileManager.default.removeItem(at: url) }
        url = nil
    }

    func decibels() -> Float {
        sink?.decibels ?? -.infinity
    }

    // MARK: - The engine

    private func listen(with sink: AudioSink) throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw RecordingError.couldNotStart(String(localized: "the microphone is not available"))
        }
        try sink.attach(to: input, format: format)
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw RecordingError.couldNotStart(error.localizedDescription)
        }
    }

    private func end() -> Int {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        isTaken = false
        guard let sink else { return 0 }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.sink = nil
        let frames = sink.close()
        _ = mediaPolicy.onDictationEnded(isMediaCurrentlyPlaying: false)
        try? AVAudioSession.sharedInstance().setPreferredInput(nil)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        return frames
    }

    /// What a notification of iOS says about the microphone: that it is taken,
    /// that it is free, or one after the other.
    nonisolated static func breaks(in note: [AnyHashable: Any]?) -> [Bool] {
        let type = (note?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
        let reason = (note?[AVAudioSessionInterruptionReasonKey] as? UInt).flatMap(AVAudioSession.InterruptionReason.init)
        switch type {
        // Headphones that are gone do not come back, and the phone has a
        // microphone of its own.
        case .began: return reason == .routeDisconnected ? [true, false] : [true]
        // Whether iOS thinks that a player should play on does not matter: the
        // person was speaking, and the take waits only for a short time.
        case .ended: return [false]
        default: return []
        }
    }

    private func observe(_ session: AVAudioSession) {
        let center = NotificationCenter.default
        for observer in observers { center.removeObserver(observer) }
        observers = []
        observers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification, object: session, queue: .main
        ) { [weak self] note in
            let breaks = Self.breaks(in: note.userInfo)
            MainActor.assumeIsolated {
                for isTaken in breaks {
                    if isTaken { self?.isTaken = true }
                    self?.onBreak?(isTaken)
                }
            }
        })
        // The system's audio was started afresh: no more sound arrives here.
        observers.append(center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.onInterruption?() }
        })
        // Headphones were plugged in or taken out: the microphone changed
        // under the engine, which stops. Carry on with the new one; if that
        // is not possible, end the take with what was heard.
        observers.append(center.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.microphoneChanged() }
        })
    }

    private func microphoneChanged(isLastTry: Bool = false) {
        guard let sink, !isTaken else { return }
        engine.inputNode.removeTap(onBus: 0)
        do {
            try listen(with: sink)
        } catch {
            if isLastTry { onInterruption?(); return }
            // A call changes the microphone too, and iOS can say a moment
            // later that it was a call.
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, self.sink === sink else { return }
                self.microphoneChanged(isLastTry: true)
            }
        }
    }
}

#if DEBUG
/// Plays a real recording in place of the microphone, for the Simulator and
/// for screenshots: launch with `-replay /path/to/speech.wav`. The recording
/// arrives at the speed it was spoken, followed by silence until the take is
/// stopped, so the page is written as it would be from a voice, and the words
/// that appear are real recognition of real speech. Not compiled into release
/// builds.
@MainActor
final class ReplayRecorder: VoiceRecording {
    var onInterruption: (() -> Void)?
    let isAllowed = true
    var activeInputDeviceUID: String? { "ReplayRecorder" }
    var preferBuiltInMicOverAirPods: Bool = false
    var duckBackgroundAudio: Bool = true
    private(set) var isPaused: Bool = false
    private let source: URL
    private var writer: WaveFileWriter?
    private var continuation: AsyncStream<[Float]>.Continuation?
    private var playing: Task<Void, Never>?
    private var destination: URL?
    private var loudness: Float = -.infinity

    func setPaused(_ paused: Bool) {
        isPaused = paused
        if paused { loudness = -.infinity }
    }

    init(source: URL) {
        self.source = source
    }

    static func fromLaunchArguments() -> ReplayRecorder? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-replay"), arguments.indices.contains(index + 1) else { return nil }
        return ReplayRecorder(source: URL(filePath: arguments[index + 1]))
    }

    func start(to url: URL) async throws -> AsyncStream<[Float]> {
        let source = source
        let samples: [Float]
        let writer: WaveFileWriter
        do {
            samples = try await Task.detached { try AudioFileReader().samples(from: source) }.value
            writer = try WaveFileWriter(url: url)
        } catch {
            throw RecordingError.couldNotStart(error.localizedDescription)
        }
        let (stream, continuation) = AsyncStream<[Float]>.makeStream()
        self.writer = writer
        self.continuation = continuation
        destination = url
        playing = Task { [weak self] in
            // A tenth of a second at a time, as a microphone would give it.
            let step = WaveFileWriter.sampleRate / 10
            let began = ContinuousClock.now
            var position = 0
            while !Task.isCancelled {
                let end = min(position + step, samples.count)
                let chunk = position < end ? Array(samples[position..<end]) : [Float](repeating: 0, count: step)
                self?.deliver(chunk)
                position += step
                try? await Task.sleep(until: began + .milliseconds(100) * (position / step), clock: .continuous)
            }
        }
        return stream
    }

    func stop() -> TimeInterval {
        playing?.cancel()
        playing = nil
        let frames = writer?.frames ?? 0
        writer?.close()
        writer = nil
        continuation?.finish()
        continuation = nil
        loudness = -.infinity
        return Double(frames) / Double(WaveFileWriter.sampleRate)
    }

    func discard() {
        _ = stop()
        if let destination { try? FileManager.default.removeItem(at: destination) }
    }

    func decibels() -> Float { loudness }

    private func deliver(_ samples: [Float]) {
        guard !isPaused, let writer, let continuation else { return }
        let stored = samples.map(WaveFileWriter.stored)
        let heard = stored.map(WaveFileWriter.heard)
        guard (try? writer.append(stored)) != nil else { return }
        let power = heard.reduce(0) { $0 + $1 * $1 } / Float(max(heard.count, 1))
        loudness = 10 * log10(max(power, 1e-12))
        continuation.yield(heard)
    }
}
#endif
