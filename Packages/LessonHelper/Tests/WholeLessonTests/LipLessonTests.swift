import Foundation
import MLX
import ORE
import Testing
import VoiceLessons

@testable import LessonNet

/// What a lesson on a tiny reader computes, and what the engine makes of it.
struct LipLessonTests {
    /// Runs `body` with a reader on the disk that both open.
    private func withReader(_ body: (LipPupil, OpaquePointer) throws -> Void) throws {
        let place = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: place) }
        try TinyReader.file.write(to: place)
        var error: UnsafePointer<CChar>?
        let model = try #require(ore_lips_model_open(place.path, &error), "\(error.map { String(cString: $0) } ?? "")")
        defer { ore_lips_model_close(model) }
        try body(LipPupil(SpeechModelFile(place), type: .float32, isPacked: false), model)
    }

    /// What the eyes gave for a made-up film.
    private func film(_ pictures: Int, _ dice: inout SplitMix) -> [Float] {
        (0..<pictures * TinyReader.width).map { _ in Float.random(in: -1...1, using: &dice) }
    }

    /// How unlikely the engine finds these pieces.
    private func price(_ session: OpaquePointer, _ film: [Float], _ pieces: [Int], of count: Int) -> Double {
        #expect(ore_lips_encode_rows(session, film, Int32(film.count / TinyReader.width), nil) == ORE_OK)
        let told = [2] + pieces.map(Int32.init), next = pieces + [2]
        var logs = [Float](repeating: 0, count: told.count * count)
        #expect(ore_lips_next_many(session, Int32(told.count), (0..<Int32(told.count)).map { $0 - 1 }, told, &logs, nil) == ORE_OK)
        return -next.enumerated().reduce(0) { $0 + Double(logs[$1.offset * count + $1.element]) } / Double(next.count)
    }

    @Test func aLessonIsLearnedAndTheEngineReadsWithItWhatTheLessonDid() throws {
        try withReader { pupil, model in
            var dice = SplitMix(seed: 3)
            #expect(pupil.width == TinyReader.width && pupil.layers.count == 2 && pupil.writer.count == 2)
            let films = (0..<4).map { film(60 + 9 * $0, &dice) }, texts = [["so", "it", "is"], ["me", "it's", "me"], ["it", "is", "so", "me"], ["is", "me", "so"]]
            for (film, text) in zip(films, texts) { #expect(pupil.learn(from: film, words: text)) }
            #expect(!pupil.learn(from: films[0], words: ["so", "zebra"]) && !pupil.learn(from: [], words: ["so"]) && !pupil.learn(from: [0], words: ["so"]))

            var recipe = LipRecipe(), done: [Double] = []
            (recipe.fewest, recipe.pictures, recipe.rate, recipe.unlikely) = (15, 150, 1e-2, 99)
            let part = try pupil.train(recipe) { done.append($0) }
            #expect(done.count == 15 && done == done.sorted() && done.last == 1)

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
            pupil.learn(from: film(50, &dice), words: TinyReader.words)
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
