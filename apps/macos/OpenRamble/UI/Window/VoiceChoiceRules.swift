import DictationCore
import Foundation
import VoiceLessons

/// Plain copy and visibility rules for the unified Voice page choice, the
/// "Read my lips" camera row, and the one quiet missing-files row.
///
/// Pure value types with no SwiftUI or `AppState` dependency so every rule is
/// directly unit-testable.
enum ReadsMyLipsCopy {
    static var title: String { title(language: nil) }

    static func title(language: AppLanguage?) -> String {
        L10n.mac("Read my lips", language: language)
    }

    static var privacyNote: String { privacyNote(language: nil) }

    static func privacyNote(language: AppLanguage?) -> String {
        L10n.mac("Camera pictures stay in memory on this Mac and are never saved.", language: language)
    }

    // What the person does for them. Lips without any sound bring something only in an
    // experiment (`Experiment.onlyLips`), and elsewhere nothing may sound as if they did.

    /// On Home's card and in Settings. What it is comes first, then what to do.
    static func how(isSoundless: Bool = false, language: AppLanguage? = nil) -> String {
        "\(L10n.mac("An experiment.", language: language)) \(whisper(isSoundless: isSoundless, language: language))"
    }

    /// Lips alone are worth a try and no promise: most of what they say isn't read yet.
    private static func whisper(isSoundless: Bool, language: AppLanguage?) -> String {
        let how = L10n.mac("Whisper softly in English and look at the camera.", language: language)
        guard isSoundless else { return how }
        return "\(how) \(L10n.mac("Without a sound it works only sometimes.", language: language))"
    }

    /// Before they are turned on.
    static func whatFor(language: AppLanguage? = nil) -> String {
        L10n.mac("Ramble also looks at your lips, to understand your whisper better when others talk.", language: language)
    }

    /// Where they are tried. `isSoundless`: the experiment is on.
    static func howToTry(isSoundless: Bool = false, language: AppLanguage? = nil) -> String {
        isSoundless
            ? "\(whisper(isSoundless: true, language: language)) "
                + L10n.mac("Meanwhile this Mac plays two people talking, as a test.", language: language)
            : L10n.mac(
                "Whisper softly and look at the camera. Meanwhile this Mac plays two people talking, as a test.", language: language
            )
    }

    /// Nothing was heard, and with the experiment nothing could be read either.
    static func louder(isSoundless: Bool = false, language: AppLanguage? = nil) -> String {
        isSoundless
            ? L10n.mac("Ramble couldn’t read that from your lips. Try again, a bit more clearly.", language: language)
            : L10n.mac("Lips alone aren’t enough yet. Whisper a little louder.", language: language)
    }

    static func hint(isSoundless: Bool = false, learns: Bool = false) -> String {
        "\(how(isSoundless: isSoundless))\n\(privacyNote)" + (learns ? " \(Self.learns())" : "")
    }

    // Dictations with the camera teach Ramble these lips (`EverydayLips`), once somebody has said yes.
    static func learns(language: AppLanguage? = nil) -> String {
        L10n.mac("Ramble learns how your lips move. It keeps only numbers, only on this Mac.", language: language)
    }

    static func mayLearn(language: AppLanguage? = nil) -> String {
        L10n.mac("May Ramble learn how your lips move? It keeps only numbers, only on this Mac.", language: language)
    }

    /// Nothing is lost then, only nobody would know why a whisper was heard worse.
    static func tooBusy(language: AppLanguage? = nil) -> String {
        L10n.mac("Your last whisper was written without lip reading. This Mac was too busy.", language: language)
    }

    static func missing(_ name: String) -> String {
        "\(L10n.mac("Missing: %@", name)). \(L10n.tr("Dictation keeps working without it."))"
    }
}

