import Foundation
import MLX
import VoiceLessons

/// How a lesson is taught. Chosen on 23 December 2026 among 24 ways, see
/// research/voice-learning-2026-12/README.md, "More of the teacher's right words".
public struct Recipe: Sendable {
    /// How often every lesson is heard. Ten times was no better for people it wasn't chosen on.
    public var passes = 3
    /// One training each; their average is what was learned.
    public var seeds: [UInt64] = [1, 2, 3]
    var rate = 0.001
    /// Steps until the full rate.
    var warm = 10
    /// The length a slope is cut to.
    var most: Float = 1
    /// How much staying as today on other people's clips counts beside the lessons.
    var hold = 3.0
    /// What words cost where only strangers speak.
    var quiet = 1.0

    public init() {}
}

extension Pupil {
    /// Teaches all lessons, and between them holds the model to what it does today for other people.
    /// - Parameter progress: called after every step with how much is done, 0 to 1.
    /// - Returns: for each block of the encoder its 1,024 scales, then its shifts, as `ModelFold` takes them.
    public func train(_ recipe: Recipe = Recipe(), progress: (Double) -> Void = { _ in }) throws -> [Float] {
        guard !lessons.isEmpty else { throw LessonError.broken("no-lessons") }
        var sum = nothing
        for (turn, seed) in recipe.seeds.enumerated() {
            sum = sum + training(recipe, seed: seed) { progress((Double(turn) + $0) / Double(recipe.seeds.count)) }
            eval(sum)
        }
        let numbers = (sum / Float(recipe.seeds.count)).asArray(Float.self)
        return [Float](repeating: 0, count: 2 * first * net.width) + numbers
    }

    private func training(_ recipe: Recipe, seed: UInt64, progress: (Double) -> Void) -> MLXArray {
        var dice = SplitMix(seed: seed), deck = Deck(frames: company.map(\.frames))
        var numbers = nothing, steps = Steps(recipe, like: numbers)
        for pass in 0..<recipe.passes {
            let batches = Self.batches(lessons.map { ($0.seconds, $0.pieces) }, &dice)
            for (index, batch) in batches.enumerated() {
                numbers = steps(numbers, slope(batch, deck.next(&dice), numbers, recipe))
                progress((Double(pass) + Double(index + 1) / Double(batches.count)) / Double(recipe.passes))
            }
        }
        return numbers
    }

    /// The slope of one step: some lessons, and some clips of other people.
    func slope(_ batch: [Int], _ held: [Int], _ numbers: MLXArray, _ recipe: Recipe) -> MLXArray {
        var slope = nothing
        let pieces = batch.reduce(0) { $0 + lessons[$1].pieces }
        for index in batch {
            slope = slope + said(index, numbers).slope / Float(pieces)
            eval(slope)
        }
        let whole = held.reduce(0.0) { $0 + Double(square(company[$1].today.asType(.float32)).sum().item(Float.self)) }
        // Words are paid for by the frame of the clips in which nobody may be written, as in the training of the shared model.
        let silent = held.reduce(0) { $0 + (company[$1].price == nil ? 0 : company[$1].frames) }
        for index in held {
            let cost = company[index].price == nil ? 0 : recipe.quiet / Double(silent) * whole / recipe.hold
            slope = slope + moved(index, numbers, cost: cost) * Float(recipe.hold / whole)
            eval(slope)
        }
        return slope
    }

    /// Lessons of like length together, at most 60 seconds and 70,000 cells of the loss, in a new order every pass.
    /// Clips are computed one by one; what counts is how many make one step.
    static func batches(
        _ lessons: [(seconds: Double, pieces: Int)], _ dice: inout SplitMix, seconds: Double = 60, cells: Double = 70_000
    ) -> [[Int]] {
        let places = lessons.map { $0.seconds * Double.random(in: 0.8...1.25, using: &dice) }
        var out: [[Int]] = [], now: [Int] = []
        for index in lessons.indices.sorted(by: { places[$0] < places[$1] }) {
            let all = now + [index], count = Double(all.count)
            let longest = all.map { lessons[$0].seconds }.max()!, rows = Double(all.map { lessons[$0].pieces }.max()! + 1)
            if !now.isEmpty, count * longest > seconds || count * longest * 12.5 * rows > cells {
                out.append(now)
                now = []
            }
            now.append(index)
        }
        out.append(now)
        return out.shuffled(using: &dice)
    }
}

/// The clips of other people in handfuls of 60 seconds, without end, each clip once before any comes again.
struct Deck {
    let frames: [Int]
    private var rest: [Int] = []

    init(frames: [Int]) { self.frames = frames }

    mutating func next(_ dice: inout SplitMix) -> [Int] {
        if rest.isEmpty { rest = frames.indices.shuffled(using: &dice) }
        var out: [Int] = [], count = 0
        while count < 750, let clip = rest.popLast() {
            out.append(clip)
            count += frames[clip]
        }
        return out
    }
}

/// AdamW without decay, after the slope is cut to a length.
struct Steps {
    private let recipe: Recipe
    private var count = 0
    private var middle, spread: MLXArray

    init(_ recipe: Recipe, like numbers: MLXArray) {
        self.recipe = recipe
        middle = MLXArray.zeros(like: numbers)
        spread = middle
    }

    mutating func callAsFunction(_ numbers: MLXArray, _ slope: MLXArray) -> MLXArray {
        let long = sqrt(square(slope).sum()), slope = slope * minimum(Float(1), recipe.most / (long + Float(1e-6)))
        count += 1
        let rate = recipe.rate * min(1, Double(count) / Double(recipe.warm))
        middle = middle * Float(0.9) + slope * Float(0.1)
        spread = spread * Float(0.999) + square(slope) * Float(0.001)
        let first = middle / Float(1 - pow(0.9, Double(count))), second = spread / Float(1 - pow(0.999, Double(count)))
        let out = numbers - first / (sqrt(second) + Float(1e-8)) * Float(rate)
        eval(out, middle, spread)
        return out
    }
}
