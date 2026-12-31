import Foundation
import MLX
import VoiceLessons

/// Whom Voice Lock listens to in a clip.
struct Listening {
    /// 256 numbers that tell one voice from another.
    let voice: MLXArray
    /// For every 80 ms the 4 numbers of engine/include/ore_speaker.h: how much it sounds like that voice.
    let curve: MLXArray
}

/// One of the encoder's 32 blocks, computed as in engine/src/ore_encoder.c. What
/// goes in and comes out is [frames, 1024], or [clips, frames, 1024] for some
/// clips at once. Only one thing differs: the engine rounds values to 8 bits
/// before it multiplies them.
struct Block {
    private struct Forward {
        let norm: Norm
        var up, down: Table

        init(_ weights: Weights, _ place: String, _ name: String) throws {
            norm = try Norm(weights, place + "norm_" + name)
            up = try weights.table(place + name + ".linear1.weight")
            down = try weights.table(place + name + ".linear2.weight")
        }

        func callAsFunction(_ x: MLXArray) -> MLXArray { down(swish(up(norm(x)))) }
    }

    /// The scale and the shift that follow from the voice Voice Lock listens to.
    private struct Lock {
        let first, second: Table
        let firstBias, secondBias: MLXArray
        /// Only the first blocks also move with how much each moment sounds like that voice.
        let moment: (table: Table, bias: MLXArray)?

        init(_ weights: Weights, _ place: String) throws {
            first = try weights.table(place + "spk_film.w1")
            second = try weights.table(place + "spk_film.w2")
            firstBias = try weights.array(place + "spk_film.b1").asType(weights.type)
            secondBias = try weights.array(place + "spk_film.b2").asType(weights.type)
            moment = weights.file.tables[place + "spk_fddt.w"] == nil ? nil : (
                try weights.table(place + "spk_fddt.w"),
                try weights.array(place + "spk_fddt.b").asType(weights.type))
        }

        func callAsFunction(_ x: MLXArray, _ who: Listening) -> MLXArray {
            let voice = who.voice.asType(x.dtype).reshaped(1, -1)
            let parts = split(second(swish(first(voice) + firstBias)) + secondBias, parts: 2, axis: -1)
            var (scale, shift) = (tanh(parts[0]), parts[1])
            if let moment {
                let places = minimum(MLXArray(0..<x.dim(0)), MLXArray(who.curve.dim(0) - 1))
                let more = split(moment.table(who.curve.asType(x.dtype)[places]) + moment.bias, parts: 2, axis: -1)
                (scale, shift) = (scale + tanh(more[0]), shift + more[1])
            }
            return x * (1 + scale) + shift
        }
    }

    private let lock: Lock
    private var first, second: Forward
    private let attentionNorm, soundNorm, lastNorm: Norm
    private var query, key, value, out, up, down: Table
    /// How much each row looks for a value, and for a distance, whatever it says.
    private let valueWish, distanceWish: MLXArray
    /// What the attention knows of the distances from far ahead to far behind: [heads, distances, width].
    private var distances: MLXArray
    /// How much the frames beside a frame count, [9, 1024], then a scale and a shift.
    private let taps, scale, shift: MLXArray
    private let heads: Int

    init(_ weights: Weights, _ index: Int, longest: Int) throws {
        let place = "enc.blocks.\(index).", type = weights.type
        lock = try Lock(weights, "enc.layers.\(index).")
        first = try Forward(weights, place, "ff1")
        second = try Forward(weights, place, "ff2")
        attentionNorm = try Norm(weights, place + "norm_attn")
        soundNorm = try Norm(weights, place + "norm_conv")
        lastNorm = try Norm(weights, place + "norm_out")
        query = try weights.table(place + "attn.linear_q.weight")
        key = try weights.table(place + "attn.linear_k.weight")
        value = try weights.table(place + "attn.linear_v.weight")
        out = try weights.table(place + "attn.linear_out.weight")
        up = try weights.table(place + "conv.pointwise1.weight")
        down = try weights.table(place + "conv.pointwise2.weight")
        valueWish = try weights.array(place + "attn.pos_bias_u").expandedDimensions(axis: 1).asType(type)
        distanceWish = try weights.array(place + "attn.pos_bias_v").expandedDimensions(axis: 1).asType(type)
        heads = valueWish.dim(0)

        let far = Self.waves(longest: longest, width: try weights.file.integer("stt.parakeet.encoder.d_model"))
        distances = try weights.table(place + "attn.linear_pos.weight", type: .float32)(far)
            .reshaped(far.dim(0), heads, -1).swappedAxes(0, 1).asType(type)

        let depth = try weights.array(place + "conv.depthwise.weight")
        taps = depth.reshaped(depth.dim(0), -1).transposed().asType(type)
        let spread = sqrt(try weights.array(place + "conv.bn.running_var") + Float(1e-5))
        let scale = try weights.array(place + "conv.bn.weight") / spread
        shift = (try weights.array(place + "conv.bn.bias") - weights.array(place + "conv.bn.running_mean") * scale).asType(type)
        self.scale = scale.asType(type)
        eval(distances, taps, self.scale, shift)
    }

