import Foundation
import MLX
import VoiceLessons

/// Another way to teach Ramble's speech model, for texts that are known because somebody read them:
/// beside each table of its encoder and of the network that decides stands a thin one, and only those
/// learn. 9.3 million numbers, where `Pupil` has 65,536. The same as thin.py in
/// research/voice-learning-2026-12/mlx, where what it costs is measured.
///
/// Every time a clip is heard it is a tenth slower, as it is or a tenth faster, some tones and moments
/// of it are missing, and so is a tenth of what enters each thin table.
public final class ThinPupil {
    static let speeds = [0.9, 1.0, 1.1]

    struct Lesson {
        /// The clip at each of the speeds, as `SpeechNet.front(rows:)` takes it.
        let pictures: [[Float]]
        let pieces: Int
        let seconds: Double
        /// What the network that remembers the words says. A lesson changes nothing in it.
        let said: MLXArray
        var prices: [Price]
    }

    /// Where the numbers of a block or of the network that decides lie: for each table [8, in] and then [out, 8].
    struct Layout {
        let sizes: [(into: Int, out: Int)]
        var count: Int { sizes.reduce(0) { $0 + Thin.rank * ($1.into + $1.out) } }

        func thin(_ numbers: MLXArray, _ keys: [MLXArray]?) -> [Thin] {
            var at = 0
            func next(_ shape: [Int]) -> MLXArray {
                defer { at += shape[0] * shape[1] }
                return numbers[at..<(at + shape[0] * shape[1])].reshaped(shape)
            }
            return sizes.indices.map { Thin(down: next([Thin.rank, sizes[$0].into]), up: next([sizes[$0].out, Thin.rank]), key: keys?[$0]) }
        }
    }

    let net: SpeechNet
    private(set) var lessons: [Lesson] = []
    private let file: SpeechModelFile
    private let type: DType
    private let blocks: [Block]
    private let waves: MLXArray
    let block, judge: Layout

    public convenience init(model: URL) throws {
        // Else buffers of many sizes stay behind on a graphics processor.
        Memory.cacheLimit = Int(clamping: ProcessInfo.processInfo.physicalMemory / 32)
        #if canImport(Metal)
        try self.init(SpeechModelFile(model), type: .float16, isPacked: true)
        #else
        try self.init(SpeechModelFile(model), type: .float32, isPacked: false)
        #endif
    }

    init(_ file: SpeechModelFile, type: DType, isPacked: Bool) throws {
        (self.file, self.type) = (file, type)
        let net = try SpeechNet(file, type: type, isPacked: isPacked)
        self.net = net
        blocks = try (0..<net.blocks).map { try net.block($0) }
        waves = Block.waves(longest: SpeechNet.longest, width: net.width)
        func layout(_ names: [String]) throws -> Layout {
            Layout(sizes: try names.map {
                guard let sizes = file.tables[$0 + ".weight"]?.sizes.filter({ $0 > 1 }), sizes.count == 2 else { throw LessonError.broken("model-table") }
                return (sizes[0], sizes[1])
            })
        }
        block = try layout(Self.names(0))
        judge = try layout(Judge.tables)
    }

    private static func names(_ block: Int) -> [String] { Block.tables.map { "enc.blocks.\(block).\($0)" } }

    /// The numbers of one block, or of the network that decides after the last.
    private func part(_ index: Int) -> Range<Int> {
        index * block.count..<(index < blocks.count ? (index + 1) * block.count : index * block.count + judge.count)
    }

    /// Nothing learned: what comes out of every thin table is zero.
    func nothing(seed: UInt64) -> MLXArray {
        var parts: [MLXArray] = [], key = MLXRandom.key(seed)
        for layout in [Layout](repeating: block, count: blocks.count) + [judge] {
            for size in layout.sizes {
                let (next, now) = MLXRandom.split(key: key)
                key = next
                let edge = 1 / Float(size.into).squareRoot()
                parts += [MLXRandom.uniform(-edge..<edge, [Thin.rank * size.into], key: now), MLXArray.zeros([Thin.rank * size.out])]
            }
        }
        let out = concatenated(parts)
        eval(out)
        return out
    }

