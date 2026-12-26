import Foundation
import VoiceLessons

/// Sound as Ramble's model sees it: a picture with 100 rows a second, and in
/// each row how loud every one of 128 tones is. The arithmetic of
/// engine/src/ore_mel.c, in double precision as there.
struct SoundPicture {
    /// Samples from one row to the next.
    let hop: Int
    let tones: Int
    private let size: Int
    private let sharpening: Double
    private let fade: [Double]
    /// For each tone the first frequency that counts for it, and how much that one and the next ones count.
    private let filters: [(first: Int, weights: [Double])]
    private let turns: [(cos: Double, sin: Double)]

    init(_ file: SpeechModelFile) throws {
        let setting = { try file.number("stt.frontend." + $0) }
        let rate = try setting("sample_rate"), long = Int(try setting("win_length"))
        let (size, tones) = (Int(try setting("n_fft")), Int(try setting("num_mels")))
        let (low, high) = (try setting("f_min"), try setting("f_max"))
        guard size == 512, long <= size, tones > 0 else { throw LessonError.broken("model-setting") }
        (self.size, self.tones) = (size, tones)
        hop = Int(try setting("hop_length"))
        sharpening = try setting("pre_emphasis")

        var fade = [Double](repeating: 0, count: size)
        for i in 0..<long { fade[(size - long) / 2 + i] = 0.5 - 0.5 * cos(2 * .pi * Double(i) / Double(long - 1)) }
        self.fade = fade
        turns = (0..<size / 2).map { (cos(2 * .pi * Double($0) / Double(size)), -sin(2 * .pi * Double($0) / Double(size))) }

        // Triangles that overlap by half, evenly spaced to the ear and equal in area (Slaney).
        let linear = 200.0 / 3, step = log(6.4) / 27, edge = 1000 / linear
        let mel = { (hz: Double) in hz < 1000 ? hz / linear : edge + log(hz / 1000) / step }
        let ends = (0..<tones + 2).map { index -> Double in
            let mel = mel(low) + (mel(high) - mel(low)) * Double(index) / Double(tones + 1)
            return mel < edge ? mel * linear : 1000 * exp(step * (mel - edge))
        }
        filters = (0..<tones).map { tone in
            let (from, middle, to) = (ends[tone], ends[tone + 1], ends[tone + 2])
            let heights = (0...size / 2).map { index -> Double in
                let hz = Double(index) * rate / Double(size)
                return max(0, min((hz - from) / (middle - from), (to - hz) / (to - middle))) * 2 / (to - from)
            }
            guard let first = heights.firstIndex(where: { $0 > 0 }), let last = heights.lastIndex(where: { $0 > 0 })
            else { return (0, []) }
            return (first, Array(heights[first...last]))
        }
    }

    /// Rows one after the other, `tones` numbers each. One more than the sound fills, and that one is empty.
    func callAsFunction(_ sound: [Float]) -> [Float] {
        let rows = sound.count / hop + 1, real = rows - 1
        var logs = [Double](repeating: 0, count: rows * tones)
        var (re, im) = ([Double](repeating: 0, count: size), [Double](repeating: 0, count: size))
        var loudness = [Double](repeating: 0, count: size / 2 + 1)
        for row in 0..<real {
            for i in 0..<size {
                let at = row * hop + i - size / 2
                let now = sound.indices.contains(at) ? Double(sound[at]) : 0
                let before = at > 0 && at <= sound.count - 1 ? Double(sound[at - 1]) : 0
                re[i] = (now - sharpening * before) * fade[i]
                im[i] = 0
            }
            transform(&re, &im)
            for i in loudness.indices { loudness[i] = Double(Float(re[i] * re[i] + im[i] * im[i])) }
            for (tone, filter) in filters.enumerated() {
                var sum = 0.0
                for (i, weight) in filter.weights.enumerated() { sum += loudness[filter.first + i] * weight }
                logs[row * tones + tone] = Double(Float(log(sum + 0x1p-24)))
            }
        }
        // Every tone is brought to the same middle and spread.
        var out = [Float](repeating: 0, count: rows * tones)
        for tone in 0..<tones {
            let column = (0..<real).map { logs[$0 * tones + tone] }
            let middle = column.reduce(0, +) / Double(real)
            let spread = (column.reduce(0) { $0 + ($1 - middle) * ($1 - middle) } / Double(real - 1)).squareRoot() + 1e-5
            for row in 0..<real { out[row * tones + tone] = Float((column[row] - middle) / spread) }
        }
        return out
    }

    /// The Fourier transform, in place.
    private func transform(_ re: inout [Double], _ im: inout [Double]) {
        var other = 0
        for i in 1..<size {
            var bit = size >> 1
            while other & bit != 0 { other ^= bit; bit >>= 1 }
            other |= bit
            if i < other { re.swapAt(i, other); im.swapAt(i, other) }
        }
        var length = 2
        while length <= size {
            let half = length / 2, step = size / length
            for start in stride(from: 0, to: size, by: length) {
                for i in 0..<half {
                    let turn = turns[i * step], (a, b) = (start + i, start + i + half)
                    let (x, y) = (re[b] * turn.cos - im[b] * turn.sin, re[b] * turn.sin + im[b] * turn.cos)
                    (re[b], im[b]) = (re[a] - x, im[a] - y)
                    (re[a], im[a]) = (re[a] + x, im[a] + y)
                }
            }
            length *= 2
        }
    }
}
