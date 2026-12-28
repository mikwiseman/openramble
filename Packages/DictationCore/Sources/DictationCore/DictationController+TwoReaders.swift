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
    /// Voice Lock heard none of the person's words beside somebody else. Nothing is
    /// written, and nobody looks for words again: they could only be the other one's.
    case blank
}

extension DictationController {
    /// Reads an English whisper the second time and decides between the two readings.
    ///
    /// A take spoken aloud goes on as ever: the second one has its own rule there.
    nonisolated static func readTwice(
        _ signs: AimSigns, recognized: ASRResult, samples: [Float], by source: SecondEarSource,
        mayRead: Bool = true, expectsEnglish: Bool, scope: TakeScope, begins: @Sendable () -> Void
    ) async -> TwiceRead {
        // Three dots are no word.
        let firstWords = TwoReaders.wordCount(recognized.text)
        let isEnglish = source.language(of: recognized.text) == .english
        guard let sure = source.sureEnglish, samples.count <= SecondEarSource.longestTake,
              signs.whisper >= 0.5 || signs.isNobody(firstWords: firstWords),
              // Three words or fewer don't say which language they are in.
              firstWords == 0 || SecondEar.mayBeShortEnglish(recognized.text) ? expectsEnglish : isEnglish else {
            return .notAsked
        }
        switch TwoReaders.route(signs, firstWords: firstWords) {
        case .nobody: return .nobody
        case .blank: return .blank
        case .today: return .notAsked
        case .second: break
        }
        // After a gap in the sound nobody reads it again, but a refusal stands.
        guard mayRead, isEnglish else { return .notAsked }
        begins()
        let asked = ContinuousClock.now, limit = source.limit(samples.count)
        let second = await scope.inTime(upTo: limit) { await sure(samples) }
        // Who had no time for it now isn't asked the same a second time.
        guard let second else { return asked.duration(to: .now) < limit ? .notAsked : .first }
        guard let text = TwoReaders.text(firstWords: firstWords, second: second), EmptyTakeFallback.hasSpokenContent(text),
              EnglishEyesRule.says(text, seconds: Double(samples.count) / 16_000) else { return .first }
        if !source.taught.isEmpty {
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
