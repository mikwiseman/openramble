import Foundation
import MLX
import VoiceLessons

/// How a lesson of the lips is taught, chosen on 28 December 2026 on people who
/// don't count in its results. Three times the rate, a third of it, 3 passes
/// and 24 passes were all worse. See docs/lip-lessons.md.
public struct LipRecipe: Sendable {
    /// How often every sentence is seen.
    public var passes = 8.0
    /// Steps it takes at least.
    var fewest = 20
    var rate = 3e-4
    /// The share of the steps until the full rate. After it the rate falls to nothing.
    var warm = 0.1
    /// The part becomes smaller by this share of the rate at every step.
    var fade = 0.01
    /// The length a slope is cut to.
    var most: Float = 1
    /// Pictures that make one step.
    var pictures = 800
    /// So much of the price asks that no piece is ruled out.
    var smooth: Float = 0.1
    /// A sentence whose words the reader finds less likely than this teaches nothing in this step: they weren't said, or not to the camera.
    var unlikely = 4.0
    /// Leaves out values and pictures, others every time.
    var holes = true

    public init() {}
}

/// The lip reader behind its eyes, together with what a lesson changes in it.
///
/// A film goes forward layer by layer, and only what enters each layer is kept.
/// On the way back each layer is computed once more, from the last to the first.
/// So the memory is that of one layer, however long the lesson is.
public final class LipPupil {
    struct Lesson {
        /// What the eyes gave, [pictures, 768].
        let film: MLXArray
        let pieces: [Int]
    }

    /// What stands before the first piece of a sentence, and after the last.
    public static let start = LipSpelling.start, end = LipSpelling.end

    let layers: [LipLayer]
    let writer: LipWriter
    let spelling: LipSpelling
    public let width: Int
    private(set) var lessons: [Lesson] = []

    public convenience init(reader: URL) throws {
        // Else buffers of many sizes stay behind on a graphics processor.
        Memory.cacheLimit = Int(clamping: ProcessInfo.processInfo.physicalMemory / 32)
        #if canImport(Metal)
        try self.init(SpeechModelFile(reader), type: .float16, isPacked: true)
        #else
        try self.init(SpeechModelFile(reader), type: .float32, isPacked: false)
        #endif
    }

    init(_ file: SpeechModelFile, type: DType, isPacked: Bool) throws {
        guard file.settings["general.architecture"] == .text("flare-lips"), let norm = file.tables["enc.0.\(LipLayer.norms[0]).weight"]
        else { throw LessonError.broken("lips-reader") }
        width = norm.count
        let weights = Weights(file, type: type, isPacked: isPacked), head = (try? file.integer("flare.head_dim")) ?? 64
        layers = try (0..<Self.count(file, "enc.%.\(LipLayer.norms[0]).weight")).map { try LipLayer(weights, $0, head: head) }
        writer = try LipWriter(weights, layers: Self.count(file, "dec.%.fc1.weight"), heads: (try? file.integer("flare.dec_heads")) ?? 4)
        spelling = try LipSpelling(file)
    }

    private static func count(_ file: SpeechModelFile, _ name: String) -> Int {
        (0...).first { file.tables[name.replacing("%", with: String($0))] == nil }!
    }

    /// Words as the reader's pieces, or nil if it can't write them or they are too many for one film.
    public func pieces(of words: [String]) -> [Int]? {
        guard let pieces = spelling.numbers(of: words), (2...100).contains(pieces.count) else { return nil }
        return pieces
    }

    /// - Parameter film: what the eyes gave, picture after picture.
    /// - Returns: false if it teaches nothing.
    @discardableResult
    public func learn(from film: [Float], words: [String]) -> Bool {
        guard let pieces = pieces(of: words), !film.isEmpty, film.count % width == 0 else { return false }
        lessons.append(Lesson(film: MLXArray(film, [film.count / width, width]), pieces: pieces))
        return true
    }

