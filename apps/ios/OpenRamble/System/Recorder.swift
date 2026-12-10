import AVFoundation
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
    /// How loud the voice is right now, 0 to 1.
    func level() -> Float
    /// Called when the system takes the microphone away (a call, Siri).
    var onInterruption: (() -> Void)? { get set }
    /// Whether recording can start without asking the person first, which
    /// an intent running in the background cannot do.
    var isAllowed: Bool { get }
    /// Stable identifier of the active input route (built-in mic, AirPods,
    /// wired headset) so Voice Lock fails open cleanly on microphone switches.
    var activeInputDeviceUID: String? { get }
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
    private let engine = AVAudioEngine()
    private var sink: AudioSink?
    private var url: URL?
    private var observers: [any NSObjectProtocol] = []

    var isAllowed: Bool {
        AVAudioApplication.shared.recordPermission == .granted
    }

    var activeInputDeviceUID: String? {
        AVAudioSession.sharedInstance().currentRoute.inputs.first?.uid
    }

    func start(to url: URL) async throws -> AsyncStream<[Float]> {
        guard await AVAudioApplication.requestRecordPermission() else {
            throw RecordingError.microphoneDenied
        }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .spokenAudio, options: [.defaultToSpeaker, .allowBluetoothHFP])
            try session.setActive(true)
        } catch {
            throw RecordingError.couldNotStart(error.localizedDescription)
        }
        let (stream, continuation) = AsyncStream<[Float]>.makeStream()
        let sink: AudioSink
        do {
            sink = try AudioSink(url: url, continuation: continuation)
            try listen(with: sink)
        } catch {
            continuation.finish()
            try? FileManager.default.removeItem(at: url)
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            if let error = error as? RecordingError { throw error }
            throw RecordingError.couldNotStart(error.localizedDescription)
        }
        self.sink = sink
        self.url = url
        observe(session)
        return stream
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

    func level() -> Float {
        sink?.level ?? 0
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
        guard let sink else { return 0 }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.sink = nil
        let frames = sink.close()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        return frames
    }

    private func observe(_ session: AVAudioSession) {
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification, object: session, queue: .main
        ) { [weak self] note in
            let began = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                .flatMap(AVAudioSession.InterruptionType.init) == .began
            guard began else { return }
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

    private func microphoneChanged() {
        guard let sink else { return }
        engine.inputNode.removeTap(onBus: 0)
        do {
            try listen(with: sink)
        } catch {
            onInterruption?()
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
    private let source: URL
    private var writer: WaveFileWriter?
    private var continuation: AsyncStream<[Float]>.Continuation?
    private var playing: Task<Void, Never>?
    private var destination: URL?
    private var loudness: Float = 0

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
        loudness = 0
        return Double(frames) / Double(WaveFileWriter.sampleRate)
    }

    func discard() {
        _ = stop()
        if let destination { try? FileManager.default.removeItem(at: destination) }
    }

    func level() -> Float { loudness }

    private func deliver(_ samples: [Float]) {
        guard let writer, let continuation else { return }
        let stored = samples.map(WaveFileWriter.stored)
        let heard = stored.map(WaveFileWriter.heard)
        guard (try? writer.append(stored)) != nil else { return }
        let power = heard.reduce(0) { $0 + $1 * $1 } / Float(max(heard.count, 1))
        loudness = AudioSink.normalized(decibels: 10 * log10(max(power, 1e-12)))
        continuation.yield(heard)
    }
}
#endif
