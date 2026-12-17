import AVFAudio
import Foundation

/// The words of the microphone question iOS is about to ask, in the language
/// iOS asks it in.
///
/// The first run shows a picture of that question before it appears. The
/// picture only helps when the person finds the same words on the real one,
/// and the real one is written by iOS, which reworded it between iOS 26 and
/// iOS 27. So the words are read from where iOS keeps them, as the Mac does.
/// The app's own translation stands in where they are not found.
struct MicrophoneQuestion: Equatable, Sendable {
    let question: String
    let allow: String
    let deny: String
    /// iOS lays its alert out in its own language: mirrored when that
    /// language is written from the right.
    let isRightToLeft: Bool

    static func current() -> MicrophoneQuestion {
        fromThisPhone ?? own(appName: appName)
    }

    static func own(appName: String) -> MicrophoneQuestion {
        MicrophoneQuestion(
            question: String(localized: "Allow “\(appName)” to access your microphone?"),
            allow: String(localized: "Allow"),
            deny: String(localized: "Don’t Allow"),
            isRightToLeft: Locale.Language(identifier: Bundle.main.preferredLocalizations.first ?? "en")
                .characterDirection == .rightToLeft
        )
    }

    /// - Parameters:
    ///   - localizations: the languages iOS has the words in.
    ///   - words: iOS's own strings in one of them.
    ///   - languages: the languages the person chose for this iPhone's apps,
    ///     most wanted first.
    static func system(
        appName: String,
        localizations: [String],
        words: (String) -> [String: Any]?,
        languages: [String]
    ) -> MicrophoneQuestion? {
        // English first: it is what iOS falls back to.
        let available = localizations.sorted { ($0 == "en" ? "" : $0) < ($1 == "en" ? "" : $1) }
        for name in Bundle.preferredLocalizations(from: available, forPreferences: languages) {
            guard let table = words(name),
                  let question = table["REQUEST_ACCESS_SERVICE_kTCCServiceMicrophone"] as? String,
                  let allow = table["REQUEST_ACCESS_ALLOW"] as? String,
                  let deny = table["REQUEST_ACCESS_DENY"] as? String,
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

    private static let appName = (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
        ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String)
        ?? "Ramble"

    /// Read once: a running app does not see the iPhone change its language.
    private static let fromThisPhone: MicrophoneQuestion? = {
        // The Simulator keeps the iPhone's system files under its own root.
        let root = ProcessInfo.processInfo.environment["IPHONE_SIMULATOR_ROOT"] ?? ""
        guard let tcc = Bundle(path: root + "/System/Library/PrivateFrameworks/TCC.framework") else { return nil }
        return system(
            appName: appName,
            localizations: tcc.localizations,
            words: { name in
                tcc.path(forResource: "Localizable", ofType: "strings", inDirectory: nil, forLocalization: name)
                    .flatMap { NSDictionary(contentsOfFile: $0) as? [String: Any] }
            },
            languages: Locale.preferredLanguages
        )
    }()
}

/// The microphone as iOS answers for it, and the one way to ask.
enum MicrophoneAccess {
    static var current: IOSMicrophoneAccess {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return .granted
        case .denied: return .denied
        case .undetermined: return .undetermined
        @unknown default: return .undetermined
        }
    }

    /// Shows iOS's question the first time; afterwards answers at once.
    static func ask() async -> IOSMicrophoneAccess {
        _ = await AVAudioApplication.requestRecordPermission()
        return current
    }
}
