import Foundation
import MLX

/// Whisper itself: one half listens, the other writes.
struct WhisperNet {
    let shape: Shape
    private let encoder: Encoder
    private let decoder: Decoder

    init(_ file: ModelFile) throws {
        shape = file.shape
        encoder = try Encoder(file)
        decoder = try Decoder(file)
    }

    /// - Parameter picture: exactly 3,000 rows from `Mel`.
    func encode(_ picture: MLXArray) -> MLXArray {
        let sound = encoder(picture)
        eval(sound)
        return sound
    }

    func listen(to sound: MLXArray) -> Listener { Listener(decoder, sound: sound) }

    /// The place of the likeliest language in `Marks.languages`.
    func language(in sound: MLXArray, marks: Marks) throws -> Int {
        var listener = listen(to: sound)
        let scores = try listener.read([marks.start], scoresAt: [0])[0][marks.languages]
        return scores.firstIndex(of: scores.max()!)! - scores.startIndex
    }
}

private struct Encoder {
    struct Layer {
        let attention: Attention
        let attentionNorm, wordNorm: Norm
        let up, down: Linear

        init(_ file: ModelFile, _ name: String) throws {
            attention = try Attention(file, name + ".attn", heads: file.shape.soundHeads)
            attentionNorm = try file.norm(name + ".attn_ln")
            wordNorm = try file.norm(name + ".mlp_ln")
            up = try file.linear(name + ".mlp1")
            down = try file.linear(name + ".mlp2")
        }

        func callAsFunction(_ x: MLXArray) -> MLXArray {
            let quiet = attentionNorm(x)
            let heard = x + attention(quiet, in: attention.remember(quiet))
            return heard + down(gelu(up(wordNorm(heard))))
        }
    }

    let first, firstBias, second, secondBias, places: MLXArray
    let layers: [Layer]
    let norm: Norm
    let type: DType

    init(_ file: ModelFile) throws {
        first = try file.array("encoder.conv1.weight")
        firstBias = try file.array("encoder.conv1.bias")
        second = try file.array("encoder.conv2.weight")
        secondBias = try file.array("encoder.conv2.bias")
        layers = try (0..<file.shape.soundLayers).map { try Layer(file, "encoder.blocks.\($0)") }
        norm = try file.norm("encoder.ln_post")
        type = file.type
        places = Self.places(file.shape.rows, width: file.shape.soundWidth).asType(type)
    }

    /// Waves of many lengths that tell the model where in the sound a row is.
    static func places(_ rows: Int, width: Int) -> MLXArray {
        let half = width / 2, step = Float(-log(10000) / Double(half - 1))
        let speeds = exp(step * MLXArray(0..<half)), time = MLXArray(0..<rows)
        let turns = time.reshaped(-1, 1) * speeds.reshaped(1, -1)
        return concatenated([sin(turns), cos(turns)], axis: 1)
    }

    func callAsFunction(_ picture: MLXArray) -> MLXArray {
        var x = picture.asType(type).expandedDimensions(axis: 0)
        x = gelu(conv1d(x, first, padding: 1) + firstBias)
        x = gelu(conv1d(x, second, stride: 2, padding: 1) + secondBias) + places
        for layer in layers { x = layer(x) }
        return norm(x)
    }
}

fileprivate struct Decoder {
    struct Layer {
        let own, sound: Attention
        let ownNorm, soundNorm, wordNorm: Norm
        let up, down: Linear

        init(_ file: ModelFile, _ name: String) throws {
            own = try Attention(file, name + ".attn", heads: file.shape.textHeads)
            sound = try Attention(file, name + ".cross_attn", heads: file.shape.textHeads)
            ownNorm = try file.norm(name + ".attn_ln")
            soundNorm = try file.norm(name + ".cross_attn_ln")
            wordNorm = try file.norm(name + ".mlp_ln")
            up = try file.linear(name + ".mlp1")
            down = try file.linear(name + ".mlp2")
        }
    }

    let table: Linear
    let places: MLXArray
    let layers: [Layer]
    let norm: Norm

    init(_ file: ModelFile) throws {
        table = try file.linear("decoder.token_embedding", bias: false)
        places = try file.array("decoder.positional_embedding")
        layers = try (0..<file.shape.textLayers).map { try Layer(file, "decoder.blocks.\($0)") }
        norm = try file.norm("decoder.ln")
    }
}

/// The writing half in the middle of one text: it keeps what it has read, so each
/// new word costs one step. A copy goes on by itself.
struct Listener {
    private let decoder: Decoder
    private let sound: [Attention.Memory]
    private var own: [Attention.Memory] = []
    private var count = 0

    fileprivate init(_ decoder: Decoder, sound: MLXArray) {
        self.decoder = decoder
        self.sound = decoder.layers.map { $0.sound.remember(sound) }
    }

    /// Reads on, and says for each of these places how likely every token is to come next.
    mutating func read(_ tokens: [Int], scoresAt places: [Int]) throws -> [[Float]] {
        let here = decoder.places[count..<(count + tokens.count)]
        var x = (decoder.table.rows(MLXArray(tokens)) + here).expandedDimensions(axis: 0)
        // A word must not see the ones after it.
        let hidden = MLXArray.full([tokens.count, tokens.count], values: MLXArray(-Float.infinity))
        let mask = tokens.count > 1 ? triu(hidden, k: 1).asType(x.dtype) : nil
        for (index, layer) in decoder.layers.enumerated() {
            let quiet = layer.ownNorm(x), past = own.indices.contains(index) ? own[index] : nil
            let memory = layer.own.remember(quiet, after: past)
            if past == nil { own.append(memory) } else { own[index] = memory }
            x = x + layer.own(quiet, in: memory, mask: mask)
            x = x + layer.sound(layer.soundNorm(x), in: sound[index])
            x = x + layer.down(gelu(layer.up(layer.wordNorm(x))))
        }
        count += tokens.count
        let scores = decoder.table(decoder.norm(x)[0][MLXArray(places)]).asType(.float32).asArray(Float.self)
        let width = scores.count / places.count
        guard width > Vocabulary.count else { throw TeacherError.brokenModel("weights.safetensors") }
        return places.indices.map { Array(scores[($0 * width)..<(($0 + 1) * width)]) }
    }
}
