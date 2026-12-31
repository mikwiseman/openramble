import Foundation
import MLX
import VoiceLessons

/// A table of the model that values are multiplied by.
enum Table {
    /// As in the file: 8 bits a number, and a step for every 32 of them. A graphics processor reads it as it is.
    case packed(MLXArray, steps: MLXArray, lows: MLXArray)
    /// Opened to floats, because a common processor needs hours for the other. Already turned over.
    case open(MLXArray)
    /// Another one, with a thin one beside it that a lesson teaches.
    indirect case taught(Table, Thin)

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        switch self {
        case let .packed(weight, steps, lows):
            quantizedMM(x, weight, scales: steps, biases: lows, transpose: true, groupSize: 32, bits: 8)
        case let .open(weight):
            matmul(x, weight)
        case let .taught(table, thin):
            table(x) + thin(x).asType(x.dtype)
        }
    }
}

/// A thin table: what enters becomes 8 values, and those become what is added to what the whole table gives.
/// In whole floats, because it is little work and its slopes are small.
struct Thin {
    static let rank = 8
    /// The share of what enters that a lesson leaves out, other values every time.
    static let share: Float = 0.1

    /// [8, in] and [out, 8].
    let down, up: MLXArray
    /// What is left out: the same on the way there and on the way back. Nil outside of a lesson.
    var key: MLXArray?

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        callAsFunction(x, stays: key.map { MLXRandom.bernoulli(1 - Self.share, x.shape, key: $0) })
    }

    func callAsFunction(_ x: MLXArray, stays: MLXArray?) -> MLXArray {
        let x = x.asType(.float32), seen = stays.map { x * $0 / (1 - Self.share) } ?? x
        return matmul(matmul(seen, down.transposed()), up.transposed())
    }
}

/// Hands out the tables of the model file in the form they are computed with.
struct Weights {
    let file: SpeechModelFile
    /// Of the encoder's blocks. What stands before and after them always runs in whole floats.
    let type: DType
    let isPacked: Bool

    init(_ file: SpeechModelFile, type: DType, isPacked: Bool) {
        (self.file, self.type, self.isPacked) = (file, type, isPacked)
    }

    /// The numbers with the slowest size first, as MLX has them.
    func array(_ name: String) throws -> MLXArray {
        let values = try file.values(name)
        return MLXArray(values, file.tables[name]!.sizes.reversed())
    }

    func table(_ name: String, type: DType? = nil) throws -> Table {
        guard let table = file.tables[name] else { throw LessonError.broken("model-table") }
        // Sizes of 1 stand where the engine's code knows more dimensions; they say nothing.
        let sizes = table.sizes.filter { $0 > 1 }, type = type ?? self.type
        guard sizes.count == 2 else { throw LessonError.broken("model-table") }
        let (width, rows) = (sizes[0], sizes[1])
        guard isPacked, table.kind == SpeechModelFile.eightBits, width % 32 == 0 else {
            return .open(MLXArray(try file.values(name), [rows, width]).transposed().asType(type))
        }
        // MLX counts steps up from the lowest value, the file from zero: 128 steps lie between.
        let groups = table.count / 32, from = file.bytes.baseAddress! + table.place
        let numbers = [UInt32](unsafeUninitializedCapacity: table.count / 4) { out, count in
            for group in 0..<groups {
                for i in 0..<8 {
                    out[8 * group + i] = from.loadUnaligned(fromByteOffset: 34 * group + 2 + 4 * i, as: UInt32.self) ^ 0x8080_8080
                }
            }
            count = table.count / 4
        }
        let steps = (0..<groups).map {
            Half.float(UInt16(littleEndian: from.loadUnaligned(fromByteOffset: 34 * $0, as: UInt16.self)))
        }
        return .packed(
            MLXArray(numbers, [rows, width / 4]), steps: MLXArray(steps, [rows, width / 32]).asType(type),
            lows: MLXArray(steps.map { -128 * $0 }, [rows, width / 32]).asType(type))
    }
}

/// Brings every row to the same loudness (layer norm).
struct Norm {
    let weight, bias: MLXArray

    init(_ weights: Weights, _ name: String) throws {
        weight = try weights.array(name + ".weight").asType(weights.type)
        bias = try weights.array(name + ".bias").asType(weights.type)
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        #if canImport(Metal)
        return MLXFast.layerNorm(x, weight: weight, bias: bias, eps: 1e-5)
        #else
        // What MLX does itself without a graphics processor.
        let centred = x - x.mean(axis: -1, keepDims: true)
        return centred * rsqrt(square(centred).mean(axis: -1, keepDims: true) + Float(1e-5)) * weight + bias
        #endif
    }
}

/// x times how open it is (SiLU).
func swish(_ x: MLXArray) -> MLXArray { x * sigmoid(x) }
