import CoreAudio
import Foundation

/// The microphone of a lesson: it stays open for as long as the person reads.
///
/// A dictation that aims may end under it. The MacBook's microphone goes back to its one
/// channel then, and whoever listened has to open it again: that happens here, and the lesson
/// goes on. Only with the same microphone, because what is learned belongs to that one.
///
/// Opening it can wait for macOS, and the window mustn't stand still meanwhile, so nothing of
/// it happens on the thread of the caller.
public final class LessonMicrophone: @unchecked Sendable {
    /// Right after a change macOS may refuse once or twice.
    static let tries = 5

    private let source: any MeetingAudioSource
    /// The very same input supplies the lesson level, the profile key and the sound.
    public let inputDeviceID: AudioDeviceID?
    private let selectedInput: @Sendable () -> AudioDeviceID?
    private let pause: TimeInterval
    private let queue = DispatchQueue(label: "is.waiwai.dictation.lesson-microphone", qos: .userInteractive)
    private let lock = NSLock()
    private var isOver = false
    // On the queue only.
    private var turn = 0

    public convenience init(preferredInputDeviceID: AudioDeviceID?) {
        let selected: @Sendable () -> AudioDeviceID? = {
            preferredInputDeviceID ?? MicrophoneAudioSource.defaultInputDevice()
        }
        let input = selected()
        let source = MicrophoneAudioSource(
            preferredInputDeviceID: input, watchesDefaultForLesson: preferredInputDeviceID == nil
        )
        self.init(source, input: input, selectedInput: selected)
    }

    init(_ source: any MeetingAudioSource, input: AudioDeviceID?,
         selectedInput: @escaping @Sendable () -> AudioDeviceID?, pause: TimeInterval = 0.2) {
        (self.source, inputDeviceID, self.selectedInput, self.pause) = (source, input, selectedInput, pause)
    }

    private var hasSameInput: Bool { inputDeviceID != nil && selectedInput() == inputDeviceID }

    /// Returns once the microphone listens. One that was stopped meanwhile doesn't open.
    public func start(onBlock: @escaping @Sendable (MeetingAudioBlock) -> Void) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            queue.async { [self] in
                done.resume(with: Result { try open(onBlock) })
            }
        }
    }

    /// For good. No sound comes after it.
    public func stop() {
        lock.withLock { isOver = true }
        queue.async { [source] in source.stop() }
    }

    private var hasStopped: Bool { lock.withLock { isOver } }

    private func open(_ onBlock: @escaping @Sendable (MeetingAudioBlock) -> Void) throws {
        turn += 1
        guard hasSameInput else { throw MeetingSourceFailure.unavailable("microphone changed") }
        guard !hasStopped else { throw CancellationError() }
        try source.start(
            onBlock: { [weak self] block in
                if self?.hasStopped == false { onBlock(block) }
            },
            onFailure: { [weak self, queue, turn] failure in
                guard failure == .configurationChanged else { return }
                queue.async { [weak self] in self?.openAgain(onBlock, after: turn, tries: Self.tries) }
            }
        )
    }

    private func openAgain(_ onBlock: @escaping @Sendable (MeetingAudioBlock) -> Void, after old: Int, tries: Int) {
        // It may tell of one change twice.
        guard !hasStopped, old == turn, tries > 0 else { return }
        source.stop()
        do {
            try open(onBlock)
        } catch {
            let now = turn
            queue.asyncAfter(deadline: .now() + pause) { [weak self] in self?.openAgain(onBlock, after: now, tries: tries - 1) }
        }
    }
}
