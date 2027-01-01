import Foundation
import MLX
import VoiceLessons

/// Ramble's own speech model, read from the app's model file, with a way back:
/// a lesson can be sent through it from the words to the sound.
final class SpeechNet {
    /// Frames of 80 ms in the longest clip: 30 seconds.
    static let longest = 376

    let width: Int
    let blocks: Int
    /// The number that means "nothing new here".
    let blank: Int
    /// How many frames a step may take: 0, 1, 2, 3 or 4.
    let durations: Int
    let picture: SoundPicture
    let spelling: Spelling
    private let weights: Weights
    private let ways: [(weight: MLXArray, bias: MLXArray)]
    private let entry: Table, entryBias: MLXArray
    let judge: Judge
    private let memory: [(new: Table, old: Table, bias: MLXArray)]
    private let hidden: Int

    /// - Parameter type: of the encoder's blocks. Half floats need a graphics processor.
    init(_ file: SpeechModelFile, type: DType, isPacked: Bool) throws {
        func isSet(_ name: String) -> Bool { file.settings["stt.parakeet.encoder." + name] == .flag(true) }
        guard file.settings["stt.parakeet.encoder.length_masking"] == .text("kestrel"), !isSet("xscaling"), !isSet("use_bias"),
              case let .list(steps)? = file.settings["stt.parakeet.tdt.durations"],
              steps == (0..<steps.count).map({ .number(Double($0)) })
        else { throw LessonError.broken("model-kind") }
        durations = steps.count
        width = try file.integer("stt.parakeet.encoder.d_model")
        blocks = try file.integer("stt.parakeet.encoder.n_layers")
        blank = try file.integer("tokenizer.ggml.blank_token_id")
        hidden = try file.integer("stt.parakeet.predictor.hidden")
        picture = try SoundPicture(file)
        spelling = try Spelling(file)
        let weights = Weights(file, type: type, isPacked: isPacked)
        self.weights = weights
        ways = try [0, 2, 3, 5, 6].map {
            // Out, in, time, tone in the file; in goes last here.
            (try weights.array("enc.pre_encode.conv.\($0).weight").transposed(0, 2, 3, 1),
             try weights.array("enc.pre_encode.conv.\($0).bias"))
        }
        func pair(_ name: String) throws -> (Table, MLXArray) {
            (try weights.table(name + ".weight", type: .float32), try weights.array(name + ".bias"))
        }
        (entry, entryBias) = try pair("enc.pre_encode.out")
        judge = Judge(words: try pair("joint.pred"), sound: try pair("joint.enc"), scores: try pair("joint.out"), blank: blank)
        memory = try (0..<file.integer("stt.parakeet.predictor.n_layers")).map {
            (try weights.table("pred.lstm.\($0).Wx", type: .float32), try weights.table("pred.lstm.\($0).Wh", type: .float32),
             try weights.array("pred.lstm.\($0).bias"))
        }
    }

    func block(_ index: Int) throws -> Block { try Block(weights, index, longest: Self.longest) }

    /// What enters the first block, [frames, 1024]: three steps that halve the
    /// time, then the way to 1,024 values. Nil for a clip without sound, or one of more than 30 seconds.
    func front(_ samples: [Float]) -> MLXArray? { samples.count / picture.hop > 1 ? front(rows: picture(samples)) : nil }

    /// The same from the picture of a clip, whose last row is empty.
    func front(rows: [Float]) -> MLXArray? {
        let half = { (n: Int) in (n - 1) / 2 + 1 }
        let real = rows.count / picture.tones - 1
        let once = half(real), twice = half(once), frames = half(twice)
        guard frames <= Self.longest else { return nil }
        // Rows past the sound are zero at these places.
        func cut(_ x: MLXArray, _ rows: Int) -> MLXArray {
            x.dim(1) == rows ? x : x * (MLXArray(0..<x.dim(1)) .< rows).asType(.float32).reshaped(1, -1, 1, 1)
        }
        func pass(_ x: MLXArray, _ way: Int, groups: Int = 1) -> MLXArray {
            conv2d(x, ways[way].weight, stride: way % 2 == 0 && way > 0 ? 1 : 2, padding: way % 2 == 0 && way > 0 ? 0 : 1, groups: groups)
                + ways[way].bias
        }
        var x = MLXArray(rows, [1, rows.count / picture.tones, picture.tones, 1])
        x = cut(relu(pass(x, 0)), once)
        x = relu(pass(cut(pass(x, 1, groups: x.dim(3)), twice), 2))
        x = relu(pass(cut(pass(x, 3, groups: x.dim(3)), frames), 4))
        x = x[0, 0..<frames].swappedAxes(1, 2).reshaped(frames, -1)
        return entry(x) + entryBias
    }

