import Foundation
import MLX

/// The sizes of the model, from its `config.json`.
struct Shape: Decodable {
    struct Packing: Decodable {
        let groupSize, bits: Int
        enum CodingKeys: String, CodingKey { case groupSize = "group_size", bits }
    }

    let tones, rows, soundWidth, soundHeads, soundLayers: Int
    let words, context, textWidth, textHeads, textLayers: Int
    let quantization: Packing

    enum CodingKeys: String, CodingKey {
        case tones = "n_mels", rows = "n_audio_ctx", soundWidth = "n_audio_state"
        case soundHeads = "n_audio_head", soundLayers = "n_audio_layer"
        case words = "n_vocab", context = "n_text_ctx", textWidth = "n_text_state"
        case textHeads = "n_text_head", textLayers = "n_text_layer", quantization
    }

    /// Everything above the words except the 8 other marks and the 1,501 times is a language.
    var languages: Int { words - Vocabulary.count - 8 - 1501 }
}

/// The numbers of the model, by name.
struct ModelFile {
    let shape: Shape
    /// What the arithmetic is done in.
    let type: DType
    private let arrays: [String: MLXArray]
    private let opens: Bool

    /// - Parameter opens: unpacks the 8-bit tables first. It costs four times the memory,
    ///   but a processor multiplies packed numbers one by one, some forty times slower.
    init(folder: URL, type: DType, opens: Bool) throws {
        let config = try? FileHandle(forReadingFrom: folder.appendingPathComponent("config.json")).readToEnd()
        guard let config, let shape = try? JSONDecoder().decode(Shape.self, from: config),
            shape.languages == Marks.languages.count
        else { throw TeacherError.brokenModel("config.json") }
        let weights = folder.appendingPathComponent("weights.safetensors")
        guard let arrays = try? loadArrays(url: weights) else { throw TeacherError.brokenModel("weights.safetensors") }
        (self.shape, self.type, self.opens, self.arrays) = (shape, type, opens, arrays)
    }

    func array(_ name: String) throws -> MLXArray {
        guard let array = arrays[name] else { throw TeacherError.brokenModel(name) }
        let ready = array.dtype == .uint32 ? array : array.asType(type)
        // Read now, or the first dictation would wait for the disk.
        eval(ready)
        return ready
    }

    func linear(_ name: String, bias: Bool = true) throws -> Linear {
        let packing = shape.quantization
        let (weight, scales, biases) = try (array(name + ".weight"), array(name + ".scales"), array(name + ".biases"))
        let bias = bias ? try array(name + ".bias") : nil
        guard opens else {
            return Linear(weight: weight, scales: scales, biases: biases, bias: bias, packing: packing)
        }
        let open = dequantized(
            weight, scales: scales, biases: biases, groupSize: packing.groupSize, bits: packing.bits)
        eval(open)
        return Linear(weight: open, scales: nil, biases: nil, bias: bias, packing: packing)
    }

    func norm(_ name: String) throws -> Norm {
        try Norm(weight: array(name + ".weight"), bias: array(name + ".bias"))
    }
}
