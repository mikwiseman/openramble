import Foundation
import MLX
import Testing
import VoiceLessons

@testable import LessonNet

private let environment = ProcessInfo.processInfo.environment

/// The same lesson in Python, on real clips and the real model.
///
/// MODEL is Ramble's model file, CLIPS a folder with WAV files, REFERENCE what
/// research/voice-learning-2026-12/mlx/reference.py wrote about three of them.
@Suite(.enabled(if: environment["MODEL"] != nil && environment["CLIPS"] != nil && environment["REFERENCE"] != nil), .serialized)
struct ReferenceTests {
    private struct Says: Decodable {
        let clips, texts: [String]
        let first: Int
        let pieces: [[Int]]
        let prices: [Double]
    }

    private let says: Says
    private let numbers: [String: MLXArray]
    private let sounds: [[Float]]
    private let file: SpeechModelFile

    init() throws {
        let (numbers, about) = try loadArraysAndMetadata(url: URL(fileURLWithPath: environment["REFERENCE"]!))
        self.numbers = numbers
        says = try JSONDecoder().decode(Says.self, from: Data(about["says"]!.utf8))
        sounds = try says.clips.map { try samples(URL(fileURLWithPath: environment["CLIPS"]! + "/" + $0)) }
        file = try SpeechModelFile(URL(fileURLWithPath: environment["MODEL"]!))
    }

    private func apart(_ x: MLXArray, _ name: String) -> Float {
        let truth = numbers[name]!
        guard x.shape == truth.shape else { return .infinity }
        return (sqrt(square(x.asType(.float32) - truth).sum()) / sqrt(square(truth).sum())).item(Float.self)
    }

    private func who(_ index: Int) -> Listening { Listening(voice: numbers["voice.\(index)"]!, curve: numbers["curve.\(index)"]!) }

    @Test func hearsAndWritesTheSame() throws {
        let net = try SpeechNet(file, type: .float32, isPacked: false)
        var (free, locked): ([MLXArray], [MLXArray]) = ([], [])
        for (index, sound) in sounds.enumerated() {
            let rows = net.picture(sound)
            #expect(apart(MLXArray(rows, [rows.count / 128, 128]), "picture.\(index)") < 1e-6)
            free.append(net.front(sound)!)
            #expect(apart(free[index], "front.\(index)") < 1e-5)
        }
        locked = free
        for number in 0..<net.blocks {
            let block = try net.block(number)
            for index in sounds.indices {
                free[index] = block(free[index], nil)
                locked[index] = block(locked[index], who(index))
            }
            eval(free, locked)
        }
        for index in sounds.indices {
            #expect(apart(free[index], "encoded.\(index)") < 1e-3)
            #expect(apart(locked[index], "locked.\(index)") < 1e-3)
            #expect(try net.write(free[index]) == says.pieces[index])
            #expect(net.spelling.text(says.pieces[index]) == says.texts[index])
            #expect(apart(try net.past(says.pieces[index]), "past.\(index)") < 1e-5)
            #expect(net.spelling.text(net.spelling.numbers(of: says.texts[index])!) == says.texts[index])
        }
        #expect(net.spelling.numbers(of: "\u{6F22}") == nil)
        #expect(net.spelling.numbers(of: "  ") == [])
        // Voice 5.1 writes ё as the piece for what it doesn't know, and the engine makes the letter of it.
        #expect(net.spelling.numbers(of: "Всё ещё").map(net.spelling.text) == "Вс<unk> ещ<unk>")
        #expect(net.front([Float](repeating: 0, count: 31 * 16000)) == nil)
    }

