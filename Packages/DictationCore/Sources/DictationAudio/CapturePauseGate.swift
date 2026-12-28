#if canImport(Darwin)
import Darwin
#endif
import DictationCore
import Foundation

/// Keeps what is said during a pause out of a take.
///
/// The microphone stays open, so a resume loses no first word, but nothing it
/// hears between the two marks reaches the recording, the recognizer, or the
/// level meter. The first moment of a pause is written as silence: the words on
/// both sides must not run into one.
///
/// Pause and resume transitions are stamped on the input's monotonic host clock
/// (`mach_absolute_time` -> seconds) AND pushed as monotonic `CapturePauseStamp`
/// values to the active `CaptureRing` so crossing buffers are split cleanly
/// before joining and delayed worker delivery never leaks private speech or
/// drops earlier speech.
final class CapturePauseGate: @unchecked Sendable {
    private let lock = NSLock()
    let seamSamples: Int
    private var ledger: CapturePauseLedger
    private var stampSink: (@Sendable (UInt64) -> Void)?

    init(seamSamples: Int) {
        self.seamSamples = seamSamples
        self.ledger = CapturePauseLedger(seamSamples: seamSamples)
    }

    static func nowHostSeconds() -> Double {
        #if canImport(Darwin)
        LipMonotonicClock.hostTimeSeconds(for: mach_absolute_time())
        #else
        LipMonotonicClock.seconds()
        #endif
    }

    var committedSampleCount: Int {
        lock.withLock { ledger.committedSampleCount }
    }

    var isPaused: Bool {
        lock.withLock { ledger.isPaused }
    }

    var currentStamp: CapturePauseStamp {
        lock.withLock { ledger.currentStamp }
    }

    func reset() {
        lock.withLock {
            stampSink = nil
            ledger.reset()
        }
    }

    /// Connects the current take's `CaptureRing` to receive monotonic pause
    /// stamps and returns the current stamp to initialize it.
    @discardableResult
    func attachStampSink(_ sink: @escaping @Sendable (UInt64) -> Void) -> UInt64 {
        lock.withLock {
            stampSink = sink
            return ledger.currentStamp.rawValue
        }
    }

    func setPaused(_ value: Bool, atHostSeconds hostSeconds: Double? = nil) {
        let recordedHost = hostSeconds ?? Self.nowHostSeconds()
        let update: (UInt64, (@Sendable (UInt64) -> Void)?)? = lock.withLock {
            guard let stamp = ledger.setPaused(value, atHostSeconds: recordedHost) else { return nil }
            return (stamp.rawValue, stampSink)
        }
        if let (raw, sink) = update {
            sink?(raw)
        }
    }

    /// Splits a raw buffer against host-clock pause/resume boundaries before
    /// joining (falling back to capture-time stamp when no host time is present).
    func planSlices(
        frameCount: Int,
        sampleRate: Double,
        bufferStartHostSeconds: Double? = nil,
        at stamp: CapturePauseStamp? = nil
    ) -> [CapturePauseLedger.Slice] {
        lock.withLock {
            ledger.planSlices(
                frameCount: frameCount,
                sampleRate: sampleRate,
                bufferStartHostSeconds: bufferStartHostSeconds,
                at: stamp
            )
        }
    }

    /// For three microphones joined while the person speaks. Their sound is
    /// counted as it comes in, before it is joined. `nil` while the take runs; in
    /// a pause, how much of its first moment is still written as silence.
    func silence(upTo count: Int, at stamp: CapturePauseStamp? = nil) -> Int? {
        lock.withLock { ledger.silence(upTo: count, at: stamp) }
    }

    func commit(_ count: Int) {
        lock.withLock { ledger.commit(count) }
    }

    /// What of these samples belongs to the take.
    func admit(
        _ samples: [Float],
        sampleRate: Double = 16_000,
        bufferStartHostSeconds: Double? = nil,
        at stamp: CapturePauseStamp? = nil
    ) -> [Float] {
        lock.withLock {
            ledger.admit(
                samples,
                sampleRate: sampleRate,
                bufferStartHostSeconds: bufferStartHostSeconds,
                at: stamp
            )
        }
    }
}
