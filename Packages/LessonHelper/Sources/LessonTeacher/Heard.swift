/// What the teacher wrote about one piece, with Whisper's own measures of doubt.
///
/// A piece that needed several windows has the worst value of them all.
public struct Heard: Sendable, Equatable {
    /// The words, without spaces around them. Empty when nobody speaks.
    public let text: String
    /// Whisper's code of the language, such as "en", "ru" or "yue".
    public let language: String
    /// How likely Whisper found its own words, as a logarithm: 0 is certain, below
    /// -1 is a guess. Minus infinity when its rules left it no word to choose from,
    /// which it does in noise and then writes "!".
    public let averageLogProbability: Double
    /// How likely it is that nobody speaks, 0 to 1.
    public let noSpeechProbability: Double
    /// How well the text packs. Above 2.4 it repeats itself.
    public let compressionRatio: Double
    /// 0 when every word was the likeliest one, more when Whisper had to try again
    /// with chance in it. Such a text is worth little to a lesson.
    public let temperature: Double
}

extension Heard {
    init(text: String, language: String, doubts: [Attempt]) {
        let sure = doubts.map(\.averageLogProbability).map { $0.isNaN ? -.infinity : $0 }
        self.init(
            text: text, language: language, averageLogProbability: sure.min() ?? -.infinity,
            noSpeechProbability: doubts.map(\.noSpeechProbability).max() ?? 1,
            compressionRatio: doubts.map(\.compressionRatio).max() ?? 0,
            temperature: doubts.map(\.temperature).max() ?? 0)
    }
}

/// One try at writing down a window.
struct Attempt {
    var tokens: [Int] = []
    /// Not a number when the rules left nothing to choose, as in mlx-whisper: no
    /// comparison below is true for it then.
    var averageLogProbability = 0.0
    var noSpeechProbability = 0.0
    var compressionRatio = 0.0
    var temperature = 0.0

    var looksWrong: Bool {
        noSpeechProbability <= 0.6 && (compressionRatio > 2.4 || averageLogProbability < -1)
    }

    var isSilence: Bool { noSpeechProbability > 0.6 && !(averageLogProbability > -1) }
}
