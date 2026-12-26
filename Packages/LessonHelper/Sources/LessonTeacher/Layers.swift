import MLX

/// A table of numbers that everything is multiplied by, packed into 8 bits or open.
struct Linear {
    let weight: MLXArray
    let scales, biases, bias: MLXArray?
    let packing: Shape.Packing

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        let product = scales.map {
            quantizedMM(
                x, weight, scales: $0, biases: biases, transpose: true, groupSize: packing.groupSize,
                bits: packing.bits)
        } ?? matmul(x, weight.transposed())
        return bias.map { product + $0 } ?? product
    }

    /// The rows with these numbers: what each word means to the model.
    func rows(_ numbers: MLXArray) -> MLXArray {
        guard let scales else { return weight[numbers] }
        return dequantized(
            weight[numbers], scales: scales[numbers], biases: biases.map { $0[numbers] },
            groupSize: packing.groupSize, bits: packing.bits)
    }
}

/// Brings every row to the same loudness (layer norm).
struct Norm {
    let weight, bias: MLXArray

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        #if canImport(Metal)
        return MLXFast.layerNorm(x, weight: weight, bias: bias, eps: 1e-5)
        #else
        // What MLX does itself without a graphics chip.
        let wide = x.asType(.float32), centred = wide - wide.mean(axis: -1, keepDims: true)
        let spread = square(centred).mean(axis: -1, keepDims: true)
        return (centred * rsqrt(spread + Float(1e-5))).asType(x.dtype) * weight + bias
        #endif
    }
}

func gelu(_ x: MLXArray) -> MLXArray {
    x * (number(1, like: x) + erf(x / number(Float(2).squareRoot(), like: x))) / number(2, like: x)
}

/// A number as exact as `x`. MLX makes half floats of numbers by itself, but not on Intel.
func number(_ value: Float, like x: MLXArray) -> MLXArray { MLXArray(value).asType(x.dtype) }

/// Looks up, for every row, what matters to it in other rows.
struct Attention {
    /// Ready to be looked up in; a decoder keeps them from one word to the next.
    struct Memory {
        var keys, values: MLXArray
    }

    let query, key, value, out: Linear
    let heads: Int

    init(_ file: ModelFile, _ name: String, heads: Int) throws {
        query = try file.linear(name + ".query")
        key = try file.linear(name + ".key", bias: false)
        value = try file.linear(name + ".value")
        out = try file.linear(name + ".out")
        self.heads = heads
    }

    func remember(_ x: MLXArray, after past: Memory? = nil) -> Memory {
        let keys = split(key(x)).transposed(0, 2, 3, 1) * scale(x)
        let values = split(value(x)).transposed(0, 2, 1, 3)
        guard let past else { return Memory(keys: keys, values: values) }
        return Memory(
            keys: concatenated([past.keys, keys], axis: 3), values: concatenated([past.values, values], axis: 2))
    }

    /// Written out instead of MLX's ready-made attention, to round as mlx-whisper does.
    func callAsFunction(_ x: MLXArray, in memory: Memory, mask: MLXArray? = nil) -> MLXArray {
        let queries = split(query(x)).transposed(0, 2, 1, 3) * scale(x)
        var weights = matmul(queries, memory.keys)
        if let mask { weights = weights + mask }
        let found = matmul(softmax(weights, axis: -1, precise: true), memory.values)
        return out(found.transposed(0, 2, 1, 3).reshaped(x.shape))
    }

    private func split(_ x: MLXArray) -> MLXArray { x.reshaped(x.dim(0), x.dim(1), heads, -1) }

    /// Half of the usual division by the root of the width, on each side.
    private func scale(_ x: MLXArray) -> MLXArray {
        number(1 / Float(x.dim(2) / heads).squareRoot().squareRoot(), like: x)
    }
}
