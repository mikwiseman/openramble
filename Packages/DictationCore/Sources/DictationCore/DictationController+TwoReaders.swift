import Foundation

/// What became of a whisper that the small network aimed (`TwoReaders`).
enum TwiceRead: Sendable, Equatable {
    /// Not such a take, or something failed: everything goes on as without the rule.
    case notAsked
    /// The first recognizer's words stand.
    case first
    case text(String, waited: Duration)
    /// The network heard nobody speak to this Mac.
    case nobody
}

extension DictationController {
    /// Reads an English whisper the second time and decides between the two readings.
    ///
    /// A take spoken aloud goes on as ever: the second one has its own rule there.
    nonisolated static func readTwice(
        _ signs: AimSigns, recognized: ASRResult, samples: [Float], by source: SecondEarSource,
        expectsEnglish: Bool, scope: TakeScope, begins: @Sendable () -> Void
    ) async -> TwiceRead {
        guard let sure = source.sureEnglish, samples.count <= SecondEarSource.longestTake,
              signs.whisper >= 0.5 || signs.nobody >= 0.5,
              let first = TwoReaders.words(recognized.words, of: recognized.text),
              first.isEmpty ? expectsEnglish : source.language(of: recognized.text) == .english else { return .notAsked }
        let route = TwoReaders.route(signs, first: first)
        if route == .mute { return .nobody }
        let team = signs.whisper >= 0.5 ? source.sentenceTeam : nil
        guard route.asksTheSecond || team != nil else { return first.isEmpty ? .notAsked : .first }
        begins()
        let asked = ContinuousClock.now, limit = source.limit(samples.count)
        let second = await scope.inTime(upTo: limit) { await sure(samples) }
        guard let second else { return .notAsked }
        if let team, let sentence = await scope.inTime(upTo: limit - asked.duration(to: .now), {
            await team.sentence(
                first: recognized.text, run: recognized.engineRun,
                second: second.map(\.text).joined(separator: " "), in: samples
            )
        }) {
            if sentence.isEmpty { return first.isEmpty ? .notAsked : .first }
            return .text(sentence, waited: asked.duration(to: .now))
        }
        guard let text = TwoReaders.text(signs, first: first, second: second), !text.isEmpty else {
            // Where the first one wrote nothing, the ways back from silence are still open.
            return first.isEmpty ? .notAsked : .first
        }
        return .text(text, waited: asked.duration(to: .now))
    }
}
