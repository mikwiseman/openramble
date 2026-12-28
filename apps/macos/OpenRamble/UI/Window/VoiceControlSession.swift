import DictationAudio
import Foundation
import Observation

/// One explicit press, one short command. Recognition only produces choices.
/// Leaving the sheet cancels the reader and closes the microphone independently.
@MainActor
@Observable
final class VoiceControlSession {
    enum Phase: Equatable {
        case ready, listening, recognizing, missed, stale
        case choices([VoiceCommand], HearsChoice)
        case changed(HearsChoice), already(HearsChoice)

        var canListen: Bool {
            switch self {
            case .listening, .recognizing, .changed: false
            default: true
            }
        }
    }

    private(set) var phase = Phase.ready
    private let permission: @Sendable () -> Bool
    private var input: VoiceControlInput?
    private var reader: Task<Void, Never>?

    init(permission: @escaping @Sendable () -> Bool) {
        self.permission = permission
    }

    func listen(
        to source: any MeetingAudioSource, hearing: HearsChoice,
        recognize: @escaping @MainActor ([Float]) async -> [VoiceCommand]
    ) {
        guard phase.canListen else { return }
        let take = VoiceControlInput(source)
        input = take
        phase = .listening
        reader = Task { [weak self, permission] in
            let samples = await take.listen(permission: permission)
            guard !Task.isCancelled else { return }
            self?.input = nil
            self?.phase = .recognizing
            let choices = samples.isEmpty ? [] : await recognize(samples)
            guard !Task.isCancelled else { return }
            self?.reader = nil
            self?.phase = choices.isEmpty ? .missed : .choices(choices, hearing)
        }
    }

    func finish() {
        guard phase == .listening else { return }
        input?.close()
    }

    func cancel() {
        reader?.cancel()
        reader = nil
        input?.close(discard: true)
        input = nil
        phase = .ready
    }

    /// Called by the button labelled with the proposed action. writeOnlyMe
    /// returns true when the person must first set up their voice.
    func choose(
        _ command: VoiceCommand, current: HearsChoice, write: (Bool) -> Bool
    ) -> WindowRequest? {
        guard case let .choices(options, before) = phase, options.contains(command) else { return nil }
        phase = .ready
        guard case let .hear(target) = command else { return command.request }
        guard before == current else { phase = .stale; return nil }
        guard target != current else { phase = .already(current); return nil }
        if write(target.isOnlyMe) { return .setting(.voice) }
        phase = .changed(target)
        return nil
    }

    func undo(current: HearsChoice, write: (Bool) -> Bool) -> WindowRequest? {
        guard case .changed(let applied) = phase else { return nil }
        guard applied == current else { phase = .stale; return nil }
        phase = .ready
        return write(!applied.isOnlyMe) ? .setting(.voice) : nil
    }
}

/// The driver is confined to this queue. The callback and Cancel share a
/// bounded buffer. The deadline works even when the panel is busy or the
/// device has delivered no blocks. No audio or recognized text is persisted.
private final class VoiceControlInput: @unchecked Sendable {
    private static let queue = DispatchQueue(label: "is.waiwai.dictation.voice-control")
    private static let seconds = 6
    private let source: any MeetingAudioSource
    private let lock = NSLock()
    private var samples: [Float] = []
    private var quiet = SilencePolicy()
    private let origin = ContinuousClock.now
    private var closed = false
    private let result = AsyncStream<[Float]>.makeStream(bufferingPolicy: .bufferingOldest(1))

    init(_ source: any MeetingAudioSource) {
        self.source = source
    }

    func listen(permission: @escaping @Sendable () -> Bool) async -> [Float] {
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + .seconds(Self.seconds)) {
            [weak self] in self?.close()
        }
        Self.queue.async { [self] in
            guard !lock.withLock({ closed }) else { return }
            // Permission may have changed since the sheet appeared. Ask on
            // the driver queue and recheck Cancel after the daemon replies.
            guard permission() else { close(discard: true); return }
            guard !lock.withLock({ closed }) else { return }
            do {
                try source.start(
                    onBlock: { [weak self] in self?.add($0.samples) },
                    onFailure: { [weak self] _ in self?.close(discard: true) }
                )
            } catch {
                close(discard: true)
            }
        }
        var next = result.stream.makeAsyncIterator()
        return await next.next() ?? []
    }

    private func add(_ block: [Float]) {
        let full = lock.withLock {
            guard !closed else { return false }
            let limit = Self.seconds * 16_000
            let added = block.prefix(limit - samples.count)
            samples.append(contentsOf: added)
            // Use the audio clock so a delayed driver callback is never silence.
            let peak = added.reduce(Float.zero) { max($0, abs($1)) }
            let time = origin.advanced(by: .milliseconds(samples.count / 16))
            return samples.count == limit || quiet.observe(peak: peak, at: time)
        }
        if full { close() }
    }

    func close(discard: Bool = false) {
        let audio: [Float]? = lock.withLock {
            guard !closed else { return nil }
            closed = true
            defer { samples = [] }
            return discard ? [] : samples
        }
        guard let audio else { return }
        Self.queue.async { [source, result] in
            source.stop()
            result.continuation.yield(audio)
            result.continuation.finish()
        }
    }
}