    /// The part before a lesson. It says nothing yet, because what comes out of every pair is zero.
    func nothing(_ dice: inout SplitMix) -> LipPart {
        var numbers: [MLXArray] = []
        for layer in layers {
            numbers += [MLXArray.zeros([LipLayer.norms.count, width]), MLXArray.zeros([LipLayer.norms.count, width])]
            for size in layer.sizes {
                numbers.append(MLXRandom.normal([LipPart.rank, size.into], key: MLXRandom.key(dice.next())) / Float(size.into).squareRoot())
                numbers.append(MLXArray.zeros([LipPart.rank, size.out]))
            }
        }
        for _ in 0..<writer.count { numbers += [MLXArray.zeros([LipWriter.norms.count, width]), MLXArray.zeros([LipWriter.norms.count, width])] }
        eval(numbers)
        return LipPart(numbers: numbers, layers: layers.count)
    }

    // MARK: There and back

    /// What the layers give, and what entered each.
    func forward(_ film: MLXArray, _ part: LipPart, _ holes: [LipHoles]?) -> (read: MLXArray, kept: [MLXArray]) {
        var x = film, kept: [MLXArray] = []
        for (index, layer) in layers.enumerated() {
            kept.append(x)
            x = layer(x, part.layer(index), holes?[index])
            eval(x)
        }
        return (x, kept)
    }

    /// How unlikely the words are, by the piece: with a share for all other pieces, and without.
    func price(_ read: MLXArray, _ pieces: [Int], _ part: [MLXArray], _ holes: LipHoles?, smooth: Float) -> (MLXArray, MLXArray) {
        let scores = writer(read, told: [LipSpelling.start] + pieces, part, holes)
        let logs = scores - logSumExp(scores, axis: -1, keepDims: true)
        let next = MLXArray((pieces + [LipSpelling.end]).map(Int32.init)).expandedDimensions(axis: 1)
        let plain = -takeAlong(logs, next, axis: 1).mean()
        return (plain * (1 - smooth) - logs.mean() * smooth, plain)
    }

    /// How unlikely the reader finds what was said in a film, with nothing left out.
    public func price(_ film: [Float], _ pieces: [Int], _ part: LipPart) -> Double {
        let (read, _) = forward(MLXArray(film, [film.count / width, width]), part, nil)
        return Double(price(read, pieces, Array(part.writer), nil, smooth: 0).1.item(Float.self))
    }

    /// What the words of one sentence cost, and the slope of that for every number of the part. Nil for the slope if they were too unlikely.
    func said(_ lesson: Lesson, _ part: LipPart, _ recipe: LipRecipe, _ dice: inout SplitMix) -> (price: Double, slope: [MLXArray]?) {
        let holes = recipe.holes ? layers.map { _ in LipHoles(dice.next(), count: LipLayer.holes) } : nil
        let writerHoles = recipe.holes ? LipHoles(dice.next(), count: LipWriter.holes * writer.count) : nil
        let film = recipe.holes ? Self.covered(lesson.film, &dice) : lesson.film
        let (read, kept) = forward(film, part, holes), mine = part.writer.count
        // The writer first: the price, and its slope for what the layers gave.
        let look = { [self] (x: [MLXArray]) -> [MLXArray] in
            let (price, plain) = price(x[0], lesson.pieces, Array(x[1...]), writerHoles, smooth: recipe.smooth)
            return [price, plain]
        }
        let (prices, first) = valueAndGrad(look, argumentNumbers: Array(0...mine))([read] + part.writer)
        eval(prices + first)
        let plain = Double(prices[1].item(Float.self))
        guard plain < recipe.unlikely else { return (plain, nil) }

        var slope = first[0], slopes: [[MLXArray]] = [Array(first[1...])]
        for (index, layer) in layers.enumerated().reversed() {
            // Short floats have no digits left near zero, so a slope is as large as 1 when it goes through a layer.
            let size = maximum(abs(slope).max(), Float(1e-30))
            let (_, back) = vjp(
                { [layer($0[0], $0[1...], holes?[index])] }, primals: [kept[index]] + part.layer(index), cotangents: [slope / size])
            let all = back.map { $0 * size }
            eval(all)
            slope = all[0]
            slopes.append(Array(all[1...]))
        }
        return (plain, slopes.reversed().flatMap { $0 })
    }

