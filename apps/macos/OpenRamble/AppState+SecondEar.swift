import DictationCore
import Foundation
import LocalASR

/// The recognizer a dictation is read with once more; see `OreSecondEar`.
protocol SecondEarReading: Sendable {
    var file: URL { get }
    func prepare(isWhole: (@Sendable (Bool) -> Void)?)
    func read(_ samples: [Float]) async -> String?
    func rest()
}

extension OreSecondEar: SecondEarReading {}

/// The trial of a second recognizer for Russian.
///
/// On a Mac without its file there is no switch and nothing of this runs. With
/// the switch off a dictation is what it always was. With it on, only a short
/// dictation in Russian is read again, after the recognizer has written it:
/// live words, longer dictations, files, recordings and "Transcribe again" in
/// History stay as they are.
///
/// `defaults write is.waiwai.dictation secondEarHearsLongTakes -bool YES` lets it
/// hear dictations of more than 30 seconds too, piece by piece. It isn't in
/// Settings: on 88 long takes put together from short ones, 16.9 words of 100
/// were wrong instead of 20.2, and real long dictations aren't counted yet.
extension AppState {
    static let secondEarHearsLongTakesKey = "secondEarHearsLongTakes"

    public enum SecondEarFile: Sendable, Equatable {
        case none, ready
        /// It has the size of the right file, and is another one.
        case damaged
    }

    /// Looks for the file, and has it ready while the switch is on.
    func refreshSecondEar() async {
        let file = (try? paths.models()).flatMap { OreSecondEar.file(inModels: $0) }
        if file == nil {
            secondEarFile = .none
        } else if secondEarFile == .none {
            secondEarFile = .ready
        }
        if let file, usesSecondEar {
            let isNew = secondEar?.file != file
            if isNew { secondEar = makeSecondEar(file) }
            // A damaged one may have been replaced meanwhile. The reader looks
            // into a file again only when it has changed.
            if isNew || secondEarFile == .damaged {
                secondEarFile = .ready
                secondEar?.prepare { [weak self] isWhole in
                    Task { @MainActor in
                        guard let self, self.secondEar?.file == file else { return }
                        self.secondEarFile = isWhole ? .ready : .damaged
                    }
                }
            }
        } else {
            secondEar = nil
        }
        await transcriber?.setReportsCertainty(secondEar != nil)
    }

    /// Who the take that has just been recognized may ask.
    func secondEarSource() -> SecondEarSource? {
        guard let secondEar, secondEarFile == .ready else { return nil }
        return SecondEarSource(
            // The words that call a snippet are taught as well.
            taught: replacements + snippets.map {
                DictionaryReplacement(spoken: $0.trigger, written: $0.trigger, inflects: false)
            },
            leavesYoOut: writingHabits.leavesYoOut,
            hearsLongTakes: defaults.bool(forKey: Self.secondEarHearsLongTakesKey),
            read: { await secondEar.read($0) }
        )
    }

    /// Numbers only: never what was said, nor what became of it.
    static func secondEarLine(_ report: SecondEarReport) -> String {
        String(
            format: "second ear audio=%.2fs waited=%.2fs answered=%@ changes=%d",
            report.audio.appSeconds, report.waited.appSeconds, report.answered ? "yes" : "no", report.changes
        )
    }
}