/// What the page says while Ramble learns the person's lips (`LipLesson`).
enum TeachLipsCopy {
    /// Under the key, while lines are read.
    static func lead(after last: LipSitting.Answer?, wasSeen: Bool) -> String {
        switch last {
        case .counts: L10n.mac("Got it. Here’s the next one.")
        case .again:
            wasSeen
                ? L10n.mac("Ramble heard something else. Read it again, word for word.")
                : WelcomeTrialRules.withoutLips(.noFace)
        case .passedOver, nil: L10n.mac("In your usual voice. Look at the camera.")
        }
    }

    static func title(_ stage: LipLesson.Stage) -> String {
        switch stage {
        case .reading, .learning: L10n.mac("Ramble is learning your lips.")
        case .over(.better): L10n.mac("Ramble knows your lips now.")
        case .over(.notBetter): L10n.mac("It didn’t help this time.")
        case .over(.tooLittle): L10n.mac("That wasn’t enough to learn from.")
        case .over(.failed), .over(.left): L10n.mac("That didn’t work.")
        }
    }

    static func lead(_ stage: LipLesson.Stage) -> String {
        switch stage {
        case .reading, .learning: L10n.mac("It takes about two minutes. You can go on working.")
        case .over(.better): L10n.mac("Ramble reads them better, starting with your next whisper.")
        case .over(.notBetter), .over(.tooLittle):
            L10n.mac("Nothing has changed. Try again closer to the Mac, in good light.")
        case .over(.failed), .over(.left): L10n.mac("Nothing has changed.")
        }
    }
}

/// What the page of the six lines says (`ReadingLesson`).
enum ReadingCopy {
    /// Under the key, while lines are read.
    /// - Parameter looks: the camera is on while the key is held.
    static func lead(_ reading: OneReading, looks: Bool) -> String {
        if let trouble = reading.trouble { return help(trouble, isWhisper: reading.way == .whispered) }
        if reading.goesOn { return L10n.mac("Got it. Here’s the next one.") }
        guard reading.way == .whispered else {
            return looks ? L10n.mac("In your usual voice. Look at the camera.") : L10n.mac("In your usual voice.")
        }
        return L10n.mac("As quietly as you would beside a colleague.")
    }

    private static func help(_ trouble: OneReading.Trouble, isWhisper: Bool) -> String {
        switch trouble {
        case .nothing: isWhisper ? VoiceStage.Advice.whisperTooFar.text : WelcomeTrialRules.noWords
        case .otherWords: L10n.mac("Ramble heard something else. Read it again, word for word.")
        case .tooQuiet: VoiceStage.Advice.tooQuiet.text
        case .tooNoisy: L10n.mac("It’s too loud here. Try again, closer to the Mac.")
        case .anotherVoice: VoiceStage.Advice.anotherVoice.text
        case .notAWhisper: VoiceStage.Advice.notAWhisper.text
        case .whisperTooFar: VoiceStage.Advice.whisperTooFar.text
        }
    }

    static func title(_ end: ReadingLesson.End) -> String {
        end == .done ? L10n.mac("Ramble knows you now.") : L10n.mac("That didn’t work.")
    }

    static func lead(_ end: ReadingLesson.End, knowsVoice: Bool) -> String {
        switch end {
        case .done: L10n.mac("You can whisper now.")
        case .notSaved: VoiceStage.Advice.notSaved.text
        case .notHeard, .left:
            knowsVoice
                ? L10n.tr("Your voice is saved. You can add your whisper later in Settings, too.")
                : L10n.mac("Nothing has changed. Try again closer to the Mac, in a quieter place.")
        }
    }
}

/// Plain copy for the separate "Learn my lips" row directly under "Also read my
/// lips" (off by default, visible only while the camera row is on).
enum LearnMyLipsCopy {
    static var title: String { title(language: nil) }

    static func title(language: AppLanguage?) -> String {
        L10n.mac("Learn my lips", language: language)
    }

    static var whatIsKept: String { whatIsKept(language: nil) }

    static func whatIsKept(language: AppLanguage?) -> String {
        L10n.mac("Saves measurements of how your lips move, only on this Mac.", language: language)
    }

