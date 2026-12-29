import Foundation
import MLX
import VoiceLessons

/// What a lesson of the lips learns, for one person: a scale and a shift after
/// every norm of the reader's layers and of its writer, and beside every matrix
/// of the layers a narrow pair that adds its own to it. No weight of the reader
/// changes, so the part is 19 MB, and off again without a trace.
///
/// Chosen on 28 December 2026 among nine ways: the norms alone or the pairs alone
/// brought half as much. See docs/lip-lessons.md.
public struct LipPart {
    static let rank = 8
    /// Of a layer: the scales of its norms, their shifts, then for each matrix what goes in and what comes out.
    static let ofLayer = 2 + 2 * LipLayer.tables.count
    /// Of a layer of the writer: the scales of its norms, and their shifts.
    static let ofWriter = 2

    var numbers: [MLXArray]
    let layers: Int

    func layer(_ index: Int) -> ArraySlice<MLXArray> { numbers[(Self.ofLayer * index)..<(Self.ofLayer * (index + 1))] }
    var writer: ArraySlice<MLXArray> { numbers[(Self.ofLayer * layers)...] }

    /// The file that `ore_lips_learned_open` reads.
    /// - Parameter reader: `ore_lips_model_mark` of the reader it was learned on.
    public func file(for reader: UInt64) -> Data {
        var tables: [NumbersFile.Table] = []
        func put(_ name: String, _ x: MLXArray) {
            tables.append(.init(name, x.shape.reversed(), x.asType(.float32).asArray(Float.self)))
        }
        func norms(_ place: String, _ names: [String], _ part: ArraySlice<MLXArray>) {
            for (row, name) in names.enumerated() {
                put(place + name + ".scale", part[part.startIndex][row])
                put(place + name + ".shift", part[part.startIndex + 1][row])
            }
        }
        for index in 0..<layers {
            let part = layer(index), place = "enc.\(index)."
            norms(place, LipLayer.norms, part)
            for (table, name) in LipLayer.tables.enumerated() {
                put(place + name + ".down", part[part.startIndex + 2 + 2 * table])
                put(place + name + ".up", part[part.startIndex + 3 + 2 * table])
            }
        }
        for index in 0..<(writer.count / Self.ofWriter) {
            norms("dec.\(index).", LipWriter.norms, writer[(writer.startIndex + Self.ofWriter * index)...])
        }
        return NumbersFile.data(
            kind: "flare-lips-learned", settings: [("flare.learned.reader", .text(Self.name(of: reader)))], tables: tables)
    }

    /// A reader's mark in 16 letters.
    public static func name(of reader: UInt64) -> String {
        let mark = String(reader, radix: 16)
        return String(repeating: "0", count: 16 - mark.count) + mark
    }
}

/// Leaves out a tenth of the values while it learns, others every time (dropout).
struct LipHoles {
    static let share: Float = 0.1
    let keys: [MLXArray]

    init(_ seed: UInt64, count: Int) { keys = MLXRandom.split(key: MLXRandom.key(seed), into: count) }

    func callAsFunction(_ x: MLXArray, _ place: Int) -> MLXArray {
        let stays = MLXRandom.bernoulli(1 - Self.share, x.shape, key: keys[place])
        return which(stays, x * (1 / (1 - Self.share)), Float(0))
    }
}

/// One of the reader's 18 layers (a Conformer), computed as in engine/src/ore_lips.c,
/// one film at a time. What goes in and comes out is [pictures, 768] in whole floats.
struct LipLayer {
    static let norms = ["input_layernorm1", "input_layernorm2", "input_layernorm3", "post_layernorm", "conv.net.0", "conv.net.6"]
    static let tables = [
        "mlp1.gate_proj", "mlp1.up_proj", "mlp1.down_proj", "mlp2.gate_proj", "mlp2.up_proj", "mlp2.down_proj",
        "self_attn.q_proj", "self_attn.k_proj", "self_attn.v_proj", "self_attn.o_proj", "conv.net.1", "conv.net.8",
    ]
    static let holes = 4

