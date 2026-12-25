import DictationCore
import Foundation

/// What a dictation may ask of `SecondEars`.
extension AppState {
    /// `defaults write is.waiwai.dictation secondEarHearsLongTakes -bool YES`
    /// has dictations over 30 seconds read again as well, piece by piece while
    /// the person speaks. It is off: in the first count the pieces lost words
    /// where a whole reading doesn't.
    static let secondEarHearsLongTakesKey = "secondEarHearsLongTakes"

    /// `defaults write is.waiwai.dictation secondEarAsksTheVoice -array russian`
    /// lets Voice 5.1 decide by ear which of the second one's words count, with
    /// Voice Lock where that is on. Each language is off until it has won on
    /// recordings nobody chose it with. English lost there: it left out too many
    /// words in a café.
    static let secondEarAsksTheVoiceKey = "secondEarAsksTheVoice"

    /// Tells the second recognizers whom they are for, and the first one that
    /// it has to say how sure it is.
    func connectSecondEars() {
        secondEars.isEnabled = checksWordsTwice
        secondEars.person = { [weak self] in
            guard let self else { return ([], []) }
            let keyboards = keyboardLanguages().enabled
            return (history.prefix(50).map(\.text), MacLanguages.preferred + keyboards)
        }
        secondEars.onChange = { [weak self] in
            guard let self else { return }
            await transcriber?.setReportsCertainty(checksWordsTwice && secondEars.isAnyReady)
        }
    }

    /// Who the take that has just been recognized may ask.
    func secondEarSource() -> SecondEarSource? {
        let readers = secondEars.readers
        guard !readers.isEmpty else { return nil }
        var source = SecondEarSource(
            // The words that call a snippet are taught as well.
            taught: replacements + snippets.map {
                DictionaryReplacement(spoken: $0.trigger, written: $0.trigger, inflects: false)
            },
            leavesYoOut: writingHabits.leavesYoOut,
            hearsLongTakes: defaults.bool(forKey: Self.secondEarHearsLongTakesKey),
            asksTheVoice: Set(
                (defaults.stringArray(forKey: Self.secondEarAsksTheVoiceKey) ?? [])
                    .compactMap(SecondEar.Language.init(rawValue:))
            ),
            readers: readers,
            isEnglish: SecondEars.isEnglish
        )
        if let limit = secondEars.limit { source.limit = { _ in limit } }
        return source
    }

    /// Numbers only: never what was said, nor what became of it.
    static func secondEarLine(_ report: SecondEarReport) -> String {
        String(
            format: "second ear language=%@ audio=%.2fs waited=%.2fs decided=%.3fs answered=%@ changes=%d",
            report.language.rawValue, report.audio.appSeconds, report.waited.appSeconds,
            // A bare "?? 0" is a whole number here, which an Intel Mac hands
            // over in another place than a Double: all after it is misread.
            (report.decided ?? .zero).appSeconds, report.answered ? "yes" : "no", report.changes
        )
    }
}