    /// The tables that a thin one can stand beside, in the order `taught` takes them.
    static let tables = [
        "ff1.linear1", "ff1.linear2", "attn.linear_q", "attn.linear_k", "attn.linear_v", "attn.linear_out", "attn.linear_pos",
        "conv.pointwise1", "conv.pointwise2", "ff2.linear1", "ff2.linear2",
    ]

    /// This block with a thin table beside each of its own, for a clip of so many frames.
    /// - Parameter waves: `waves(longest:width:)`.
    func taught(_ thin: [Thin], frames: Int, waves: MLXArray) -> Block {
        var it = self
        for (table, thin) in zip([\Block.first.up, \.first.down, \.query, \.key, \.value, \.out], thin) { it[keyPath: table] = .taught(it[keyPath: table], thin) }
        for (table, thin) in zip([\Block.up, \.down, \.second.up, \.second.down], thin[7...]) { it[keyPath: table] = .taught(it[keyPath: table], thin) }
        // The distances were looked up once for all clips. What the thin table adds is only needed for those of this one.
        let around = Self.around(waves.dim(0), frames)
        let more = thin[6](waves[around]).reshaped(around.count, heads, -1).swappedAxes(0, 1)
        it.distances = distances[0..., around] + more.asType(distances.dtype)
        return it
    }

    /// The places of the distances frames - 1 ... -(frames - 1) among `count` of them.
    private static func around(_ count: Int, _ frames: Int) -> Range<Int> {
        let middle = (count + 1) / 2
        return (middle - frames)..<(middle + frames - 1)
    }

    /// Waves of many lengths for each distance, from the farthest ahead to the farthest behind.
    static func waves(longest: Int, width: Int) -> MLXArray {
        let distances = stride(from: longest - 1, to: -longest, by: -1)
        let speeds = stride(from: 0, to: width, by: 2).map { exp(-log(10000) / Double(width) * Double($0)) }
        let numbers = distances.flatMap { far in
            speeds.flatMap { [Float(sin(Double(far) * $0)), Float(cos(Double(far) * $0))] }
        }
        return MLXArray(numbers, [2 * longest - 1, width])
    }

    /// - Parameter real: which frames of clips of unlike length hold sound, [clips, frames].
    func callAsFunction(_ input: MLXArray, _ who: Listening?, real: MLXArray? = nil) -> MLXArray {
        var x = who.map { lock(input, $0) } ?? input
        x = x + first(x) * Float(0.5)
        x = x + attend(attentionNorm(x), real)
        x = x + blend(soundNorm(x), real)
        return lastNorm(x + second(x) * Float(0.5))
    }

    /// Each frame looks up what matters to it in all others.
    private func attend(_ x: MLXArray, _ real: MLXArray?) -> MLXArray {
        let clips = Array(x.shape.dropLast(2)), (frames, width) = (x.dim(-2), x.dim(-1))
        let parted = { (y: MLXArray) in y.reshaped(clips + [frames, heads, -1]).swappedAxes(-3, -2) }
        let (q, k, v) = (parted(query(x)), parted(key(x)), parted(value(x)))
        // This clip needs the distances frames - 1 ... -(frames - 1). Row i, column j then is the
        // distance frames - 1 - j; wanted is i - k for value k, and the padding moves it there.
        let around = distances[0..., Self.around(distances.dim(1), frames)]
        var near = matmul(q + distanceWish, around.swappedAxes(1, 2))
        near = padded(near, widths: [IntOrPair](repeating: 0, count: near.ndim - 1) + [[1, 0]]).reshaped(clips + [heads, 2 * frames, frames])
        near = near[.ellipsis, 1..., 0...].reshaped(clips + [heads, frames, 2 * frames - 1])[.ellipsis, 0..<frames]
        var score = (matmul(q + valueWish, k.swappedAxes(-2, -1)) + near) * (1 / Float(width / heads).squareRoot())
        if let real { score = which(real.reshaped(clips + [1, 1, frames]), score, MLXArray(Float(-6e4)).asType(score.dtype)) }
        return out(matmul(softmax(score, axis: -1, precise: true), v).swappedAxes(-3, -2).reshaped(clips + [frames, width]))
    }

    /// Each frame takes in the four before and the four after it.
    private func blend(_ x: MLXArray, _ real: MLXArray?) -> MLXArray {
        let parts = split(up(x), parts: 2, axis: -1), frames = x.dim(-2), count = taps.dim(0)
        var gated = parts[0] * sigmoid(parts[1])
        if let real { gated = gated * real.expandedDimensions(axis: -1).asType(gated.dtype) }
        gated = padded(gated, widths: [IntOrPair](repeating: 0, count: x.ndim - 2) + [[count / 2, count / 2], 0])
        var sum = gated[.ellipsis, 0..<frames, 0...] * taps[0]
        for i in 1..<count { sum = sum + gated[.ellipsis, i..<(i + frames), 0...] * taps[i] }
        return down(swish(sum * scale + shift))
    }
}
