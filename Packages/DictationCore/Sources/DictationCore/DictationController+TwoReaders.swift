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
    /// `look` is what the camera saw of a whisper; the lips are read beside the second one.
    nonisolated static func readTwice(
        _ signs: AimSigns, recognized: ASRResult, samples: [Float], by source: SecondEarSource,
        expectsEnglish: Bool, scope: TakeScope, look: LipLook? = nil, begins: @Sendable () -> Void
    ) async -> TwiceRead {
        guard let sure = source.sureEnglish, samples.count <= SecondEarSource.longestTake,
              signs.whisper >= 0.5 || signs.nobody >= 0.5,
              let first = TwoReaders.words(recognized.words, of: recognized.text) else { return .notAsked }
        let look = signs.whisper >= 0.5 && source.lipListeners != nil ? look : nil
        // The lips say a whole sentence, so a few words of it are as open to them as none.
        let saysNoLanguage = first.isEmpty || look != nil && SecondEar.mayBeShortEnglish(recognized.text)
        guard saysNoLanguage ? expectsEnglish : source.language(of: recognized.text) == .english else { return .notAsked }
        let route = TwoReaders.route(signs, first: first)
        if route == .mute { return .nobody }
        guard route.asksTheSecond || look != nil else { return first.isEmpty ? .notAsked : .first }
        begins()
        let asked = ContinuousClock.now, limit = source.limit(samples.count)
        let looking = look.map { look in Task(priority: .userInitiated) { await look.read() } }
        defer { looking?.cancel() }
        let second = await scope.inTime(upTo: limit) { await sure(samples) }
        guard let second else { return .notAsked }
        if let looking, let mouth = look?.mouth, let listeners = source.lipListeners {
            let seen = LipLook(mouth: mouth) { await looking.value }
            let sentence = await scope.inTime(upTo: limit - asked.duration(to: .now)) {
                await listeners.sentence(
                    first: recognized.text, second: second.map(\.text).joined(separator: " "), look: seen, in: samples
                )
            }
            if let sentence { return .text(sentence, waited: asked.duration(to: .now)) }
        }
        guard let text = TwoReaders.text(signs, first: first, second: second), !text.isEmpty else {
            // Where the first one wrote nothing, the ways back from silence are still open.
            return first.isEmpty ? .notAsked : .first
        }
        return .text(text, waited: asked.duration(to: .now))
    }
}
