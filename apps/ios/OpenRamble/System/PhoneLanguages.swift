import LocalASR
import UIKit

extension PersonLanguages {
    /// By the keyboards of this iPhone and its own languages. Only the app asks
    /// iOS for the keyboards, as its privacy manifest says; Ramble's keyboard
    /// gets the answer from the app.
    @MainActor static func onThisPhone() -> [String] {
        codes(
            keyboards: UITextInputMode.activeInputModes.compactMap(\.primaryLanguage),
            preferred: Locale.preferredLanguages
        )
    }
}