    static func settingsHint(for summary: LearnLipsSummary) -> String {
        guard let learned = LipLearningWords.hint(for: summary) else { return whatIsKept }
        return "\(whatIsKept)\n\(learned)"
    }
}

/// View plan for both the quiet row on VoicePage / VoiceRow and the single
/// "Extra downloads" row under Settings -> Speech model.
struct VoicePackRowPlan: Equatable {
    enum Action: Equatable {
        case download(megabytes: Int)
        case cancel
        case retry(megabytes: Int)

        var title: String {
            switch self {
            case let .download(megabytes): L10n.mac("Download · %@ MB", String(megabytes))
            case .cancel: L10n.tr("Cancel download")
            case .retry: L10n.tr("Try again")
            }
        }
    }

    let title: String
    let hint: String?
    let progress: Double?
    let progressLabel: String?
    let action: Action?
    let isReady: Bool
    let canRemove: Bool
    let removableMegabytes: Int
    /// Whether what is removed can be downloaded again.
    let comesBack: Bool
    let isFailure: Bool

    init(_ summary: VoiceBundleSummary) {
        self.title = L10n.mac("Extra downloads")
        self.removableMegabytes = summary.removableMegabytes
        self.canRemove = !summary.removableItems.isEmpty && !summary.phase.isBusy
        self.comesBack = summary.removableComesBack

        switch summary.phase {
        case .idle:
            self.hint = nil
            self.progress = nil
            self.progressLabel = nil
            self.action = nil
            self.isReady = summary.someRemovableWorks
            self.isFailure = false

        case .ready:
            self.hint = nil
            self.progress = nil
            self.progressLabel = nil
            self.action = nil
            self.isReady = true
            self.isFailure = false

        case let .missing(megabytes, canDownload):
            self.hint = ReadsMyLipsCopy.missing(Self.missingNames(for: summary.missingItems))
            self.progress = nil
            self.progressLabel = nil
            self.action = canDownload ? .download(megabytes: megabytes) : nil
            self.isReady = false
            self.isFailure = false

        case let .downloading(received, total):
            let receivedMB = VoiceBundleSummary.megabytes(received)
            let totalMB = VoiceBundleSummary.megabytes(total)
            self.hint = "\(L10n.mac("Getting the extra downloads"))\n\(L10n.tr("Dictation keeps working while it downloads."))"
            self.progress = summary.progress
            self.progressLabel = L10n.tr("%@ of %@ MB", String(receivedMB), String(totalMB))
            self.action = .cancel
            self.isReady = false
            self.isFailure = false

        case .verifying:
            self.hint = L10n.tr("Verifying download")
            self.progress = nil
            self.progressLabel = nil
            self.action = nil
            self.isReady = false
            self.isFailure = false

        case let .failed(reason, canRetry):
            self.hint = "\(reason)\n\(L10n.tr("Dictation keeps working without it."))"
            self.progress = nil
            self.progressLabel = nil
            self.action = canRetry ? .retry(megabytes: summary.missingMegabytes) : nil
            self.isReady = false
            self.isFailure = true

        case .deleting:
            self.hint = L10n.mac("Removing the extra downloads")
            self.progress = nil
            self.progressLabel = nil
            self.action = nil
            self.isReady = false
            self.isFailure = false
        }
    }

    static func itemName(_ item: VoiceBundleItem) -> String {
        switch item {
        case .cleaner: L10n.mac("sound cleaner")
        case .englishHelper: L10n.mac("English")
        case .russianHelper, .otherRussianHelper: L10n.mac("Russian")
        case .lips, .lipReader: L10n.mac("lip reading")
        }
    }

    static func missingNames(for items: [VoiceBundleItem]) -> String {
        items.map(itemName).joined(separator: ", ")
    }
}

private extension VoiceBundleSummary.Phase {
    var isBusy: Bool {
        switch self {
        case .downloading, .verifying, .deleting: true
        case .idle, .ready, .missing, .failed: false
        }
    }
}
