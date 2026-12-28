import Foundation
import MLX
import ORE
import Testing
import VoiceLessons

@testable import LessonNet

/// A lesson on a tiny reader of made-up numbers, in the form of the real one, and what the engine makes of it.
struct LipLessonTests {
    static let width = 64, words = ["so", "it", "is", "me"]

    /// The file of a reader with two layers and a writer of two, 64 values wide.
    private static func reader() -> Data {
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
    }

    /// Runs `body` with a reader on the disk that both open.
    private func withReader(_ body: (LipPupil, OpaquePointer) throws -> Void) throws {
        let place = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: place) }
        try Self.reader().write(to: place)
        var error: UnsafePointer<CChar>?
        let model = try #require(ore_lips_model_open(place.path, &error), "\(error.map { String(cString: $0) } ?? "")")
        defer { ore_lips_model_close(model) }
        try body(LipPupil(SpeechModelFile(place), type: .float32, isPacked: false), model)
    }

    /// What the eyes gave for a made-up film.
    private func film(_ pictures: Int, _ dice: inout SplitMix) -> [Float] {
        (0..<pictures * Self.width).map { _ in Float.random(in: -1...1, using: &dice) }
    }

    /// How unlikely the engine finds these pieces.
    private func price(_ session: OpaquePointer, _ film: [Float], _ pieces: [Int], of count: Int) -> Double {
        #expect(ore_lips_encode_rows(session, film, Int32(film.count / Self.width), nil) == ORE_OK)
        let told = [2] + pieces.map(Int32.init), next = pieces + [2]
        var logs = [Float](repeating: 0, count: told.count * count)
        #expect(ore_lips_next_many(session, Int32(told.count), (0..<Int32(told.count)).map { $0 - 1 }, told, &logs, nil) == ORE_OK)
        return -next.enumerated().reduce(0) { $0 + Double(logs[$1.offset * count + $1.element]) } / Double(next.count)
    }

    @Test func aLessonIsLearnedAndTheEngineReadsWithItWhatTheLessonDid() throws {
        try withReader { pupil, model in
            var dice = SplitMix(seed: 3)
            #expect(pupil.width == Self.width && pupil.layers.count == 2 && pupil.writer.count == 2)
            let films = (0..<4).map { film(60 + 9 * $0, &dice) }, texts = [["so", "it", "is"], ["me", "it's", "me"], ["it", "is", "so", "me"], ["is", "me", "so"]]
            for (film, text) in zip(films, texts) { #expect(pupil.learn(from: film, words: text)) }
            #expect(!pupil.learn(from: films[0], words: ["so", "zebra"]) && !pupil.learn(from: [], words: ["so"]) && !pupil.learn(from: [0], words: ["so"]))

            var recipe = LipRecipe(), done: [Double] = []
            (recipe.fewest, recipe.pictures, recipe.rate, recipe.unlikely) = (40, 150, 3e-3, 99)
            let part = try pupil.train(recipe) { done.append($0) }
            #expect(done.count == 40 && done == done.sorted() && done.last == 1)

            let nothing = pupil.nothing(&dice), session = try #require(ore_lips_open(model, 2)), vocabulary = Int(ore_lips_model_vocab(model))
            defer { ore_lips_close(session) }
            var error: UnsafePointer<CChar>?
            let file = part.file(for: ore_lips_model_mark(model))
            let learned = file.withUnsafeBytes { ore_lips_learned_open_memory(model, $0.baseAddress, $0.count, &error) }
            try file.withUnsafeBytes { bytes in
                let learned = try #require(ore_lips_learned_open_memory(model, bytes.baseAddress, bytes.count, &error), "\(error.map { String(cString: $0) } ?? "")")
                defer { ore_lips_learned_close(learned) }
                var (before, after) = (0.0, 0.0)
                for (index, lesson) in pupil.lessons.enumerated() {
                    #expect(ore_lips_wear(session, nil) == ORE_OK)
                    let plain = price(session, films[index], lesson.pieces, of: vocabulary)
                    #expect(abs(plain - pupil.price(films[index], lesson.pieces, nothing)) < 1e-3)
                    #expect(ore_lips_wear(session, learned) == ORE_OK)
                    let worn = price(session, films[index], lesson.pieces, of: vocabulary)
                    #expect(abs(worn - pupil.price(films[index], lesson.pieces, part)) < 1e-3)
                    (before, after) = (before + plain, after + worn)
                }
                #expect(after < 0.7 * before)
                #expect(ore_lips_wear(session, nil) == ORE_OK)
            }
            ore_lips_learned_close(learned)
            // Another reader refuses it.
            let foreign = part.file(for: ore_lips_model_mark(model) ^ 1)
            #expect(foreign.withUnsafeBytes { ore_lips_learned_open_memory(model, $0.baseAddress, $0.count, nil) } == nil)
        }
    }

    /// The slope must say what a small move in its direction costs.
    @Test func theSlopeIsTheSlope() throws {
        try withReader { pupil, _ in
            var dice = SplitMix(seed: 8), recipe = LipRecipe()
            (recipe.holes, recipe.unlikely) = (false, 99)
            var part = pupil.nothing(&dice)
            // Away from zero, where the pairs give no slope to what goes in.
            part.numbers = part.numbers.map { $0 + MLXRandom.normal($0.shape, key: MLXRandom.key(dice.next())) * Float(0.05) }
            pupil.learn(from: film(50, &dice), words: Self.words)
            let lesson = pupil.lessons[0], slope = pupil.said(lesson, part, recipe, &dice).slope!
            func price(_ far: Float, _ which: Int) -> Double {
                var moved = part
                moved.numbers[which] = moved.numbers[which] + slope[which] * far
                let read = pupil.forward(lesson.film, moved, nil).read
                return Double(pupil.price(read, lesson.pieces, Array(moved.writer), nil, smooth: recipe.smooth).0.item(Float.self))
            }
            for which in part.numbers.indices {
                let steep = Double(square(slope[which]).sum().item(Float.self)), far = Float(0.02 / steep.squareRoot())
                let found = (price(far, which) - price(-far, which)) / Double(2 * far)
                #expect(abs(found / steep - 1) < 0.05, "number \(which): \(found) and \(steep)")
            }
        }
    }

    @Test func wordsBecomeTheLikeliestPieces() throws {
        try withReader { pupil, _ in
            // "▁it" is worse than "▁i" and "t" together, "▁itis" isn't known to the reader at all.
            #expect(pupil.spelling.numbers(of: ["so", "it", "me"]) == [5, 6, 7, 9])
            #expect(pupil.spelling.numbers(of: ["it's"]) == [6, 7, 12, 8])
            #expect(pupil.spelling.numbers(of: ["x"]) == nil && pupil.spelling.numbers(of: []) == [])
            #expect(pupil.pieces(of: ["so"]) == nil && pupil.pieces(of: [String](repeating: "it", count: 51)) == nil)
        }
    }

    @Test func theRateRisesAndFallsToNothing() {
        let recipe = LipRecipe(), rates = (0..<100).map { LipSteps.rate($0, of: 100, recipe) }
        #expect(abs(rates[0] - 3e-5) < 1e-9 && rates.max()! < 3e-4 && rates.max()! > 2.9e-4 && rates.last! < 1e-6)
        #expect(rates[..<9] == rates[..<9].sorted()[...] && rates[10...] == rates[10...].sorted(by: >)[...])
    }
}
