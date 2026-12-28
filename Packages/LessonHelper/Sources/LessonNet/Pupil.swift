import Foundation
import MLX
import VoiceLessons

/// Ramble's speech model together with what a lesson changes in it: for each
/// block a scale and a shift of the 1,024 values that enter it.
///
/// A clip goes forward block by block, and only what enters each block is kept.
/// On the way back each block is computed once more, from the last to the first.
/// So the memory is that of one block, however many are taught.
public final class Pupil {
    /// A piece of speech and the words the teacher heard in it.
    struct Lesson {
        let entering: MLXArray
        let pieces: Int
        let seconds: Double
        var price: Price
    }

    /// A clip of other people, on which the model is held to what it does today, with Voice Lock off or on.
    struct Company {
        let entering, today: MLXArray
        let who: Listening?
        /// What words cost where the lock's owner says nothing; nil elsewhere.
        var price: Price?

        var frames: Int { entering.dim(0) }
    }

    let net: SpeechNet
    /// The first block that is taught. All of them, except in tests that have no time.
    let first: Int
    private let blocks: [Block]
    private let type: DType
    private(set) var lessons: [Lesson] = []
    private(set) var company: [Company] = []
    private lazy var silence = Result { try Price(net, pieces: []) }

    public convenience init(model: URL) throws {
        // Else buffers of many sizes stay behind on a graphics processor.
        Memory.cacheLimit = Int(clamping: ProcessInfo.processInfo.physicalMemory / 32)
        #if canImport(Metal)
        try self.init(SpeechModelFile(model), type: .float16, isPacked: true)
        #else
        try self.init(SpeechModelFile(model), type: .float32, isPacked: false)
        #endif
    }

    init(_ file: SpeechModelFile, type: DType, isPacked: Bool, from first: Int = 0) throws {
        net = try SpeechNet(file, type: type, isPacked: isPacked)
        (self.first, self.type) = (first, type)
        let net = net
        blocks = try (first..<net.blocks).map { try net.block($0) }
    }

    /// Nothing learned: [blocks, scale and shift, 1024].
    var nothing: MLXArray { MLXArray.zeros([blocks.count, 2, net.width]) }

    // MARK: What is done once for each clip

    /// - Returns: false if it teaches nothing: no words, words the model cannot write, or not between 0 and 30 seconds.
    @discardableResult
    public func learn(from sound: [Float], text: String) throws -> Bool {
        guard let pieces = net.spelling.numbers(of: text), !pieces.isEmpty, let entering = try entering(sound, nil) else { return false }
        lessons.append(Lesson(
            entering: entering, pieces: pieces.count, seconds: Double(sound.count) / 16000, price: try Price(net, pieces: pieces)))
        return true
    }

    public func keep(company clip: CompanyPack.Clip) throws {
        let who = clip.lock.map { Listening(voice: MLXArray($0.voice), curve: MLXArray($0.curve, [$0.curve.count / 4, 4])) }
        guard let entering = try entering(clip.sound, who) else { return }
        let today = forward(entering, nothing, who).encoded.asType(.float16)
        eval(today)
        company.append(Company(entering: entering, today: today, who: who, price: clip.isEmpty ? try silence.get() : nil))
    }

    private func entering(_ sound: [Float], _ who: Listening?) throws -> MLXArray? {
        guard var x = net.front(sound)?.asType(type) else { return nil }
        eval(x)
        for index in 0..<first {
            x = try net.block(index)(x, who)
            eval(x)
        }
        return x
    }

    // MARK: There and back

    private static func taught(_ x: MLXArray, _ numbers: MLXArray) -> MLXArray {
        x.asType(.float32) * (1 + numbers[0]) + numbers[1]
    }

    /// What the encoder gives, and what entered each block.
    func forward(_ entering: MLXArray, _ numbers: MLXArray, _ who: Listening?) -> (encoded: MLXArray, kept: [MLXArray]) {
        var x = entering, kept: [MLXArray] = []
        for (index, block) in blocks.enumerated() {
            kept.append(x)
            x = block(Self.taught(x, numbers[index]).asType(type), who)
            eval(x)
        }
        return (x.asType(.float32), kept)
    }

    /// The slope for the numbers, from the slope for what the encoder gave.
    func back(_ slope: MLXArray, _ kept: [MLXArray], _ numbers: MLXArray, _ who: Listening?) -> MLXArray {
        var slope = slope.asType(type), slopes: [MLXArray] = []
        for (index, block) in blocks.enumerated().reversed() {
            let type = type
            let (_, both) = vjp(
                { [block(Self.taught($0[0], $0[1]).asType(type), who)] }, primals: [kept[index], numbers[index]], cotangents: [slope])
            eval(both)
            slope = both[0]
            slopes.append(both[1])
        }
        return stacked(slopes.reversed())
    }

    // MARK: One clip. Not yet divided by the size of its batch, so that half floats do not run out of digits.

    /// What it costs that the model does not write the teacher's words, and the slope of that.
    func said(_ index: Int, _ numbers: MLXArray) -> (price: Double, slope: MLXArray) {
        let (encoded, kept) = forward(lessons[index].entering, numbers, nil)
        let (price, slope) = lessons[index].price(encoded)
        return (price, back(slope, kept, numbers, nil))
    }

    /// The slope of how far the encoder has moved on a clip of other people, squared, and of `cost` times what words cost there.
    func moved(_ index: Int, _ numbers: MLXArray, cost: Double) -> MLXArray {
        let clip = company[index], (encoded, kept) = forward(clip.entering, numbers, clip.who)
        var slope = (encoded - clip.today.asType(.float32)) * Float(2)
        if cost > 0, var price = clip.price { slope = slope + price(encoded).slope * Float(cost) }
        return back(slope, kept, numbers, clip.who)
    }
}
