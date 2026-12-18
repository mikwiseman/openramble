import DictationCore
import Foundation

/// Three-screen first run on iPhone and iPad (`HANDOFF.md` §8):
/// 1. Welcome: what Ramble is; "Get started" starts both downloads (speaker model first).
/// 2. Your voice: teaches Voice Lock (skippable with "Not now") while the speech model downloads.
/// 3. Try it: real first dictation with inline download progress if waiting, Guide link, and "Done".
enum IOSOnboardingStep: Int, CaseIterable, Sendable {
    case welcome
    case yourVoice
    case tryIt

    static let savedStepKey = "iosOnboardingSavedStep"

    /// Restores the exact screen across a relaunch.
    static func restored(savedRawValue: Int?) -> IOSOnboardingStep {
        guard let savedRawValue, let step = IOSOnboardingStep(rawValue: savedRawValue) else {
            return .welcome
        }
        return step
    }

    var next: IOSOnboardingStep? { IOSOnboardingStep(rawValue: rawValue + 1) }
    var previous: IOSOnboardingStep? { IOSOnboardingStep(rawValue: rawValue - 1) }
    var hasPrevious: Bool { previous != nil }
    var isLast: Bool { next == nil }

    /// Compact counter shown top centre on screens 2 and 3 ("2 of 3", "3 of 3").
    var progressText: String {
        let number = (rawValue + 1).formatted(), count = Self.allCases.count.formatted()
        return String(localized: "\(number) of \(count)")
    }

    /// Spoken label for VoiceOver ("Step 1 of 3").
    var progressAccessibilityLabel: String {
        let number = (rawValue + 1).formatted(), count = Self.allCases.count.formatted()
        return String(localized: "Step \(number) of \(count)")
    }

    /// Primary button label per screen.
    func primaryTitle(model: IOSModelProgress, downloadSize: String) -> String {
        switch self {
        case .welcome:
            return String(localized: "Get started")
        case .yourVoice:
            return String(localized: "Not now")
        case .tryIt:
            return String(localized: "Done")
        }
    }

    /// Pressing "Get started" starts both downloads (speaker model first) when absent or failed.
    func downloadsOnContinue(model: IOSModelProgress) -> Bool {
        self == .welcome && (model == .absent || model == .failed)
    }

    /// A restored step can have neither a model nor a running background transfer.
    /// Get started already handles this on the first screen.
    func showsDownloadRecovery(model: IOSModelProgress) -> Bool {
        self != .welcome && (model == .absent || model == .failed)
    }

    /// Line under "Get started" naming the combined download size.
    func costNote(model: IOSModelProgress, downloadSize: String = "") -> String? {
        guard downloadsOnContinue(model: model) else { return nil }
        return String(localized: "One \(downloadSize) download. No account.")
    }
}

/// Whether Ramble may use the microphone, as iOS answers it.
enum IOSMicrophoneAccess: Sendable {
    case undetermined
    case denied
    case granted
}

/// The speech model as the first run sees it.
enum IOSModelProgress: Equatable, Sendable {
    case absent
    case downloading
    case verifying
    case failed
    case ready
}

/// What the first run knows about this device right now.
struct IOSOnboardingConditions: Equatable, Sendable {
    var microphone: IOSMicrophoneAccess = .undetermined
    var model: IOSModelProgress = .absent
    var isRecording = false
    var trialDone = false
    var isReplay = false
}

/// Why navigation is temporarily disabled; `nil` when the user can move freely.
enum IOSOnboardingGate {
    static func blockReason(step: IOSOnboardingStep, conditions: IOSOnboardingConditions) -> String? {
        if conditions.isRecording {
            return String(localized: "Stop recording to continue.")
        }
        return nil
    }
}

/// When the first run appears.
enum IOSOnboardingPolicy {
    /// Only new installs with no dictations yet see the first run automatically.
    /// Existing users updating the app go straight to the Stage.
    static func shouldShowWalkthrough(completed: Bool, existingTakeCount: Int) -> Bool {
        !completed && existingTakeCount == 0
    }
}