    /// The film with some of its pictures gone, up to ten in a row, about one time in every two seconds.
    static func covered(_ film: MLXArray, _ dice: inout SplitMix) -> MLXArray {
        let pictures = film.dim(0)
        var seen = [Float](repeating: 1, count: pictures)
        for _ in 0..<max(1, pictures / 50) {
            let from = Int.random(in: 0..<pictures, using: &dice), count = Int.random(in: 0...10, using: &dice)
            for at in from..<min(pictures, from + count) { seen[at] = 0 }
        }
        return film * MLXArray(seen, [pictures, 1])
    }

    // MARK: The lesson

    /// Teaches all sentences.
    /// - Parameter progress: called after every step with how much is done, 0 to 1.
    public func train(_ recipe: LipRecipe = LipRecipe(), seed: UInt64 = 1, progress: (Double) -> Void = { _ in }) throws -> LipPart {
        guard !lessons.isEmpty else { throw LessonError.broken("no-lessons") }
        var dice = SplitMix(seed: seed), part = nothing(&dice), deck: [Int] = [], broken = 0
        let all = lessons.reduce(0) { $0 + $1.film.dim(0) }
        let count = max(recipe.fewest, Int(recipe.passes * Double(all) / Double(recipe.pictures)))
        var steps = LipSteps(recipe, count: count, like: part.numbers)
        for step in 0..<count {
            var batch: [Int] = [], pictures = 0
            while pictures < recipe.pictures, batch.count < 2 * lessons.count {
                if deck.isEmpty { deck = lessons.indices.shuffled(using: &dice) }
                batch.append(deck.removeLast())
                pictures += lessons[batch.last!].film.dim(0)
            }
            var sum: [MLXArray]?, taught = 0
            for index in batch {
                guard let slope = said(lessons[index], part, recipe, &dice).slope else { continue }
                sum = sum.map { zip($0, slope).map { $0 + $1 } } ?? slope
                eval(sum!)
                taught += 1
            }
            if let sum {
                let isWell = steps(&part.numbers, sum.map { $0 / Float(taught) })
                broken = isWell ? 0 : broken + 1
                guard broken < 5 else { throw LessonError.broken("lips-numbers") }
            }
            progress(Double(step + 1) / Double(count))
        }
        return part
    }
}

/// AdamW: a slope is cut to a length, the rate rises and falls.
struct LipSteps {
    private let recipe: LipRecipe
    private let count: Int
    /// Steps begun, and steps taken: one whose slope is no number is left out.
    private var begun = 0, taken = 0
    private var middle, spread: [MLXArray]

    init(_ recipe: LipRecipe, count: Int, like numbers: [MLXArray]) {
        (self.recipe, self.count) = (recipe, count)
        middle = numbers.map { MLXArray.zeros(like: $0) }
        spread = middle
    }

    static func rate(_ step: Int, of count: Int, _ recipe: LipRecipe) -> Double {
        recipe.rate * min(1, Double(step + 1) / max(1, Double(count) * recipe.warm)) * (0.5 + 0.5 * cos(.pi * Double(step) / Double(count)))
    }

    /// - Returns: false if the slope was no number and nothing changed.
    mutating func callAsFunction(_ numbers: inout [MLXArray], _ slopes: [MLXArray]) -> Bool {
        let rate = Self.rate(begun, of: count, recipe)
        begun += 1
        let long = sqrt(slopes.reduce(MLXArray(Float(0))) { $0 + square($1).sum() }).item(Float.self)
        guard long.isFinite else { return false }
        taken += 1
        let cut = min(1, recipe.most / (long + 1e-6)), (b, c) = (Float(0.9), Float(0.98))
        for index in numbers.indices {
            let slope = slopes[index] * cut
            middle[index] = middle[index] * b + slope * (1 - b)
            spread[index] = spread[index] * c + square(slope) * (1 - c)
            let first = middle[index] / Float(1 - pow(0.9, Double(taken))), second = spread[index] / Float(1 - pow(0.98, Double(taken)))
            numbers[index] = numbers[index] * Float(1 - rate * recipe.fade) - first / (sqrt(second) + Float(1e-8)) * Float(rate)
        }
        eval(numbers, middle, spread)
        return true
    }
}