    private let weights: [MLXArray]
    private let tables: [(table: Table, bias: MLXArray?)]
    /// How much the pictures beside a picture count, [15, 768], and a shift.
    private let taps, tapShift: MLXArray
    /// The values of one head of the attention.
    private let head: Int
    private let type: DType
    /// What goes into each matrix, and what comes out.
    let sizes: [(into: Int, out: Int)]

    init(_ from: Weights, _ index: Int, head: Int) throws {
        let place = "enc.\(index)."
        sizes = Self.tables.map { from.file.tables[place + $0 + ".weight"]?.sizes ?? [0, 0] }.map { ($0[0], $0[1]) }
        weights = try Self.norms.map { try from.array(place + $0 + ".weight") }
        tables = try Self.tables.map { name in
            let bias = from.file.tables[place + name + ".bias"] == nil ? nil : try from.array(place + name + ".bias")
            return (try from.table(place + name + ".weight"), bias)
        }
        taps = try from.array(place + "conv.net.4.conv.weight")
        tapShift = try from.array(place + "conv.net.4.conv.bias")
        (self.head, type) = (head, from.type)
        eval(weights, tables.compactMap(\.bias), taps, tapShift)
    }

    func callAsFunction(_ input: MLXArray, _ part: ArraySlice<MLXArray>, _ holes: LipHoles?) -> MLXArray {
        let part = Array(part), drop = { (x: MLXArray, place: Int) in holes.map { $0(x, place) } ?? x }
        let norm = { (x: MLXArray, k: Int) in
            x * rsqrt(square(x).mean(axis: -1, keepDims: true) + Float(1e-6)) * weights[k] * (1 + part[0][k]) + part[1][k]
        }
        // Only here the numbers may be short ones.
        let times = { (x: MLXArray, k: Int) in
            let short = x.asType(type), (table, bias) = tables[k]
            let own = matmul(matmul(short, part[2 + 2 * k].transposed().asType(type)), part[3 + 2 * k].asType(type))
            let out = (table(short) + own).asType(.float32)
            return bias.map { out + $0 } ?? out
        }
        let forward = { (x: MLXArray, k: Int) in times(swish(times(x, k)) * times(x, k + 1), k + 2) }

        var x = input + drop(forward(norm(input, 0), 0), 0) * Float(0.5)
        x = x + drop(times(attend(norm(x, 1), times), 9), 1)
        x = x + drop(times(swish(norm(blend(times(norm(x, 4), 10)), 5)), 11), 2)
        return norm(x + drop(forward(norm(x, 2), 3), 3) * Float(0.5), 3)
    }

    /// Each picture looks up what matters to it in all others. Six heads share what is looked at.
    private func attend(_ x: MLXArray, _ times: (MLXArray, Int) -> MLXArray) -> MLXArray {
        let pictures = x.dim(0), parted = { (y: MLXArray) in y.reshaped(pictures, -1, head).swappedAxes(0, 1) }
        let q = turned(parted(times(x, 6)))
        var (k, v) = (turned(parted(times(x, 7))), parted(times(x, 8)))
        let share = q.dim(0) / k.dim(0)
        (k, v) = (repeated(k, count: share, axis: 0), repeated(v, count: share, axis: 0))
        let score = matmul(q, k.swappedAxes(1, 2)) * (1 / Float(head).squareRoot())
        return matmul(softmax(score, axis: -1, precise: true), v).swappedAxes(0, 1).reshaped(pictures, -1)
    }

    /// Tells the pictures' places apart by turning the first half of a head's values against the second (rotary places).
    private func turned(_ x: MLXArray) -> MLXArray {
        let half = head / 2
        let speeds = MLXArray((0..<half).map { Float(exp(-log(1e6) * 2 * Double($0) / Double(head))) })
        let angle = MLXArray((0..<x.dim(1)).map(Float.init)).expandedDimensions(axis: 1) * speeds
        let (c, s) = (cos(angle), sin(angle)), (u, v) = (x[.ellipsis, ..<half], x[.ellipsis, half...])
        return concatenated([u * c - v * s, v * c + u * s], axis: -1)
    }

