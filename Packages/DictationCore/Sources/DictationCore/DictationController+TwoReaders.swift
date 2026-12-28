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
        guard route.asksTheSecond else { return first.isEmpty ? .notAsked : .first }
        begins()
        let asked = ContinuousClock.now
        let second = await scope.inTime(upTo: source.limit(samples.count)) { await sure(samples) }
        guard let second else { return .notAsked }
        guard let text = TwoReaders.text(signs, first: first, second: second),
              EnglishEyesRule.says(text, seconds: Double(samples.count) / 16_000) else {
            // Where the first one wrote nothing, the ways back from silence are still open.
            return first.isEmpty ? .notAsked : .first
        }
        if !source.taught.isEmpty, !first.isEmpty {
            let kept = SecondEar.keeping(in: recognized.text, afterDictionary: recognized.text, taught: source.taught)
            if !kept.isEmpty {
                let changes = SecondEar.steps(
                    from: SecondEar.plainWords(in: recognized.text).map(\.letters),
                    to: SecondEar.plainWords(in: text).map(\.letters)
                )
                for change in changes where !change.same {
                    let start = change.old.lowerBound
                    if !kept.isDisjoint(with: change.old)
                        || (change.old.isEmpty && kept.contains(start - 1) && kept.contains(start)) { return .first }
                }
            }
        }
        let kept = LeadingEnglish.keepingDialledSigns(
            in: text, of: recognized.words, length: Double(samples.count) / 16_000
        )
        return .text(kept, waited: asked.duration(to: .now))
    }
}
