import AVFoundation
import CoreAudio
import DictationCore
import Foundation
import RambleCore
import os

/// The five noise loops that join in while a story is read aloud.
/// See `THIRD_PARTY_LICENSES.md` for who recorded them.
enum GameSound {
    /// Sample rate of the bundled `.m4a` loops, in Hz.
    static let loopRate: UInt32 = 24_000
    /// AAC priming samples to discard when `AVAudioFile` decodes past the exact
    /// loop length, so the seam repeats without a gap.
    static let primingDrop = 1_024
    /// Every guest, in the order they join in.
    static let guests: [FfiGuest] = [.radio, .cafe, .neighbours, .band, .goose]

    /// Bundle resource name (without `.m4a`) for `guest` in `language`.
    static func resourceName(for guest: FfiGuest, language: AppLanguage) -> String {
        switch guest {
        case .radio: "game-radio"
        case .cafe: "game-cafe"
        case .neighbours: language == .russian ? "game-talk-ru" : "game-talk-en"
        case .band: "game-band"
        case .goose: "game-goose"
        }
    }

    /// Exact mono sample count at 24 kHz for one seamless cycle.
    static func expectedFrames(for guest: FfiGuest) -> Int {
        switch guest {
        case .goose: 576_000
        case .radio, .cafe, .neighbours, .band: 1_080_000
        }
    }

    /// Trims AAC priming and trailing padding down to `expected` samples so the
    /// loop repeats without a gap.
    static func trim(_ samples: [Float], expected: Int) -> [Float] {
        guard expected > 0, samples.count > expected else { return samples }
        let drop = min(primingDrop, samples.count - expected)
        return Array(samples[drop..<(drop + expected)])
    }

    /// Reads one guest's loop from `bundle` into memory as 24 kHz mono Float32.
    static func loop(for guest: FfiGuest, language: AppLanguage, in bundle: Bundle = .app) -> [Float] {
        let name = resourceName(for: guest, language: language)
        guard let url = bundle.url(forResource: name, withExtension: "m4a"),
              let file = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        else { return [] }
        let expected = expectedFrames(for: guest)
        let chunkCapacity: AVAudioFrameCount = 65_536
        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: file.processingFormat,
            frameCapacity: chunkCapacity
        ) else { return [] }
        var raw: [Float] = []
        raw.reserveCapacity(max(expected + primingDrop * 2, Int(file.length)))
        while true {
            buffer.frameLength = 0
            do {
                try file.read(into: buffer)
            } catch {
                break
            }
            let count = Int(buffer.frameLength)
            guard count > 0, let channel = buffer.floatChannelData?[0] else { break }
            raw.append(contentsOf: UnsafeBufferPointer(start: channel, count: count))
        }
        return trim(raw, expected: expected)
    }
}

/// Plays the mixed guest noise through the loudspeaker, or stands in for one
/// in tests. Real output never queries audio hardware on the main thread.
protocol GameNoiseOutput: AnyObject, Sendable {
    /// Keep a device snapshot only while the game is on screen.
    func observeOutput(_ visible: Bool)
    /// Watch from Begin, even while the microphone is still opening.
    func watchRoute(_ change: @escaping @MainActor @Sendable () -> Void)
    /// Open the device only once microphone access is settled.
    func start(language: AppLanguage)
    /// Applies a `guests` effect from `FfiGame`.
    func setGuests(_ shares: [FfiGuestShare], seconds: Double)
    /// Applies a `volume` effect from `FfiGame`.
    func setVolume(_ volume: Double, seconds: Double)
    /// Ends the fade by this deadline even if the sound queue stalls.
    func pause(after seconds: Double)
    /// Loudness in dB of the noise sounding now, or `-120` when silent or when
    /// no output device is available. Non-blocking.
    func currentPlayed() -> Double
    /// Individual guest loudness in `0...1`, for drawing. Non-blocking.
    func loud(_ guest: FfiGuest) -> Double
    /// Stops playback immediately and drops all audio state from memory.
    func stop()
}

/// One ring per open device. The producer fills whole blocks off the audio
/// thread. Only the render callback takes samples out. Closing this ring is
/// final, including for blocks mixed before the cut and submitted afterwards.
final class GamePlayback: Sendable {
    private struct Block: Sendable {
        var samples: [Float] = []
        var played: Double = -120
        var levels: [FfiGuest: Double] = [:]
    }

    private struct Ring: Sendable {
        var blocks = Array(repeating: Block(), count: GameSoundPlayer.blocksAhead)
        var head = 0
        var count = 0
        var offset = 0
        /// Whether the last block that was played made a sound.
        var isSounding = false
        var deadline: ContinuousClock.Instant?

