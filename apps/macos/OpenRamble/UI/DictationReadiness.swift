import DictationCore
import LocalASR

/// Why pressing a key now won't start anything.
///
/// The kernel rejects the start silently - and does the right thing: it has neither a screen nor
/// words. But for a person, silence is indistinguishable from a breakdown. This is most painful in
/// warm-up window immediately after installation: he just did everything right,
/// presses a key, and nothing happens - no sound, no panel, no explanation.
///
/// By a separate type, not by branches within `AppState`: the set of reasons is checked
/// with a table, and not by pressing a live key on a live microphone.
enum DictationReadiness {
    /// `nil` - can be dictated.
    ///
    /// The order is the same as the onboarding order: first permissions, then
    /// model, then warming up. A person is called the first thing that holds him, not
    /// all three at once - a list of three items in the panel for four seconds does not
    /// read. Where waiting is all there is to do, nobody needs to know what for.
    static func reason(
        accessibilityGranted: Bool,
        microphoneGranted: Bool,
        modelState: ModelState,
        isEngineReady: Bool,
        engineWasReadyBefore: Bool = false
    ) -> (topic: NoticeTopic, message: String)? {
        guard accessibilityGranted else { return (.typingIsOff, typingIsOff) }
        guard microphoneGranted else { return (.microphoneIsOff, L10n.tr("The microphone is off for Ramble.")) }

        let isLoading = (NoticeTopic.modelIsLoading, L10n.mac("The speech model is still getting ready."))
        switch modelState {
        case .notInstalled, .deleting:
            return (.modelIsMissing, L10n.mac("The speech model isn’t downloaded yet."))
        case .downloading, .verifying:
            return isLoading
        case .repairRequired, .failed:
            return (.modelIsBroken, L10n.mac("The speech model needs repair."))
        case .ready:
            break
        }

        // Only the FIRST warm-up blocks. Once the engine has ever been
        // ready, an unloaded engine (residency gave its memory back) must
        // not stop the press: recording starts instantly and the reload
        // rides under the voice.
        guard isEngineReady || engineWasReadyBefore else { return isLoading }

        return nil
    }

    static var typingIsOff: String { L10n.mac("Dictation needs Accessibility access.") }
}
