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

/// One of the encoder's 32 blocks, computed as in engine/src/ore_encoder.c, one
/// clip at a time. What goes in and comes out is [frames, 1024]. Only one thing
/// differs: the engine rounds values to 8 bits before it multiplies them.
struct Block {
    private struct Forward {
        let norm: Norm
        let up, down: Table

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
    private let first, second: Forward
    private let attentionNorm, soundNorm, lastNorm: Norm
    private let query, key, value, out, up, down: Table
    /// How much each row looks for a value, and for a distance, whatever it says.
    private let valueWish, distanceWish: MLXArray
    /// What the attention knows of the distances from far ahead to far behind: [heads, distances, width].
    private let distances: MLXArray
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

    /// Waves of many lengths for each distance, from the farthest ahead to the farthest behind.
    private static func waves(longest: Int, width: Int) -> MLXArray {
        let distances = stride(from: longest - 1, to: -longest, by: -1)
        let speeds = stride(from: 0, to: width, by: 2).map { exp(-log(10000) / Double(width) * Double($0)) }
        let numbers = distances.flatMap { far in
            speeds.flatMap { [Float(sin(Double(far) * $0)), Float(cos(Double(far) * $0))] }
        }
        return MLXArray(numbers, [2 * longest - 1, width])
    }

    func callAsFunction(_ input: MLXArray, _ who: Listening?) -> MLXArray {
        var x = who.map { lock(input, $0) } ?? input
        x = x + first(x) * Float(0.5)
        x = x + attend(attentionNorm(x))
        x = x + blend(soundNorm(x))
        return lastNorm(x + second(x) * Float(0.5))
    }

    /// Each frame looks up what matters to it in all others.
    private func attend(_ x: MLXArray) -> MLXArray {
        let (frames, width) = (x.dim(0), x.dim(1))
        let parted = { (y: MLXArray) in y.reshaped(frames, heads, -1).swappedAxes(0, 1) }
        let (q, k, v) = (parted(query(x)), parted(key(x)), parted(value(x)))
        // This clip needs the distances frames - 1 ... -(frames - 1). Row i, column j then is the
        // distance frames - 1 - j; wanted is i - k for value k, and the padding moves it there.
        let middle = (distances.dim(1) + 1) / 2
        let around = distances[0..., (middle - frames)..<(middle + frames - 1)]
        var near = matmul(q + distanceWish, around.swappedAxes(1, 2))
        near = padded(near, widths: [0, 0, [1, 0]]).reshaped(heads, 2 * frames, frames)[0..., 1...]
            .reshaped(heads, frames, 2 * frames - 1)[0..., 0..., 0..<frames]
        let score = (matmul(q + valueWish, k.swappedAxes(1, 2)) + near) * (1 / Float(width / heads).squareRoot())
        return out(matmul(softmax(score, axis: -1, precise: true), v).swappedAxes(0, 1).reshaped(frames, width))
    }

    /// Each frame takes in the four before and the four after it.
    private func blend(_ x: MLXArray) -> MLXArray {
        let parts = split(up(x), parts: 2, axis: -1), frames = x.dim(0), count = taps.dim(0)
        let gated = padded(parts[0] * sigmoid(parts[1]), widths: [[count / 2, count / 2], 0])
        var sum = gated[0..<frames] * taps[0]
        for i in 1..<count { sum = sum + gated[i..<(i + frames)] * taps[i] }
        return down(swish(sum * scale + shift))
    }
}
