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
        let asked = ContinuousClock.now, end = asked + source.limit(samples.count)
        if let text = await anotherTongue(in: samples, first: recognized.text, by: source, scope: scope, until: end) {
            return .text(text, waited: asked.duration(to: .now))
        }
        let second = await scope.inTime(upTo: ContinuousClock.now.duration(to: end)) { await sure(samples) }
        guard let second else { return .notAsked }
        guard let text = TwoReaders.text(signs, first: first, second: second), !text.isEmpty else {
            // Where the first one wrote nothing, the ways back from silence are still open.
            return first.isEmpty ? .notAsked : .first
        }
        return .text(text, waited: asked.duration(to: .now))
    }

    /// The first one writes a French whisper as English now and then. Where the person tries
    /// `WhisperTongue`, the second one says first which language it hears.
    private nonisolated static func anotherTongue(
        in samples: [Float], first: String, by source: SecondEarSource, scope: TakeScope, until end: ContinuousClock.Instant
    ) async -> String? {
        guard source.tongue != nil, let voice = await source.whisperVoice?(samples),
              let text = await whisperedTongue(
                  in: samples, first: first, voice: voice, source: source, scope: scope, until: end, door: .open
              ) else { return nil }
        let decision = WhisperMode.decide(
            hasWhisperedMark: true, steps: voice.whisperSteps, firstText: first, secondText: text
        )
        return decision.source == .second ? text : nil
    }
}
