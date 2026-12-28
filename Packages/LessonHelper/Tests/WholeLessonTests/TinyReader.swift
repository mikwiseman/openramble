import Foundation
import VoiceLessons

@testable import LessonNet

/// A lip reader of made-up numbers in the form of the real one: two layers and a writer of two, 64 values wide.
enum TinyReader {
    static let width = 64, words = ["so", "it", "is", "me"]

    static let file: Data = {
        var dice = SplitMix(seed: 5), tables: [NumbersFile.Table] = []
        func put(_ name: String, _ sizes: [Int], _ spread: Double, _ level: Float = 0) {
            tables.append(.init(name, sizes, (0..<sizes.reduce(1, *)).map { _ in level + Float(spread * Double.random(in: -1.7...1.7, using: &dice)) }))
        }
        func table(_ name: String, _ into: Int, _ out: Int, bias: Bool = true) {
            put(name + ".weight", [into, out], 0.7 / Double(into).squareRoot())
            if bias { put(name + ".bias", [out], 0.05) }
        }
        func norm(_ name: String, _ width: Int, bias: Bool = true) {
            put(name + ".weight", [width], 0.1, 1)
            if bias { put(name + ".bias", [width], 0.05) }
        }
        let sizes = [32, 32, 32, width], reach = [7, 7, 5, 3]
        for eye in ["face.", "lip."] {
            put(eye + "stem.weight", [80, sizes[0]], 0.1)
            norm(eye + "stem_norm", sizes[0])
            for stage in 0..<4 {
                if stage > 0 {
                    norm(eye + "down.\(stage).norm", sizes[stage - 1])
                    table(eye + "down.\(stage).conv", 4 * sizes[stage - 1], sizes[stage])
                }
                for block in 0..<2 {
                    let place = eye + "stages.\(stage).\(block).", size = sizes[stage]
                    put(place + "dwconv.weight", [size, reach[stage] * reach[stage]], 0.15)
                    put(place + "dwconv.bias", [size], 0.05)
                    norm(place + "norm", size)
                    put(place + "gamma", [size], 0.1, 0.2)
                    table(place + "pwconv1", size, 4 * size)
                    table(place + "pwconv2", 4 * size, size)
                }
            }
            norm(eye + "norm", width)
            table(eye + "proj", width, width)
        }
        norm("layer_norm", 3 * width)
        table("post_extract_proj", 3 * width, width)
        for index in 0..<2 {
            let place = "enc.\(index)."
            for name in LipLayer.norms { norm(place + name, width, bias: false) }
            put(place + "conv.net.4.conv.weight", [width, 5], 0.2)
            put(place + "conv.net.4.conv.bias", [width], 0.05)
            table(place + "conv.net.1", width, 2 * width)
            table(place + "conv.net.8", width, width)
            table(place + "self_attn.q_proj", width, width)
            table(place + "self_attn.k_proj", width, width / 2)
            table(place + "self_attn.v_proj", width, width / 2)
            table(place + "self_attn.o_proj", width, width, bias: false)
            for half in ["mlp1.", "mlp2."] {
                table(place + half + "gate_proj", width, 2 * width, bias: false)
                table(place + half + "up_proj", width, 2 * width, bias: false)
                table(place + half + "down_proj", 2 * width, width, bias: false)
            }
        }
        for index in 0..<2 {
            let place = "dec.\(index)."
            for look in ["self_attn", "encoder_attn"] {
                for name in ["q_proj", "k_proj", "v_proj", "out_proj"] { table(place + look + "." + name, width, width) }
                norm(place + look + "_layer_norm", width)
            }
            table(place + "fc1", width, 2 * width)
            table(place + "fc2", 2 * width, width)
            norm(place + "final_layer_norm", width)
        }
        norm("dec.layer_norm", width)
        let known = ["<s>", "<pad>", "</s>", "<unk>", "\u{2581}", "\u{2581}so", "\u{2581}i", "t", "s", "\u{2581}me", "m", "e", "'", "\u{2581}s", "o", "\u{2581}it"]
        put("dec.embed_tokens.weight", [width, known.count], 0.4)
        let pieces = Array(known[4...]) + ["\u{2581}itis"]
        return NumbersFile.data(kind: "flare-lips", settings: [
            ("flare.head_dim", .number(32)), ("flare.dec_heads", .number(2)), ("flare.dict.pieces", .texts(known)),
            ("flare.spm.pieces", .texts(["<unk>"] + pieces)), ("flare.spm.scores", .floats([0] + pieces.indices.map { -1 - Float($0) / 4 })),
            ("flare.spm.types", .numbers([2] + pieces.map { _ in 1 })),
        ], tables: tables)
    }()
}