    /// Each picture takes in the seven before and the seven after it.
    private func blend(_ x: MLXArray) -> MLXArray {
        let parts = split(x, parts: 2, axis: -1), pictures = x.dim(0), count = taps.dim(0)
        let gated = padded(parts[0] * sigmoid(parts[1]), widths: [[count / 2, count / 2], 0])
        var sum = gated[0..<pictures] * taps[0]
        for i in 1..<count { sum = sum + gated[i..<(i + pictures)] * taps[i] }
        return sum + tapShift
    }
}

/// The six layers that write: from the words so far and the film to how likely every piece is next.
struct LipWriter {
    static let norms = ["self_attn_layer_norm", "encoder_attn_layer_norm", "final_layer_norm"]
    /// Of each layer.
    static let holes = 3

    private struct Layer {
        /// q, k, v and out of the look at the words, then of the look at the film, then the two of the thinking step.
        let tables: [(table: Table, bias: MLXArray)]
        let norms: [(weight: MLXArray, bias: MLXArray)]
    }

    private let layers: [Layer]
    private let last: (weight: MLXArray, bias: MLXArray)
    /// What every piece means, [1000, 768].
    private let meanings: MLXArray
    private let heads: Int
    private let type: DType

    init(_ from: Weights, layers count: Int, heads: Int) throws {
        func pair(_ name: String) throws -> (MLXArray, MLXArray) { (try from.array(name + ".weight"), try from.array(name + ".bias")) }
        layers = try (0..<count).map { index in
            let place = "dec.\(index)."
            let names = ["self_attn", "encoder_attn"].flatMap { look in ["q_proj", "k_proj", "v_proj", "out_proj"].map { look + "." + $0 } } + ["fc1", "fc2"]
            return Layer(
                tables: try names.map { (try from.table(place + $0 + ".weight"), try from.array(place + $0 + ".bias")) },
                norms: try Self.norms.map { try pair(place + $0) })
        }
        last = try pair("dec.layer_norm")
        meanings = try from.array("dec.embed_tokens.weight")
        (self.heads, type) = (heads, from.type)
    }

    var count: Int { layers.count }

    /// - Parameter told: what stands before each piece, the start first.
    /// - Returns: a score for every piece at every place, [places, 1000].
    func callAsFunction(_ film: MLXArray, told: [Int], _ part: [MLXArray], _ holes: LipHoles?) -> MLXArray {
        let drop = { (x: MLXArray, place: Int) in holes.map { $0(x, place) } ?? x }
        let norm = { (x: MLXArray, by: (weight: MLXArray, bias: MLXArray)) in
            let centred = x - x.mean(axis: -1, keepDims: true)
            return centred * rsqrt(square(centred).mean(axis: -1, keepDims: true) + Float(1e-5)) * by.weight + by.bias
        }
        var x = meanings[MLXArray(told.map(Int32.init))] + places(told.count)
        let ahead = MLXArray.tri(told.count, dtype: .bool)
        for (index, layer) in layers.enumerated() {
            let (scale, shift) = (part[LipPart.ofWriter * index], part[LipPart.ofWriter * index + 1])
            let taught = { (x: MLXArray, k: Int) in norm(x, layer.norms[k]) * (1 + scale[k]) + shift[k] }
            let times = { (x: MLXArray, k: Int) in layer.tables[k].table(x.asType(type)).asType(.float32) + layer.tables[k].bias }
            let words = taught(x, 0)
            x = x + drop(look(words, words, 0, ahead, times), 3 * index)
            x = x + drop(look(taught(x, 1), film, 4, nil, times), 3 * index + 1)
            x = x + drop(times(maximum(times(taught(x, 2), 8), Float(0)), 9), 3 * index + 2)
        }
        return matmul(norm(x, last), meanings.transposed())
    }