        var isSilent: Bool {
            guard let deadline else { return false }
            return .now >= deadline
        }
    }

    private let ring = OSAllocatedUnfairLock(initialState: Ring())

    let outputID: AudioDeviceID?
    let onChange: @MainActor @Sendable () -> Void

    init(outputID: AudioDeviceID? = nil, onChange: @escaping @MainActor @Sendable () -> Void = {}) {
        self.outputID = outputID
        self.onChange = onChange
    }

    var queued: Int { ring.withLock { $0.count } }
    var isSilent: Bool { ring.withLock { $0.isSilent } }
    var played: Double {
        ring.withLock { $0.count == 0 || $0.isSilent ? -120 : $0.blocks[$0.head].played }
    }

    func loud(_ guest: FfiGuest) -> Double {
        ring.withLock { $0.count == 0 || $0.isSilent ? 0 : ($0.blocks[$0.head].levels[guest] ?? 0) }
    }

    func stop() {
        ring.withLock { $0.deadline = .now }
    }

    func finish(after seconds: Double) {
        let end = ContinuousClock.now.advanced(by: .seconds(seconds))
        ring.withLock { state in
            // A guest nobody has heard yet must not begin inside the fade.
            if !state.isSounding, state.blocks[state.head].played > -120 { state.deadline = .now }
            // Nothing queued yet means there is nothing to fade.
            state.deadline = state.count == 0 ? .now : min(state.deadline ?? end, end)
            // The first guest may be queued behind a block of silence.
            if state.blocks[state.head].played <= -120 { state.deadline = .now }
        }
    }

    func submit(_ samples: [Float], played: Double, levels: [FfiGuest: Double]) {
        ring.withLock { state in
            guard !samples.isEmpty, !state.isSilent, state.count < state.blocks.count else { return }
            let tail = (state.head + state.count) % state.blocks.count
            // The producer alone releases the previous block's storage.
            state.blocks[tail] = Block(samples: samples, played: played, levels: levels)
            state.count += 1
        }
    }

    /// Mono Float32 at the device rate. Never allocate, mix or wait here.
    func render(_ buffer: UnsafeMutableBufferPointer<Float>) {
        buffer.initialize(repeating: 0)
        guard let destination = buffer.baseAddress else { return }
        _ = ring.withLockIfAvailableUnchecked { state in
            guard !state.isSilent else { return }
            var written = 0
            while written < buffer.count, state.count > 0 {
                state.isSounding = state.blocks[state.head].played > -120
                let samples = state.blocks[state.head].samples
                let n = min(buffer.count - written, samples.count - state.offset)
                samples.withUnsafeBufferPointer { source in
                    if let base = source.baseAddress {
                        destination.advanced(by: written).update(from: base.advanced(by: state.offset), count: n)
                    }
                }
                state.offset += n
                written += n
                if state.offset == samples.count {
                    state.offset = 0
                    state.head = (state.head + 1) % state.blocks.count
                    state.count -= 1
                }
            }
        }
    }
}

protocol GameSpeaker: AnyObject {
    var rate: UInt32 { get }
    func close()
}

/// The driver asks for the next slice of the ring. No independently scheduled
/// player buffers can keep sounding while the engine is being torn down.
final class EngineSpeaker: GameSpeaker {
    let rate: UInt32
    private let engine: AVAudioEngine
    private let observer: any NSObjectProtocol

    init?(playback: GamePlayback, onChange: @escaping @Sendable () -> Void) {
        let engine = AVAudioEngine()
        let output = engine.outputNode.outputFormat(forBus: 0)
        let rate = output.sampleRate.rounded()
        guard rate.isFinite, rate > 0, output.channelCount > 0,
              let format = AVAudioFormat(
                  commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false
              )
        else { return nil }
        let node = AVAudioSourceNode(format: format) { _, _, frames, list in
            let channel = list.pointee.mBuffers.mData?.assumingMemoryBound(to: Float.self)
            guard let channel else { return kAudio_ParamError }
            playback.render(UnsafeMutableBufferPointer(start: channel, count: Int(frames)))
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        let observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { _ in onChange() }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            NotificationCenter.default.removeObserver(observer)
            return nil
        }
        self.rate = UInt32(rate)
        self.engine = engine
        self.observer = observer
    }

    func close() {
        NotificationCenter.default.removeObserver(observer)
        engine.stop()
    }
}

final class GameSoundPlayer: GameNoiseOutput, @unchecked Sendable {
    static let blockDuration: Double = 0.05
    static let blocksAhead = 3

