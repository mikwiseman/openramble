import Foundation

/// What became of a whisper that the small network aimed (`TwoReaders`).
enum TwiceRead: Sendable, Equatable {
    /// Not such a take, or something failed: everything goes on as without the rule.
    case notAsked
    /// The first recognizer's words stand.
    case first
    /// `byMouth`: the camera saw the person say it, so nobody has to ask whose whisper it is.
    case text(String, waited: Duration, byMouth: Bool = false)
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
    /// `look` is what the camera saw of a whisper; the lips are read beside the second one.
    /// `isProven`: the voice alone has shown that it is the person's whisper.
    nonisolated static func readTwice(
        _ signs: AimSigns, recognized: ASRResult, samples: [Float], by source: SecondEarSource,
        expectsEnglish: Bool, scope: TakeScope, look: LipLook? = nil, isProven: Bool = true, begins: @Sendable () -> Void
    ) async -> TwiceRead {
        // Three dots are no word.
        let firstWords = EmptyTakeFallback.hasSpokenContent(recognized.text)
            ? recognized.text.split(whereSeparator: \.isWhitespace).count : 0
        guard let sure = source.sureEnglish, samples.count <= SecondEarSource.longestTake,
              signs.whisper >= 0.5 || signs.nobody >= 0.5 else { return .notAsked }
        let look = signs.whisper >= 0.5 && source.lipListeners != nil ? look : nil
        // The lips say a whole sentence, so a few words of it are as open to them as none.
        let saysNoLanguage = firstWords == 0 || look != nil && SecondEar.mayBeShortEnglish(recognized.text)
        guard saysNoLanguage ? expectsEnglish : source.language(of: recognized.text) == .english else { return .notAsked }
        let route = TwoReaders.route(signs, firstWords: firstWords)
        if route == .nobody { return .nobody }
        // Only the lips can tell the person's words from a neighbour's where the first one wrote nothing.
        guard route == .second || look != nil else { return .blank }
        begins()
        let asked = ContinuousClock.now, limit = source.limit(samples.count)
        let camera = ReadyLatch<Bool>()
        let looking = look.map { look in
            Task(priority: .userInitiated) {
                let seen = await look.read()
                camera.resolve(seen != nil)
                return seen
            }
        }
        defer { looking?.cancel() }
        let second = await scope.inTime(upTo: limit) { await sure(samples) }
        // Who had no time for it now isn't asked the same a second time.
        guard let second else {
            if route == .blank { return .blank }
            return asked.duration(to: .now) < limit ? .notAsked : .first
        }
        if let looking, let mouth = look?.mouth, let listeners = source.lipListeners {
            let seen = LipLook(mouth: mouth, read: { await looking.value }, sawNobody: { camera.currentValue == false })
            let said = await scope.inTime(upTo: limit - asked.duration(to: .now)) {
                await listeners.sentence(
                    first: recognized.text, second: second.map(\.text).joined(separator: " "),
                    isAlone: max(signs.whisperAlone, signs.voiceAlone) >= 0.5, isProven: isProven, look: seen, in: samples
                )
            }
            if let said { return .text(said.text, waited: asked.duration(to: .now), byMouth: said.byMouth) }
        }
        if route == .blank { return .blank }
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