    private func look(_ x: MLXArray, _ at: MLXArray, _ first: Int, _ mask: MLXArray?, _ times: (MLXArray, Int) -> MLXArray) -> MLXArray {
        let parted = { (y: MLXArray) in y.reshaped(y.dim(0), heads, -1).swappedAxes(0, 1) }
        let (q, k, v) = (parted(times(x, first)), parted(times(at, first + 1)), parted(times(at, first + 2)))
        var score = matmul(q, k.swappedAxes(1, 2)) * (1 / Float(q.dim(2)).squareRoot())
        if let mask { score = which(mask, score, -Float.infinity) }
        return times(matmul(softmax(score, axis: -1, precise: true), v).swappedAxes(0, 1).reshaped(x.dim(0), -1), first + 3)
    }

    /// Waves of many lengths that tell the places of a sentence apart. The first piece stands at place 2.
    private func places(_ count: Int) -> MLXArray {
        let half = meanings.dim(1) / 2, step = log(10000) / Double(half - 1)
        let speeds = (0..<half).map { exp(-step * Double($0)) }
        var numbers: [Float] = []
        for place in 2..<(count + 2) {
            let angles = speeds.map { Double(place) * $0 }
            numbers += angles.map { Float(sin($0)) } + angles.map { Float(cos($0)) }
        }
        return MLXArray(numbers, [count, 2 * half])
    }
}

/// The 1,000 pieces the lip reader writes words with (SentencePiece, unigram).
struct LipSpelling {
    static let start = 2, end = 2
    /// For each piece its number in the reader and how likely it is.
    private let pieces: [String: (number: Int, chance: Double)]
    private let longest: Int

    init(_ file: SpeechModelFile) throws {
        func list(_ name: String) throws -> [SpeechModelFile.Setting] {
            guard case let .list(list)? = file.settings[name] else { throw LessonError.broken("lips-words") }
            return list
        }
        func text(_ setting: SpeechModelFile.Setting) -> String { if case let .text(text) = setting { text } else { "" } }
        func number(_ setting: SpeechModelFile.Setting) -> Double { if case let .number(x) = setting { x } else { 0 } }
        let known = Dictionary(try list("flare.dict.pieces").enumerated().map { (text($1), $0) }, uniquingKeysWith: { first, _ in first })
        let (names, chances, kinds) = (try list("flare.spm.pieces"), try list("flare.spm.scores"), try list("flare.spm.types"))
        guard names.count == chances.count, names.count == kinds.count else { throw LessonError.broken("lips-words") }
        var pieces: [String: (Int, Double)] = [:]
        for index in names.indices where number(kinds[index]) == 1 {
            if let place = known[text(names[index])] { pieces[text(names[index])] = (place, number(chances[index])) }
        }
        self.pieces = pieces
        longest = pieces.keys.map(\.count).max() ?? 0
    }

    /// The likeliest way to write these words, or nil if the reader has no piece for a letter.
    func numbers(of words: [String]) -> [Int]? {
        var out: [Int] = []
        for word in words {
            let letters = Array("\u{2581}" + word)
            var best = [(chance: Double, from: Int, number: Int)?](repeating: nil, count: letters.count + 1)
            best[0] = (0, 0, 0)
            for end in 1...letters.count {
                for from in max(0, end - longest)..<end {
                    guard let before = best[from], let piece = pieces[String(letters[from..<end])] else { continue }
                    let chance = before.chance + piece.chance
                    if chance > best[end]?.chance ?? -.infinity { best[end] = (chance, from, piece.number) }
                }
            }
            var (at, reversed) = (letters.count, [Int]())
            while at > 0 {
                guard let step = best[at] else { return nil }
                reversed.append(step.number)
                at = step.from
            }
            out += reversed.reversed()
        }
        return out
    }
}