    // MARK: What is done once for each clip

    /// - Returns: false if it teaches nothing: no words, words the model cannot write, or too long at the slowest speed.
    @discardableResult
    public func learn(from sound: [Float], text: String) throws -> Bool {
        guard let pieces = net.spelling.numbers(of: text), !pieces.isEmpty else { return false }
        let clips = Self.speeds.map { Self.paced(sound, $0) }
        guard clips.allSatisfy({ (net.picture.hop * 8..<30 * 16000).contains($0.count) }) else { return false }
        lessons.append(Lesson(
            pictures: clips.map { net.picture($0) }, pieces: pieces.count, seconds: Double(sound.count) / 16000,
            said: try net.read(pieces), prices: clips.map { _ in Price(taught: net, pieces: pieces) }))
        return true
    }

    /// A clip that somebody else speeds up or slows down, and with it the voice.
    static func paced(_ sound: [Float], _ speed: Double) -> [Float] {
        guard speed != 1, sound.count > 1 else { return sound }
        return (0..<Int((Double(sound.count - 1) / speed).rounded(.up))).map {
            let place = Double($0) * speed, from = Int(place), share = place - Double(from)
            return Float(Double(sound[from]) * (1 - share) + Double(sound[min(from + 1, sound.count - 1)]) * share)
        }
    }

    /// Three bands of up to 20 tones and three moments of up to a fifteenth of the clip are gone.
    static func covered(_ rows: [Float], tones: Int, _ dice: inout SplitMix) -> [Float] {
        var out = rows
        let real = rows.count / tones - 1
        for _ in 0..<3 {
            var wide = Int.random(in: 0..<21, using: &dice), from = Int.random(in: 0..<(tones - wide), using: &dice)
            for row in 0..<real { for tone in from..<(from + wide) { out[row * tones + tone] = 0 } }
            wide = Int.random(in: 0..<max(1, real / 15), using: &dice)
            from = Int.random(in: 0..<max(1, real - wide), using: &dice)
            for at in from * tones..<(from + wide) * tones { out[at] = 0 }
        }
        return out
    }

    // MARK: There and back

    /// A clip as it is heard this time.
    struct Hearing {
        var lesson: Int
        var speed = 1
        /// The picture with something missing; nil for the whole.
        var rows: [Float]?
    }

    /// What some clips cost and the slope of that for every number, not yet divided by their pieces.
    ///
    /// They go together: a graphics processor needs nearly as long to begin a little work as to do much, and a sentence is little.
    /// - Parameter key: what is left out by chance; nil for nothing.
    func said(_ clips: [Hearing], _ numbers: MLXArray, key: MLXArray?) -> (price: Double, slope: MLXArray) {
        let entering = clips.map { net.front(rows: $0.rows ?? lessons[$0.lesson].pictures[$0.speed])! }
        let long = entering.map { $0.dim(0) }, frames = long.max()!
        let whole = { (x: MLXArray) in padded(x, widths: [[0, frames - x.dim(0)], 0]) }
        let real = Set(long).count == 1 ? nil : MLXArray(0..<frames) .< MLXArray(long).expandedDimensions(axis: 1)
        // Each block has its own, so that the same is left out when it is computed again on the way back.
        let keys = key.map { MLXRandom.split(key: $0, into: blocks.count + 1).map { MLXRandom.split(key: $0, into: Block.tables.count) } }
        let run = { [self] (index: Int, x: MLXArray, numbers: MLXArray) in
            blocks[index].taught(block.thin(numbers, keys?[index]), frames: frames, waves: waves)(x, nil, real: real)
        }
        var x = stacked(entering.map(whole)).asType(type), kept: [MLXArray] = []
        for index in blocks.indices {
            kept.append(x)
            x = run(index, x, numbers[part(index)])
            asyncEval(x)        // the next block is prepared while this one is computed
        }
        x = x.asType(.float32)

        let mine = numbers[part(blocks.count)], last = keys.map { $0.last!.prefix(3).map { MLXRandom.split(key: $0, into: clips.count) } }
        var price = 0.0, slopes: [MLXArray] = [], judged = MLXArray.zeros(like: mine)
        for (index, clip) in clips.enumerated() {
            let said = lessons[clip.lesson].said, keys = last.map { $0.map { $0[index] } }
            // The same cell is asked twice and has to get the same answer.
            let stays = keys.map { MLXRandom.bernoulli(1 - Thin.share, [long[index], said.dim(0), judge.sizes[2].into], key: $0[2]) }
            let one = lessons[clip.lesson].prices[clip.speed]([x[index, 0..<long[index]], mine]) { [net, judge] in
                let taught = net.judge.taught(judge.thin($0[1], keys), stays: stays)
                return (taught, taught.heard($0[0]), taught.side(said))
            }
            price += one.price
            slopes.append(whole(one.slopes[0]))
            judged = judged + one.slopes[1]
        }
        var slope = stacked(slopes).asType(type), parts = [judged]
        for index in blocks.indices.reversed() {
            let (_, both) = vjp({ [run(index, $0[0], $0[1])] }, primals: [kept[index], numbers[part(index)]], cotangents: [slope])
            asyncEval(both)
            slope = both[0]
            parts.append(both[1])
        }
        return (price, concatenated(parts.reversed()))
    }

