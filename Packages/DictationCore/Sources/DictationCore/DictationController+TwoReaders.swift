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
        expectsEnglish: Bool, scope: TakeScope, begins: @Sendable () -> Void
    ) async -> TwiceRead {
        // Three dots are no word.
        let firstWords = EmptyTakeFallback.hasSpokenContent(recognized.text)
            ? recognized.text.split(whereSeparator: \.isWhitespace).count : 0
        guard let sure = source.sureEnglish, samples.count <= SecondEarSource.longestTake,
              signs.whisper >= 0.5 || signs.nobody >= 0.5,
              firstWords == 0 ? expectsEnglish : source.language(of: recognized.text) == .english else {
            return .notAsked
        }
        switch TwoReaders.route(signs, firstWords: firstWords) {
        case .nobody: return .nobody
        case .blank: return .blank
        case .second: break
        }
        begins()
        let asked = ContinuousClock.now, limit = source.limit(samples.count)
        let second = await scope.inTime(upTo: limit) { await sure(samples) }
        // Who had no time for it now isn't asked the same a second time.
        guard let second else { return asked.duration(to: .now) < limit ? .notAsked : .first }
        guard let text = TwoReaders.text(firstWords: firstWords, second: second), EmptyTakeFallback.hasSpokenContent(text),
              EnglishEyesRule.says(text, seconds: Double(samples.count) / 16_000) else {
            // A whisper alone that the first one missed: the ways back from silence are still open.
            return firstWords == 0 ? .notAsked : .first
        }
        if !source.taught.isEmpty, firstWords > 0 {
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
