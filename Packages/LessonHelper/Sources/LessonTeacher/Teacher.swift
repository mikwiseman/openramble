import Foundation
import MLX

/// The downloaded teacher: it hears one piece of a dictation and writes what was said.
///
/// Whisper large-v3-turbo, step by step as mlx-whisper 0.4.3 runs it with its
/// default settings, because the accuracy we rely on was measured with that.
public final class Teacher {
    /// What the model's folder must hold. Its other files are not read.
    public static let files = ["config.json", "vocab.json", "weights.safetensors"]

    private let net: WhisperNet
    private let vocabulary: Vocabulary
    private let marks: Marks

    /// How much chance there is in each try at a window, until one looks right.
    var temperatures = [0, 0.2, 0.4, 0.6, 0.8, 1.0]

    /// - Parameter folder: holds `files`.
    public convenience init(folder: URL) throws {
        // As mlx-whisper does it on a graphics chip. The tests have only a processor,
        // which is slow at half floats and at packed numbers.
        let chip = Device.defaultDevice().deviceType == .gpu
        try self.init(folder: folder, type: chip ? .float16 : .float32, opens: !chip)
    }

    init(folder: URL, type: DType, opens: Bool) throws {
        vocabulary = try Vocabulary(file: folder.appendingPathComponent("vocab.json"))
        net = try withError { try WhisperNet(ModelFile(folder: folder, type: type, opens: opens)) }
        marks = Marks(languages: net.shape.languages)
    }

    /// - Parameter samples: at most 30 seconds, 16,000 values a second, -1 to 1.
    public func write(_ samples: [Float]) throws -> String { try hear(samples).text }

    /// The words, and how sure Whisper was of them.
    public func hear(_ samples: [Float]) throws -> Heard {
        try withError { try listen(samples) }
    }

    private func listen(_ samples: [Float]) throws -> Heard {
        let picture = Mel.picture(samples, tones: net.shape.tones), frames = samples.count / Mel.hop
        // The language is guessed with silence after the speech, the words are written with
        // zeros after it. mlx-whisper does so, and the two do not sound the same to the model.
        let language = try net.language(in: net.encode(picture[0..<Mel.window]), marks: marks)
        var words: [Int] = [], promptStart = 0, at = 0
        var written: [Attempt] = [], skipped: [Attempt] = []
        var dice = Dice()
        while at < frames {
            let size = min(Mel.window, frames - at)
            let window = padded(picture[at..<(at + size)], widths: [[0, Mel.window - size], 0])
            let best = try attempt(net.encode(window), language: language, prompt: words[promptStart...], &dice)
            if best.isSilence {
                skipped.append(best)
                at += size
                continue
            }
            written.append(best)
            let passage = Passage(best.tokens, frames: size, marks: marks, vocabulary: vocabulary)
            words += passage.kept
            // Words picked by chance are no help for what comes next.
            if best.temperature > 0.5 { promptStart = words.count }
            at += passage.step
        }
        return Heard(
            text: Vocabulary.trimmed(vocabulary.text(words)), language: Marks.languages[language],
            doubts: written.isEmpty ? skipped : written)
    }

    /// Writes one window, and again with more chance in it while the result looks wrong.
    private func attempt(
        _ sound: MLXArray, language: Int, prompt: ArraySlice<Int>, _ dice: inout Dice
    ) throws -> Attempt {
        let start = marks.opening(language: language, after: prompt, context: net.shape.context)
        let listener = net.listen(to: sound)
        var last = Attempt()
        for temperature in temperatures {
            last = try attempt(listener, start: start, temperature: temperature, &dice)
            if !last.looksWrong { break }
        }
        return last
    }

    private func attempt(
        _ listener: Listener, start: [Int], temperature: Double, _ dice: inout Dice
    ) throws -> Attempt {
        let rules = WritingRules(marks: marks), context = net.shape.context
        var listener = listener, tokens: [Int] = [], sum = 0.0
        let first = try listener.read(start, scoresAt: [start.lastIndex(of: marks.start)!, start.count - 1])
        let noSpeech = exp(Double(first[0][marks.noSpeech]) - logSumExp(first[0][...]))
        var scores = first[1]
        while true {
            rules.apply(to: &scores, written: tokens)
            let next = dice.pick(from: scores, temperature: temperature)
            sum += Double(scores[next]) - logSumExp(scores[...])
            if next == marks.end { break }
            tokens.append(next)
            if tokens.count == context / 2 || start.count + tokens.count > context { break }
            scores = try listener.read([next], scoresAt: [0])[0]
        }
        return Attempt(
            tokens: tokens, averageLogProbability: sum / Double(tokens.count + 1), noSpeechProbability: noSpeech,
            compressionRatio: compressionRatio(Vocabulary.trimmed(vocabulary.text(tokens))), temperature: temperature)
    }
}

public enum TeacherError: Error, Equatable {
    /// A file of the model is missing or is not what it should be.
    case brokenModel(String)
}