    @Test func aLessonHasTheSameSlope() throws {
        let pupil = try Pupil(file, type: .float32, isPacked: false, from: says.first), start = numbers["numbers"]!
        var steps = Steps(Recipe(), like: pupil.nothing), now = pupil.nothing
        for (index, sound) in sounds.enumerated() {
            #expect(try pupil.learn(from: sound, text: says.texts[index]))
            let curve = numbers["curve.\(index)"]!.asArray(Float.self), voice = numbers["voice.\(index)"]!.asArray(Float.self)
            try pupil.keep(company: .init(sound: sound, lock: (voice, curve), isEmpty: true))
            let (price, slope) = pupil.said(index, start)
            #expect(abs(price - says.prices[index]) < 1e-2)
            #expect(apart(slope, "said.\(index)") < 5e-3)
            #expect(apart(pupil.moved(index, start, cost: 7), "moved.\(index)") < 5e-3)
            now = steps(now, slope)
        }
        // A step counts the smallest slopes as much as the largest, so it shows more of the rounding.
        #expect(apart(now, "steps") < 2e-2)
        // Tables as the file has them, which a graphics processor multiplies with, give the same.
        let weights = Weights(file, type: .float32, isPacked: true), open = Weights(file, type: .float32, isPacked: false)
        let x = pupil.lessons[0].entering, name = "enc.blocks.31.ff1.linear1.weight"
        let (packed, plain) = (try weights.table(name)(x), try open.table(name)(x))
        #expect((abs(packed - plain).max() / abs(plain).max()).item(Float.self) < 1e-5)
    }

    @Test func aFewStepsMakeTheLessonsCheaper() throws {
        let pupil = try Pupil(file, type: .float32, isPacked: false, from: says.first)
        for (sound, text) in zip(sounds, says.texts) {
            try pupil.learn(from: sound, text: text + " indeed")
            try pupil.keep(company: .init(sound: sound, lock: nil, isEmpty: false))
        }
        var recipe = Recipe()
        (recipe.passes, recipe.seeds) = (12, [1])
        var done: [Double] = []
        let numbers = try pupil.train(recipe) { done.append($0) }
        #expect(numbers.count == 2 * 32 * 1024 && numbers[..<(says.first * 2048)].allSatisfy { $0 == 0 })
        #expect(done == done.sorted() && done.last == 1)
        let taught = MLXArray(Array(numbers[(says.first * 2048)...]), pupil.nothing.shape)
        let (before, after) = (0..<3).reduce(into: (0.0, 0.0)) {
            $0.0 += pupil.said($1, pupil.nothing).price
            $0.1 += pupil.said($1, taught).price
        }
        print("the lessons cost", before, "before and", after, "after")
        #expect(after < before)
    }
}

extension SpeechNet {
    /// The likeliest piece at every step, as decode_greedy in engine/src/ore_decoder.c. The app writes
    /// with the engine; this is here to see that the network is the same.
    fileprivate func write(_ encoded: MLXArray) throws -> [Int] {
        let heard = judge.heard(encoded), frames = heard.dim(0)
        var state = TextState(layers: 2, width: 640), out: [Int] = [], (frame, still) = (0, 0)
        var past = judge.side(read(MLXArray.zeros([1, 640]), &state))
        while frame < frames {
            let scores = judge.decide(heard, past, MLXArray([Int32(frame)]), MLXArray([Int32(0)]))
            let piece = argMax(scores.pieces).item(Int.self), far = argMax(scores.durations).item(Int.self)
            if piece != blank {
                out.append(piece)
                past = judge.side(read(try meaning(of: piece), &state))
                eval(past)
            }
            still += 1
            if far > 0 || piece == blank || still >= 10 { (frame, still) = (frame + max(1, far), 0) }
        }
        return out
    }
}

func samples(_ file: URL) throws -> [Float] {
    let bytes = [UInt8](try FileHandle(forReadingFrom: file).readToEnd() ?? Data())
    var at = 12
    while String(decoding: bytes[at..<(at + 4)], as: UTF8.self) != "data" {
        at += 8 + (0..<4).reduce(0) { $0 + Int(bytes[at + 4 + $1]) << (8 * $1) }
    }
    return stride(from: at + 8, to: bytes.count - 1, by: 2).map {
        Float(Int16(bitPattern: UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8)) / 32768
    }
}
