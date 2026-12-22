import DictationCore
import Foundation
import IOKit.ps

/// How often the words of a running take are looked for between the pauses.
///
/// The words of a pause cost nothing: the Mac recognizes every pause for the
/// take itself. The words in between take the engine for a moment every two
/// seconds of speech, and only a Mac that can spare it is asked: one with Apple
/// silicon, on mains power, that nobody has set to save energy. The others show
/// their words at the pauses, and dictate exactly as they do without them.
enum LiveWordsPace {
    static func looks(appleSilicon: Bool, onMains: Bool, savesEnergy: Bool) -> LiveLooks.Parameters? {
        guard appleSilicon, onMains, !savesEnergy else { return nil }
        return .init(breath: nil, steady: .seconds(2), shortest: .seconds(1), longest: .seconds(600))
    }

    /// What this Mac can spare right now.
    static var current: LiveLooks.Parameters? {
        #if arch(arm64)
            let appleSilicon = true
        #else
            let appleSilicon = false
        #endif
        return looks(
            appleSilicon: appleSilicon,
            onMains: IOPSGetTimeRemainingEstimate() == kIOPSTimeRemainingUnlimited,
            savesEnergy: ProcessInfo.processInfo.isLowPowerModeEnabled
        )
    }
}
