import DictationCore
import LocalASR

/// Decides when to show the one-time Voice upgrade card and how to summarize it in the menu bar.
enum VoiceUpgradePolicy {
    /// Returns true when the one-time launch upgrade window should be presented.
    /// Never interrupts an active onboarding flow, dictation, or recording, and shows at most once per `availableModelID`.
    static func shouldPresentLaunchOffer(
        onboardingCompleted: Bool,
        upgradeState: ModelState?,
        availableModelID: String?,
        lastSeenModelID: String?,
        isRecognitionInProgress: Bool,
        isAlreadyPresented: Bool
    ) -> Bool {
        guard onboardingCompleted,
              !isRecognitionInProgress,
              upgradeState == .notInstalled,
              let availableModelID,
              !availableModelID.isEmpty
        else {
            return false
        }
        if isAlreadyPresented {
            return true
        }
        return availableModelID != lastSeenModelID
    }
}

/// Top-of-menu cue shown while a newer Voice model is waiting or downloading in the background.
enum VoiceUpgradeMenuCue: Equatable, Sendable {
    case available(title: String)
    case updating(title: String, fraction: Double?)
    case failed(title: String)

    var title: String {
        switch self {
        case .available(let title),
             .updating(let title, _),
             .failed(let title):
            return title
        }
    }

    static func make(upgradeState: ModelState?, upgradeName: String) -> VoiceUpgradeMenuCue? {
        guard let upgradeState else { return nil }
        switch upgradeState {
        case .notInstalled:
            return .available(title: L10n.tr("Update to %@…", upgradeName))
        case .downloading(let receivedBytes, let totalBytes):
            let fraction: Double = if totalBytes > 0 {
                min(max(Double(receivedBytes) / Double(totalBytes), 0), 1)
            } else {
                0
            }
            let percent = max(0, min(100, Int((fraction * 100).rounded())))
            return .updating(
                title: L10n.tr("Updating speech model · %@", "\(percent)%"),
                fraction: fraction
            )
        case .verifying, .ready:
            return .updating(title: L10n.tr("Finishing speech model update"), fraction: nil)
        case .failed, .repairRequired:
            return .failed(title: L10n.tr("Retry %@ update", upgradeName))
        case .deleting:
            return nil
        }
    }
}
