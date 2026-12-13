import DictationCore
import Foundation

/// The words of the microphone question macOS is about to ask, in the
/// language macOS asks it in.
///
/// Onboarding shows a picture of that question before it appears. The picture
/// only helps when the person finds the same words on the real one, and the
/// real one is written by macOS: in the Mac's language rather than the app's,
/// and reworded by Apple between versions. So the words are read from where
/// macOS keeps them. The app's own translation stands in on a Mac where they
/// are not found.
struct MicrophoneQuestion: Equatable, Sendable {
    let question: String
    let allow: String
    let deny: String
    /// macOS lays its own windows out in the Mac's language too: mirrored when
    /// that language is written from the right, whatever OpenRamble speaks.
    let isRightToLeft: Bool

    /// As this Mac will ask it, or failing that in the app's own words.
    static func current() -> MicrophoneQuestion {
        fromThisMac ?? own(appName: appName)
    }

    static func own(appName: String, language: AppLanguage? = nil) -> MicrophoneQuestion {
        MicrophoneQuestion(
            question: L10n.mac("Allow “%@” to access your microphone?", appName, language: language),
            allow: L10n.mac("Allow", language: language),
            deny: L10n.mac("Don’t Allow", language: language),
            isRightToLeft: (language ?? L10n.shared.language).isRightToLeft
        )
    }

    /// - Parameters:
    ///   - table: macOS's own strings, one dictionary per language.
    ///   - languages: the Mac's languages in the person's order, not the app's:
    ///     the question is asked by macOS and follows the Mac.
    static func system(
        appName: String,
        table: [String: Any]?,
        languages: [String]
    ) -> MicrophoneQuestion? {
        guard let table else { return nil }
        // English first: it is what macOS falls back to, and what this picks
        // when the Mac speaks a language macOS has no words in.
        let available = table.keys.filter { table[$0] is [String: Any] }
            .sorted { ($0 == "en" ? "" : $0) < ($1 == "en" ? "" : $1) }
        for name in Bundle.preferredLocalizations(from: available, forPreferences: languages) {
            guard let words = table[name] as? [String: Any],
                  let question = words["REQUEST_ACCESS_SERVICE_kTCCServiceMicrophone"] as? String,
                  let allow = words["REQUEST_ACCESS_ALLOW"] as? String,
                  let deny = words["REQUEST_ACCESS_DENY"] as? String,
                  !question.isEmpty, !allow.isEmpty, !deny.isEmpty
            else { continue }
            return MicrophoneQuestion(
                question: question.replacingOccurrences(of: "%@", with: appName),
                allow: allow,
                deny: deny,
                isRightToLeft: Locale.Language(identifier: name).characterDirection == .rightToLeft
            )
        }
        return nil
    }

    private static let appName = "OpenRamble"

    /// Read once. The file is large, and a running app does not see the Mac
    /// change its language.
    private static let fromThisMac: MicrophoneQuestion? = system(
        appName: appName,
        table: NSDictionary(
            contentsOfFile: "/System/Library/PrivateFrameworks/TCC.framework/Resources/Localizable.loctable"
        ) as? [String: Any],
        languages: MacLanguages.preferred
    )
}
