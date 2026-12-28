import DictationCore
import Foundation

/// Has the voices of a take looked at while the person speaks, so that only
/// its last seconds are left when the key comes up.
///
/// It follows the stretch since the last pause, as the recognizer reads it. The
/// speaker engine compares what it was given ahead with the sound it is asked
/// about, so a look finds the same with this and without it.
public final class VoiceAhead: TakeSoundFollowing, @unchecked Sendable {
    /// So much new sound is worth another look.
    static let step = 16_000

    private let work: @Sendable ([Float], _ goesOn: @escaping @Sendable () -> Bool) async -> Void
    private let done: @Sendable () async -> Void
    private let longest: Int
    private let lock = NSLock()
    private var stretch: [Float] = []
    private var stretchStart = 0
    private var committedEnd = 0
    private var toDrop = 0
    private var workedAt = 0
    private var isOver = false
    private var isWorking = false

    /// `work` looks at a sound that will grow and stops when told so; `done`
    /// forgets it.
    public init(
        longest: Int = 120 * 16_000,
        work: @escaping @Sendable ([Float], _ goesOn: @escaping @Sendable () -> Bool) async -> Void,
        done: @escaping @Sendable () async -> Void
    ) {
        self.longest = longest
        self.work = work
        self.done = done
    }

    /// With the engine that is asked afterwards.
    public convenience init(_ diarizer: CoreMLSpeakerDiarizer, modelDirectory: URL) {
        self.init(
            work: { samples, goesOn in
                await diarizer.workAhead(samples: samples, modelDirectory: modelDirectory, while: goesOn)
            },
            done: { await diarizer.forgetSoundAhead() }
        )
    }

    public func hear(_ samples: [Float]) {
        lock.withLock {
            guard !isOver else { return }
            stretch += samples
            drop()
        }
        lookIfGrown()
    }

    public func stretchEnded(_ count: Int) {
        stretchEnded(count, keepOverlap: 0)
    }

    public func stretchEnded(_ count: Int, keepOverlap: Int) {
        lock.withLock {
            guard count > 0 else { return }
            committedEnd += count
            let targetStart = max(0, committedEnd - max(0, keepOverlap))
            let desiredDrop = targetStart - (stretchStart + toDrop)
            if desiredDrop > 0 { toDrop += desiredDrop }
            drop()
        }
    }

    public func takeIsOver() {
        lock.withLock {
            isOver = true
            stretch = []
        }
    }

    public func forget() {
        takeIsOver()
        Task { [done] in await done() }
    }

    private var isGoingOn: Bool { lock.withLock { !isOver } }

    private func drop() {
        let count = min(toDrop, stretch.count)
        guard count > 0 else { return }
        stretch.removeFirst(count)
        stretchStart += count
        toDrop -= count
        workedAt = 0
    }

    private func lookIfGrown() {
        let sound: [Float]? = lock.withLock {
            guard !isOver, !isWorking, stretch.count - workedAt >= Self.step, stretch.count <= longest else { return nil }
            isWorking = true
            workedAt = stretch.count
            return stretch
        }
        guard let sound else { return }
        Task.detached(priority: .utility) { [weak self, work] in
            await work(sound) { [weak self] in self?.isGoingOn ?? false }
            guard let self else { return }
            lock.withLock { isWorking = false }
            lookIfGrown()
        }
    }
}
