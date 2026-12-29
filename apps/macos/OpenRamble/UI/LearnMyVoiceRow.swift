import DictationCore
import Foundation
import LocalASR
import VoiceLessons

/// What the row "Learn from my dictations" says and offers. One or two short sentences
/// about what is true now, and never more than one button.
struct LearnMyVoicePlan: Equatable {
    enum Press: Hashable {
        case download(megabytes: Int)
        case tryAgain
        case downloadAgain(megabytes: Int)
        case cancelDownload
        case learnNow
        case stop

        var title: String {
            switch self {
            case let .download(megabytes): L10n.mac("Download · %@ MB", String(megabytes))
            case .tryAgain: L10n.tr("Try again")
            case let .downloadAgain(megabytes): L10n.mac("Download again · %@ MB", String(megabytes))
            case .cancelDownload: L10n.tr("Cancel download")
            case .learnNow: L10n.mac("Learn now")
            case .stop: L10n.tr("Stop")
            }
        }
    }

    /// What the row has to know, all of it values.
    struct Facts {
        var isOn = false
        var usesInstalledVersion = false
        var keepsDictations = true
        var personal = PersonalModel.none
        var download = LessonDownload(parts: [])
        var lesson: LessonCenter.Lesson?
        var record: LessonRecord?
        var waitsFor: LessonNight.Wait?
        var isDeleting = false
        /// What could not be deleted is said until it is gone.
        var problem: String?
    }

    var hint = ""
    /// 0 to 1, for the bar.
    var progress: Double?
    var press: Press?
    /// Something went wrong, and a screen reader says so at once.
    var isProblem = false

    init(_ facts: Facts) {
        if facts.isDeleting {
            hint = L10n.mac("Deleting what Ramble learned")
        } else if let problem = facts.problem {
            hint = problem
            isProblem = true
        } else if !facts.isOn {
            hint = Self.off(facts)
        } else if !facts.keepsDictations {
            hint = L10n.mac(
                "There is nothing to learn from while “%@” is set to “%@”.", Setting.keep.title, HistoryRetention.never.title
            )
        } else if let lesson = facts.lesson {
            hint = lesson.isResting
                ? L10n.mac("Learning, %@. It goes on when Ramble is free.", Self.percent(lesson.share))
                : L10n.mac("Learning, %@", Self.percent(lesson.share))
            progress = lesson.share
            press = .stop
        } else if let share = facts.download.share {
            hint = facts.download.isVerifying
                ? L10n.tr("Verifying download") : L10n.mac("Downloading, %@", Self.percent(share))
            progress = share
            press = facts.download.isVerifying ? nil : .cancelDownload
        } else if !facts.download.isReady {
            missing(facts)
        } else {
            between(facts)
        }
    }

    // MARK: - What it says

    private static func off(_ facts: Facts) -> String {
        if facts.personal != .none, !facts.usesInstalledVersion {
            return L10n.mac("Ramble uses the normal model. What it learned stays on this Mac until you delete it.")
        }
        guard !facts.download.isReady else { return idea }
        return idea + " " + need(facts.download)
    }

    private static var idea: String {
        L10n.mac("Ramble can learn from saved dictations while your Mac charges at night. Everything stays on this Mac.")
    }

    private static func need(_ download: LessonDownload) -> String {
        L10n.mac("Needs one download of %@ MB.", String(download.missingMegabytes))
    }

    /// The switch is on, and the teacher is not here.
    private mutating func missing(_ facts: Facts) {
        let megabytes = facts.download.missingMegabytes
        if let failure = facts.download.failure {
            hint = ModelStatus.message(for: failure)
            isProblem = true
            if case .repairRequired = failure { press = .downloadAgain(megabytes: megabytes) } else { press = .tryAgain }
        } else {
            hint = [Self.inUse(facts) ?? Self.idea, Self.need(facts.download)].joined(separator: " ")
            press = .download(megabytes: megabytes)
        }
    }

    /// Everything is here, and no lesson is running.
    private mutating func between(_ facts: Facts) {
        var sentences = [Self.inUse(facts)].compactMap(\.self)
        let obstacle = Self.obstacle(facts, hasLearned: facts.personal.directory != nil)
        switch facts.record?.last {
        case .notBetter:
            sentences.append(L10n.mac("The last lesson made nothing better, so nothing changed."))
        case .failed:
            sentences.append(L10n.mac("The last lesson broke off. Ramble tries again another night."))
            isProblem = true
        case .better, .tooLittle, nil:
            if sentences.isEmpty, obstacle == nil {
                sentences.append(L10n.mac("Learns tonight, while your Mac is charging."))
            }
        }
        // Two sentences are enough, and what stands in the way is one of them.
        hint = (sentences.prefix(obstacle == nil ? 2 : 1) + [obstacle].compactMap(\.self)).joined(separator: " ")
        press = facts.waitsFor == nil ? .learnNow : nil
    }

    /// Which model writes now, as far as it is not simply the normal one.
    private static func inUse(_ facts: Facts) -> String? {
        switch facts.personal {
        case .none:
            return nil
        case .ready:
            guard let result = facts.record?.better, result.fewer >= 0.5 else {
                return L10n.mac("Ramble has learned from your dictations.")
            }
            return L10n.mac(
                "Learned from %@ minutes: %@ fewer mistakes in dictations it had never heard.",
                String(Int(result.taught.rounded())), percent(result.fewer / 100)
            )
        case .outdated, .damaged:
            return PersonalModelRow.detail(for: facts.personal)
        }
    }

    /// What the next lesson waits for and does not get by itself in the night.
    private static func obstacle(_ facts: Facts, hasLearned: Bool) -> String? {
        switch facts.waitsFor {
        case let .minutes(have, need):
            // Who has a version that learned does not count minutes.
            if hasLearned { return nil }
            let (have, need) = (String(Int(have)), String(Int(need.rounded(.up))))
            return facts.record?.heard == nil
                ? L10n.mac("%@ of %@ minutes of your dictations so far.", have, need)
                : L10n.mac("%@ of %@ new minutes of your dictations so far.", have, need)
        case .space:
            return L10n.mac("A lesson needs %@ GB of free space on this Mac.", String(LessonNight.space / 1_000_000_000))
        case .lowPower:
            return L10n.mac("Ramble does not learn in Low Power Mode.")
        case .teacher, .charger, .time, nil:
            return nil
        }
    }

    private static func percent(_ share: Double) -> String {
        share.formatted(.percent.precision(.fractionLength(0)).locale(L10n.shared.language.locale))
    }
}

extension LearnMyVoicePlan.Facts {
    @MainActor
    init(_ state: AppState, _ lessons: LessonCenter) {
        self.init(
            isOn: state.learnsVoice,
            usesInstalledVersion: state.usesPersonalModel && state.personalModel.directory != nil,
            keepsDictations: state.keepsDictations,
            personal: state.personalModel,
            download: lessons.download,
            lesson: lessons.lesson,
            record: lessons.record,
            waitsFor: lessons.waitsFor,
            isDeleting: lessons.isDeleting,
            problem: state.problem(of: .deletePersonalModel)
        )
    }
}