    // MARK: The lesson

    /// Teaches all lessons.
    /// - Parameter progress: called after every step with how much is done, 0 to 1.
    public func train(_ recipe: Recipe = .thin, progress: (Double) -> Void = { _ in }) throws -> [Float] {
        guard !lessons.isEmpty, let seed = recipe.seeds.first else { throw LessonError.broken("no-lessons") }
        var dice = SplitMix(seed: seed), numbers = nothing(seed: seed), steps = Steps(recipe, like: numbers)
        for pass in 0..<recipe.passes {
            let batches = Pupil.batches(lessons.map { ($0.seconds, $0.pieces) }, &dice, seconds: 30, cells: 60_000)
            for (count, batch) in batches.enumerated() {
                let clips = batch.map { index in
                    let speed = Int.random(in: Self.speeds.indices, using: &dice)
                    return Hearing(lesson: index, speed: speed, rows: Self.covered(lessons[index].pictures[speed], tones: net.picture.tones, &dice))
                }
                let pieces = batch.reduce(0) { $0 + lessons[$1].pieces }
                numbers = steps(numbers, said(clips, numbers, key: MLXRandom.key(dice.next())).slope / Float(pieces))
                progress((Double(pass) + Double(count + 1) / Double(batches.count)) / Double(recipe.passes))
            }
        }
        return numbers.asArray(Float.self)
    }

    /// Writes a copy of the model file with what was learned inside.
    public func write(_ numbers: [Float], from model: URL, to: URL) throws {
        guard numbers.count == part(blocks.count).upperBound, numbers.allSatisfy(\.isFinite) else { throw LessonError.broken("fold-count") }
        var thin: [String: Thin] = [:]
        let all = MLXArray(numbers)
        for index in 0...blocks.count {
            let isLast = index == blocks.count
            for (name, table) in zip(isLast ? Judge.tables : Self.names(index), (isLast ? judge : block).thin(all[part(index)], nil)) {
                thin[name + ".weight"] = table
            }
        }
        try ModelFold.write(tables: Array(thin.keys), from: model, to: to) { name, old in
            let more = matmul(thin[name]!.up, thin[name]!.down)
            return (MLXArray(old, more.shape) + more).asArray(Float.self)
        }
    }
}

extension Recipe {
    /// Chosen on 31 December 2026 among eight ways, for people who had read known sentences.
    public static var thin: Recipe {
        var it = Recipe()
        (it.passes, it.seeds, it.rate) = (20, [1], 3e-4)
        return it
    }
}
