import Foundation
import MLX
import Testing
import VoiceLessons

@testable import LessonNet

private let environment = ProcessInfo.processInfo.environment

/// The same lesson of the lips in PyTorch, on real films and the real reader.
///
/// LIPS is the lip reader's file, LIPS_REFERENCE what research/lip-lessons-2026-12/reference.py wrote.
@Suite(.enabled(if: environment["LIPS"] != nil && environment["LIPS_REFERENCE"] != nil), .serialized)
struct LipReferenceTests {
    private struct Says: Decodable {
        let words: [[String]]
        let pieces: [[Int]]
        let prices, plain: [Double]
    }

    private func apart(_ x: MLXArray, _ truth: MLXArray) -> Float {
        guard x.shape == truth.shape else { return .infinity }
        return (sqrt(square(x.asType(.float32) - truth).sum()) / (sqrt(square(truth).sum()) + Float(1e-20))).item(Float.self)
    }

    @Test func readsLearnsAndStepsTheSame() throws {
        let (numbers, about) = try loadArraysAndMetadata(url: URL(fileURLWithPath: environment["LIPS_REFERENCE"]!))
        let says = try JSONDecoder().decode(Says.self, from: Data(about["says"]!.utf8))
        let pupil = try LipPupil(SpeechModelFile(URL(fileURLWithPath: environment["LIPS"]!)), type: .float32, isPacked: false)
        let count = LipPart.ofLayer * pupil.layers.count + LipPart.ofWriter * pupil.writer.count
        #expect(pupil.layers.count == 18 && count == 18 * 26 + 6 * 2 && numbers.keys.filter { $0.hasPrefix("part.") }.count == count)
        func all(_ name: String) -> [MLXArray] { (0..<count).map { numbers["\(name).\($0)"]! } }

        var dice = SplitMix(seed: 1), recipe = LipRecipe()
        recipe.holes = false
        let empty = pupil.nothing(&dice)
        #expect(empty.numbers.map(\.shape) == all("part").map(\.shape))
        #expect(empty.numbers.reduce(0) { $0 + $1.size } == 4_764_672)
        var part = LipPart(numbers: all("part"), layers: 18), steps = LipSteps(recipe, count: 20, like: part.numbers)
        for index in says.words.indices {
            let film = numbers["film.\(index)"]!
            #expect(pupil.pieces(of: says.words[index]) == says.pieces[index])
            #expect(pupil.learn(from: film.asArray(Float.self), words: says.words[index]))
            let read = pupil.forward(film, part, nil).read
            #expect(apart(read, numbers["read.\(index)"]!) < 1e-4)
            let price = pupil.price(read, says.pieces[index], Array(part.writer), nil, smooth: 0.1).0.item(Float.self)
            #expect(abs(Double(price) - says.prices[index]) < 1e-4)
            let (plain, slope) = pupil.said(pupil.lessons[index], part, recipe, &dice)
            #expect(abs(plain - says.plain[index]) < 1e-4)
            let truth = all("slope.\(index)"), far = zip(slope!, truth).map { apart($0, $1) }
            print("film \(index): price \(plain), the slopes are apart by at most", far.max()!)
            #expect(far.max()! < 2e-3)
            #expect(steps(&part.numbers, slope!))
        }
        // How far the steps have moved every number, not only the numbers.
        let moved = zip(zip(part.numbers, all("after")), all("part")).map { apart($0.0 - $0.1.asType(.float32) + ($0.1 - $1), $0.1 - $1) }
        print("the steps are apart by at most", moved.max()!)
        #expect(moved.max()! < 0.05)

        // Tables as the file has them, which a graphics processor multiplies with, give the same.
        let packed = try LipPupil(SpeechModelFile(URL(fileURLWithPath: environment["LIPS"]!)), type: .float32, isPacked: true)
        #expect(apart(packed.layers[17](numbers["read.0"]!, part.layer(17), nil), pupil.layers[17](numbers["read.0"]!, part.layer(17), nil)) < 1e-5)
    }
}
