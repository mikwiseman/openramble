import Foundation
import MLX
import Testing
import VoiceLessons

@testable import LessonNet

private let environment = ProcessInfo.processInfo.environment

struct ThinTests {
    @Test func aClipIsHeardSlowerAndFaster() {
        let sound = (0..<16001).map { Float($0) }
        #expect(ThinPupil.paced(sound, 1) == sound)
        let (slow, fast) = (ThinPupil.paced(sound, 0.9), ThinPupil.paced(sound, 1.1))
        #expect(slow.count == 17778 && fast.count == 14546)
        #expect(abs(slow[1000] - 900) < 1e-2 && abs(fast[1000] - 1100) < 1e-2)
    }

    @Test func someTonesAndMomentsAreGoneAndTheRestIsAsItWas() {
        var dice = SplitMix(seed: 1)
        let rows = [Float](repeating: 1, count: 128 * 301)
        for _ in 0..<50 {
            let out = ThinPupil.covered(rows, tones: 128, &dice), gone = out.filter { $0 == 0 }.count
            #expect(out.count == rows.count && gone + out.filter { $0 == 1 }.count == rows.count)
            #expect(gone <= 3 * 20 * 301 + 3 * 19 * 128)
        }
        // A clip of a word is shorter than 15 rows.
        #expect(ThinPupil.covered([Float](repeating: 1, count: 128 * 9), tones: 128, &dice).count == 128 * 9)
    }

    /// The same clip in Python: MODEL is Ramble's model file, CLIPS the folder of the WAV files, THIN what `thin.py reference` wrote.
    @Test(.enabled(if: ["MODEL", "CLIPS", "THIN"].allSatisfy { environment[$0] != nil })) func aLessonHasTheSameSlope() throws {
        let (numbers, about) = try loadArraysAndMetadata(url: URL(fileURLWithPath: environment["THIN"]!))
        let pupil = try ThinPupil(SpeechModelFile(URL(fileURLWithPath: environment["MODEL"]!)), type: .float32, isPacked: false)
        let sound = try samples(URL(fileURLWithPath: environment["CLIPS"]! + "/" + about["clip"]!))
        func apart(_ x: MLXArray, _ name: String) -> Float {
            let truth = numbers[name]!
            guard x.shape == truth.shape else { return .infinity }
            return (sqrt(square(x - truth).sum()) / sqrt(square(truth).sum())).item(Float.self)
        }
        #expect(try pupil.learn(from: sound, text: about["text"]!))
        for speed in 0..<3 {
            let rows = pupil.lessons[0].pictures[speed]
            #expect(apart(MLXArray(rows, [rows.count / 128, 128]), "picture.\(speed)") < 1e-5)
            let (price, slope) = pupil.said([.init(lesson: 0, speed: speed)], numbers["numbers"]!, key: numbers["key"]!)
            #expect(abs(price - Double(numbers["price.\(speed)"]!.item(Float.self))) < 1e-2)
            #expect(apart(slope, "slope.\(speed)") < 5e-3)
        }

        // Clips of unlike length together are the same as one after the other.
        #expect(try pupil.learn(from: Array(sound[..<40_000]), text: "Three words only"))
        let start = numbers["numbers"]!, (one, other) = (pupil.said([.init(lesson: 0)], start, key: nil), pupil.said([.init(lesson: 1)], start, key: nil))
        let both = pupil.said([.init(lesson: 0), .init(lesson: 1)], start, key: nil)
        #expect(abs(both.price - one.price - other.price) < 1e-2)
        #expect((sqrt(square(both.slope - one.slope - other.slope).sum()) / sqrt(square(both.slope).sum())).item(Float.self) < 1e-3)

        // A few steps make them cheaper, and so they are with the copy of the file.
        var recipe = Recipe.thin
        (recipe.passes, recipe.warm, recipe.rate) = (3, 1, 1e-3)
        let learned = try pupil.train(recipe), model = URL(fileURLWithPath: environment["MODEL"]!)
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("taught.gguf")
        defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
        try pupil.write(learned, from: model, to: copy)
        let (old, new) = (try SpeechModelFile(model), try SpeechModelFile(copy))
        let taught = try ThinPupil(new, type: .float32, isPacked: false), nothing = pupil.nothing(seed: 1)
        #expect(try taught.learn(from: sound, text: about["text"]!))
        let prices = [(pupil, nothing), (pupil, MLXArray(learned)), (taught, nothing)].map { $0.said([.init(lesson: 0)], $1, key: nil).price }
        print("one sentence costs", prices[0], "before,", prices[1], "after, and", prices[2], "from the written file")
        #expect(prices[1] < prices[0] && prices[2] < prices[0])

        // Each number of the copy is what both tables add up to, as near as its 8 bits allow.
        let blocks = pupil.net.blocks, all = MLXArray(learned)
        for (name, thin) in [
            ("enc.blocks.5.conv.pointwise1.weight", pupil.block.thin(all[(5 * pupil.block.count)..<(6 * pupil.block.count)], nil)[7]),
            ("joint.out.weight", pupil.judge.thin(all[(blocks * pupil.block.count)...], nil)[2]),
        ] {
            let (was, now) = (try old.values(name), try new.values(name)), width = thin.down.dim(1)
            let (down, up) = (thin.down.asArray(Float.self), thin.up.asArray(Float.self))
            for row in [0, 77, thin.up.dim(0) - 1] {
                let wanted = (0..<32).map { column in
                    (0..<Thin.rank).reduce(was[row * width + column]) { $0 + up[row * Thin.rank + $1] * down[$1 * width + column] }
                }
                let step = wanted.map(abs).max()! / 127
                for (x, y) in zip(wanted, now[(row * width)...]) { #expect(abs(x - y) < 0.55 * step) }
            }
        }
    }
}