    /// Only the sound queue opens, feeds or tears down a device.
    private final class EngineState: @unchecked Sendable {
        var playback: GamePlayback?
        var speaker: (any GameSpeaker)?
        var crowd: FfiCrowd?
        var hasSounded = false
        var blockFrames: UInt32 = 0
        var timer: DispatchSourceTimer?
        var loader: Task<Void, Never>?

        func close() {
            playback?.stop()
            playback = nil
            timer?.cancel()
            timer = nil
            loader?.cancel()
            loader = nil
            speaker?.close()
            speaker = nil
            crowd = nil
            hasSounded = false
        }
    }

    /// Registration must also work while the sound queue closes a previous
    /// device. Only the routes queue touches these two fields.
    private final class RouteWatch: @unchecked Sendable {
        var playback: GamePlayback?
        var listener: AudioObjectPropertyListenerBlock?

        func close() {
            guard let listener else { return }
            var address = GameSoundPlayer.defaultOutputAddress
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &address, GameSoundPlayer.routes, listener
            )
            self.listener = nil
            playback = nil
        }
    }

    private let watch = RouteWatch()
    private static let routes = DispatchQueue(label: "is.waiwai.dictation.game-routes", qos: .userInitiated)
    private static var defaultOutputAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private static func defaultOutput() -> AudioDeviceID? {
        var address = defaultOutputAddress
        var id = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id
        ) == noErr else { return nil }
        return id
    }

    private let readOutput: @Sendable () -> AudioDeviceID?
    private let lastOutput = OSAllocatedUnfairLock<AudioDeviceID?>(initialState: nil)
    var knownOutput: AudioDeviceID? { lastOutput.withLock { $0 } }
    private let bundle: Bundle
    private let openSpeaker: @Sendable (GamePlayback, @escaping @Sendable () -> Void) -> (any GameSpeaker)?
    private let queue = DispatchQueue(label: "is.waiwai.dictation.game-sound", qos: .userInitiated)
    private let state = EngineState()
    private let active = OSAllocatedUnfairLock<GamePlayback?>(initialState: nil)
    private var current: GamePlayback? { active.withLock { $0 } }

    init(
        bundle: Bundle = .app,
        readOutput: @escaping @Sendable () -> AudioDeviceID? = GameSoundPlayer.defaultOutput,
        openSpeaker: @escaping @Sendable (GamePlayback, @escaping @Sendable () -> Void) -> (any GameSpeaker)? = {
            EngineSpeaker(playback: $0, onChange: $1)
        }
    ) {
        self.bundle = bundle
        self.openSpeaker = openSpeaker
        self.readOutput = readOutput
    }

    deinit {
        current?.stop()
        Self.routes.async { [watch] in watch.close() }
        queue.async { [state] in state.close() }
    }

    /// Allow for the blocks already mixed. The render deadline also covers a
    /// stalled producer or device.
    static func fadeSeconds(volume: Double, seconds: Double, inFlight: Int) -> Double {
        guard volume == 0, seconds > 0, seconds <= 0.35 else { return seconds }
        let buffered = Double(inFlight) * blockDuration
        return max(0.02, seconds - buffered - 0.03)
    }

    static func pauseDelayMilliseconds(for seconds: Double) -> Int {
        guard seconds > 0 else { return 0 }
        let clamped = seconds <= 0.35 ? seconds : seconds + 0.05
        return max(0, Int((clamped * 1_000).rounded()))
    }

    private func refreshOutput() {
        let id = readOutput()
        lastOutput.withLock { $0 = id }
    }

    private func checkOutput(_ playback: GamePlayback) -> Bool {
        let id = readOutput()
        guard current === playback, !playback.isSilent else { return false }
        guard let id, id == playback.outputID else {
            lastOutput.withLock { $0 = id }
            routeChanged(playback)
            return false
        }
        return true
    }

    func observeOutput(_ visible: Bool) {
        if !visible { stop() }
        Self.routes.async { [weak self, watch, lastOutput] in
            if visible {
                self?.installListener()
            } else {
                watch.close()
                lastOutput.withLock { $0 = nil }
            }
        }
    }

    private func installListener() {
        guard watch.listener == nil else { return }
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            if let playback = self.watch.playback { self.routeChanged(playback) }
            self.refreshOutput()
        }
        var address = Self.defaultOutputAddress
        guard AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &address, Self.routes, listener
        ) == noErr else { return }
        watch.listener = listener
        refreshOutput()
    }

    func watchRoute(_ change: @escaping @MainActor @Sendable () -> Void) {
        stop()
        // Never ask the hardware here. A Begin before the first snapshot
        // gets the same silent pause as a change of device.
        let playback = GamePlayback(outputID: knownOutput, onChange: change)
        active.withLock { $0 = playback }
        Self.routes.async { [weak self] in
            guard let self, self.current === playback else { return }
            self.installListener()
            guard self.watch.listener != nil else {
                self.routeChanged(playback)
                return
            }
            if self.checkOutput(playback) { self.watch.playback = playback }
        }
    }

    /// Keep start and its first volume and guest changes in order behind the route check.
    private func afterRouteCheck(_ work: @escaping @Sendable () -> Void) {
        Self.routes.async { [queue] in queue.async(execute: work) }
    }

    func start(language: AppLanguage) {
        guard let playback = current else { return }
        afterRouteCheck { [self] in
            guard current === playback else { return }
            state.close()
            guard !playback.isSilent, checkOutput(playback), playback.outputID != AudioDeviceID(kAudioObjectUnknown)
            else { return }
            state.playback = playback
            let changed: @Sendable () -> Void = { [weak self] in self?.routeChanged(playback) }
            guard let speaker = openSpeaker(playback, changed) else { return }
            state.speaker = speaker
            guard !playback.isSilent else {
                state.close()
                return
            }
            let crowd = FfiCrowd(rate: speaker.rate)
            state.crowd = crowd
            state.blockFrames = max(1, UInt32((Double(speaker.rate) * Self.blockDuration).rounded()))
            state.loader = Task.detached(priority: .userInitiated) { [bundle] in
                for guest in GameSound.guests {
                    guard !Task.isCancelled else { return }
                    let samples = GameSound.loop(for: guest, language: language, in: bundle)
                    guard !Task.isCancelled, !samples.isEmpty else { continue }
                    crowd.lend(guest: guest, sound: samples, rate: GameSound.loopRate)
                }
            }
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(10))
            timer.setEventHandler { [weak self] in self?.fillQueue(playback) }
            state.timer = timer
            timer.resume()
        }
    }

    /// A route change ends this playback. Only Continue may open the next one.
    private func routeChanged(_ playback: GamePlayback) {
        playback.stop()
        guard retire(playback) else { return }
        Task { @MainActor in playback.onChange() }
    }

    @discardableResult
    private func retire(_ playback: GamePlayback) -> Bool {
        let removed = active.withLock { current in
            guard current === playback else { return false }
            current = nil
            return true
        }
        if removed {
            Self.routes.async { [watch] in
                if watch.playback === playback { watch.playback = nil }
            }
            queue.async { [state] in
                if state.playback === playback { state.close() }
            }
        }
        return removed
    }

    func stop() {
        guard let playback = current else { return }
        playback.stop()
        retire(playback)
    }

    func pause(after seconds: Double) {
        guard let playback = current else { return }
        playback.finish(after: seconds)
        let delay = Self.pauseDelayMilliseconds(for: seconds)
        queue.asyncAfter(deadline: .now() + .milliseconds(delay)) { [weak self] in
            self?.retire(playback)
        }
    }

    func setGuests(_ shares: [FfiGuestShare], seconds: Double) {
        guard let playback = current else { return }
        afterRouteCheck { [state] in
            guard state.playback === playback, !playback.isSilent else { return }
            state.crowd?.guests(shares: shares, seconds: seconds)
        }
    }

    func setVolume(_ volume: Double, seconds: Double) {
        guard let playback = current else { return }
        afterRouteCheck { [state] in
            guard state.playback === playback, !playback.isSilent else { return }
            let effective = Self.fadeSeconds(volume: volume, seconds: seconds, inFlight: playback.queued)
            state.crowd?.volume(volume: volume, seconds: effective)
        }
    }

    func currentPlayed() -> Double { current?.played ?? -120 }
    func loud(_ guest: FfiGuest) -> Double { current?.loud(guest) ?? 0 }

    private func fillQueue(_ playback: GamePlayback) {
        guard state.playback === playback, let crowd = state.crowd else { return }
        for _ in playback.queued..<Self.blocksAhead {
            guard !playback.isSilent else { return }
            let noise = crowd.next(count: state.blockFrames)
            var levels: [FfiGuest: Double] = [:]
            for guest in GameSound.guests {
                levels[guest] = Double(crowd.loud(guest: guest))
            }
            if !state.hasSounded, noise.samples.contains(where: { $0 != 0 }) {
                guard checkOutput(playback) else { return }
                state.hasSounded = true
            }
            playback.submit(noise.samples, played: noise.played, levels: levels)
        }
    }
}
