/// How loud a recording is, as the server hears it (`core/ramble-audio/src/pauses.rs`):
/// the RMS of each 20 ms after a second-order Butterworth high-pass at 100 Hz, so
/// rumble, hum and the swell of pink noise do not count as loudness.
public struct LoudnessEnvelope: Sendable {
    /// Samples of 16 kHz audio in one frame.
    public static let frame = 320

    /// The whole frames so far.
    public private(set) var frames: [Float] = []
    private var sum: Float = 0
    private var count = 0
    private var x1: Float = 0, x2: Float = 0, y1: Float = 0, y2: Float = 0

    public init() {}

    public mutating func push(_ sample: Float) {
        let high: Float = 0.972_613_9 * (sample - 2 * x1 + x2) + 1.944_477_7 * y1 - 0.945_978 * y2
        x2 = x1
        x1 = sample
        y2 = y1
        y1 = high
        sum += high * high
        count += 1
        if count == Self.frame { close() }
    }

    private mutating func close() {
        frames.append((sum / Float(count)).squareRoot())
        sum = 0
        count = 0
    }

    /// The frames, the last one possibly shorter than 20 ms.
    public mutating func finish() -> [Float] {
        if count > 0 { close() }
        return frames
    }
}
