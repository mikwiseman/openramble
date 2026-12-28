import Foundation
import MLX

/// Sound as Whisper sees it: a picture with 100 rows a second, and in each row how
/// loud every tone is.
enum Mel {
    /// Samples from one row to the next.
    static let hop = 160
    /// Rows the model takes at once: 30 seconds.
    static let window = 3000
    /// Samples that make one row.
    private static let width = 400

    /// The rows of the sound, and 30 seconds of silence after it.
    static func picture(_ samples: [Float], tones: Int) -> MLXArray {
        var sound = samples + [Float](repeating: 0, count: window * hop)
        // Mirrored at both ends, so the first row has a middle too. The end is all zeros.
        sound = sound[1...(width / 2)].reversed() + sound + [Float](repeating: 0, count: width / 2)
        let rows = (sound.count - width) / hop
        let cut = asStrided(MLXArray(sound), [rows, width], strides: [hop, 1])
        let loudness = square(abs(rfft(cut * MLXArray(fade))))
        let table = MLXArray(filters(tones: tones), [tones, width / 2 + 1])
        let logs = log10(maximum(matmul(loudness, table.transposed()), Float(1e-10)))
        return (maximum(logs, logs.max() - Float(8)) + Float(4)) / Float(4)
    }

    /// Every row fades in and out (Hann).
    private static var fade: [Float] {
        (0..<width).map { Float(0.5 + 0.5 * cos(.pi * Double(2 * $0 - width) / Double(width))) }
    }

    /// How much each of the 201 frequencies counts for each tone: triangles that
    /// overlap by half, evenly spaced to the ear (Slaney's scale). In the order of
    /// librosa's arithmetic, which gives mlx-whisper's stored table to the last bit.
    static func filters(tones: Int) -> [Float] {
        let step = log(6.4) / 27, linear = 200.0 / 3
        let top = 15 + log(8) / step
        let edges = (0..<(tones + 2)).map { index -> Double in
            let mel = index == tones + 1 ? top : Double(index) * (top / Double(tones + 1))
            return mel >= 15 ? 1000 * exp(step * (mel - 15)) : linear * mel
        }
        return (0..<tones).flatMap { tone -> [Float] in
            let (low, middle, high) = (edges[tone], edges[tone + 1], edges[tone + 2])
            return (0...(width / 2)).map { index in
                let frequency = Double(index) * 40
                let height = min((frequency - low) / (middle - low), (high - frequency) / (high - middle))
                return Float(Double(Float(max(0, height))) * (2 / (high - low)))
            }
        }
    }
}
