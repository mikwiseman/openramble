import DictationCore
import Foundation

/// Thread-safe 400 ms pre-roll ring-buffer coordinator at 16 kHz (6,400 samples)
/// so the opening consonant of a dictation take is never clipped when capture starts.
public final class PreRollAudioCoordinator: @unchecked Sendable {
    private let lock = NSLock()
    private let ringBuffer: PreRollRingBuffer
    private var enabled: Bool

    public init(
        duration: TimeInterval = PreRollRingBuffer.defaultDurationSeconds,
        sampleRate: Int = PreRollRingBuffer.defaultSampleRate,
        isEnabled: Bool = true
    ) {
        self.ringBuffer = PreRollRingBuffer(duration: duration, sampleRate: sampleRate)
        self.enabled = isEnabled
    }

    public var isEnabled: Bool {
        get { lock.withLock { enabled } }
        set {
            lock.withLock {
                enabled = newValue
                if !newValue { ringBuffer.clear() }
            }
        }
    }

    public var capacity: Int { ringBuffer.capacity }
    public var bufferedSampleCount: Int { ringBuffer.count }

    /// Appends incoming 16 kHz mono PCM samples into the pre-roll ring when enabled.
    public func ingest(_ samples: [Float]) {
        guard isEnabled, !samples.isEmpty else { return }
        ringBuffer.append(samples)
    }

    /// Prepends any buffered pre-roll samples ahead of the take's captured PCM and clears the ring.
    public func prependToTake(_ samples: [Float]) -> [Float] {
        guard isEnabled else {
            ringBuffer.clear()
            return samples
        }
        return ringBuffer.prepend(to: samples, consume: true)
    }

    public func clear() {
        ringBuffer.clear()
    }
}