    // MARK: The words

    /// The words' side of the network that decides, before the first piece and
    /// after each: [pieces + 1, 640]. None of it changes in a lesson.
    func past(_ pieces: [Int]) throws -> MLXArray {
        let out = judge.side(try read(pieces))
        eval(out)
        return out
    }

    /// What the network that remembers the words says before the first piece and after each, [pieces + 1, 640].
    func read(_ pieces: [Int]) throws -> MLXArray {
        var state = TextState(layers: memory.count, width: hidden)
        var rows = [read(MLXArray.zeros([1, hidden]), &state)]
        for (index, piece) in pieces.enumerated() {
            rows.append(read(try meaning(of: piece), &state))
            if index % 8 == 7 { eval(rows.last!, state.all) }
        }
        let out = concatenated(rows)
        eval(out)
        return out
    }

    struct TextState {
        var shown, kept: [MLXArray]
        var all: [MLXArray] { shown + kept }

        init(layers: Int, width: Int) {
            shown = (0..<layers).map { _ in MLXArray.zeros([1, width]) }
            kept = shown
        }
    }

    func meaning(of piece: Int) throws -> MLXArray {
        MLXArray(try weights.file.row(piece, of: "pred.embed.weight"), [1, hidden])
    }

    /// One step of the network that remembers the words so far (LSTM).
    func read(_ x: MLXArray, _ state: inout TextState) -> MLXArray {
        var x = x
        for (index, layer) in memory.enumerated() {
            let gates = split(layer.new(x) + layer.old(state.shown[index]) + layer.bias, parts: 4, axis: -1)
            state.kept[index] = sigmoid(gates[1]) * state.kept[index] + sigmoid(gates[0]) * tanh(gates[2])
            x = sigmoid(gates[3]) * tanh(state.kept[index])
            state.shown[index] = x
        }
        return x
    }

}

/// The network that decides: for a frame of sound and the words so far, which piece comes next and how far to go.
struct Judge {
    static let tables = ["joint.enc", "joint.pred", "joint.out"]

    var words, sound: (table: Table, bias: MLXArray)
    let scores: (table: Table, bias: MLXArray)
    let blank: Int
    /// A thin table beside the last one, and what stays of the values in each cell that enter it, [frames, pieces + 1, 640].
    private var thin: (table: Thin, stays: MLXArray?)?

    init(words: (Table, MLXArray), sound: (Table, MLXArray), scores: (Table, MLXArray), blank: Int) {
        (self.words, self.sound, self.scores, self.blank) = (words, sound, scores, blank)
    }

    /// The same with a thin table beside each of its own, in the order of `tables`.
    func taught(_ thin: [Thin], stays: MLXArray?) -> Judge {
        var it = self
        it.sound.table = .taught(sound.table, thin[0])
        it.words.table = .taught(words.table, thin[1])
        it.thin = (thin[2], stays)
        return it
    }

    /// The words' side, [pieces + 1, 640].
    func side(_ x: MLXArray) -> MLXArray { words.table(x) + words.bias }

    /// The sound's side, [frames, 640].
    func heard(_ encoded: MLXArray) -> MLXArray { sound.table(encoded.asType(.float32)) + sound.bias }

    /// How likely each piece is (the last one is blank), and each duration, for the frames and rows of some cells. Not yet logarithms of chances.
    func decide(_ heard: MLXArray, _ past: MLXArray, _ frames: MLXArray, _ rows: MLXArray) -> (pieces: MLXArray, durations: MLXArray) {
        let x = relu(heard[frames] + past[rows])
        var all = scores.table(x) + scores.bias
        if let thin { all = all + thin.table(x, stays: thin.stays.map { $0[frames, rows] }) }
        return (all[0..., 0...blank], all[0..., (blank + 1)...])
    }
}

private func relu(_ x: MLXArray) -> MLXArray { maximum(x, Float(0)) }

extension SpeechModelFile {
    /// One row of a table: the numbers that lie together in the file.
    func row(_ index: Int, of name: String) throws -> [Float] {
        guard let table = tables[name], table.sizes.count == 2, index < table.sizes[1] else { throw LessonError.broken("model-table") }
        return try values(name, from: index * table.sizes[0], count: table.sizes[0])
    }
}
