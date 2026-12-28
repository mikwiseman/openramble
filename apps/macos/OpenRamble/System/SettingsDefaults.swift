import DictationCore
import Foundation

/// What every setting is before anyone touches it.
///
/// One place rather than a literal at each reading site: the revert arrow in
/// Settings and the value the app starts with have to agree, and they can only
/// be relied on to agree if they are the same constant. A default that drifts
/// between "what you get" and "what revert gives you" is worse than none —
/// the arrow would quietly move the setting somewhere the person never chose.
public enum SettingsDefaults {
    public static let hotkey: DictationHotkey = .rightCommand
    public static let lastTakeShortcut: KeyCombination? = .controlCommandV
    public static let editSelectionShortcut: KeyCombination? = .controlCommandE
    public static let recordingShortcut: KeyCombination? = .controlCommandR
    public static let screenRecordingShortcut: KeyCombination? = .shiftControlCommandR
    public static let soundsEnabled = true
    public static let appendsTrailingSpace = false
    public static let launchAtLogin = false
    public static let overlayPlacement: DictationOverlayPlacement = .top
    public static let overlaySize: DictationOverlaySize = .normal
    public static let presence: AppPresence = .both
    public static let detailedLogging = true
    public static let stopsOnSilence = false
    public static let showsLivePreview = false
    public static let coverHistoryText = false
    public static let historyRetention: HistoryRetention = .forever
    public static let detectCalls = true
    public static let spotlightIndexingEnabled = false
    public static let voiceLockEnabled = false
    public static let usesPersonalModel = false
    public static let quieterSound = true
    public static let checksWordsTwice = true
    public static let cleansOtherVoices = true
    public static let otherVoiceWaits = false
    public static let findsLostWords = true
    public static let autoPauseMedia = false
    public static let targetAppLockEnabled = false
    public static let translateTargetLanguage = "en"
    public static let momentFlagShortcut: KeyCombination? = .controlCommandM
}

/// Where the app lives on screen.
///
/// There is deliberately no "nowhere". An app you cannot see is an app you
/// cannot open to make visible again — the setting would be a door that locks
/// behind you. So this chooses *where* OpenRamble appears, never whether.
public enum AppPresence: String, CaseIterable, Identifiable, Sendable {
    /// The menu bar only, for people who want a quiet Dock.
    case menuBar
    /// The Dock only, for people who keep a clean menu bar.
    case dock
    /// Both — the default, so a crowded menu bar or MacBook notch never hides
    /// the only way to open OpenRamble.
    case both

    public var id: Self { self }

    public var title: String { title(language: nil) }

    func title(language: AppLanguage?) -> String {
        switch self {
        case .menuBar: return L10n.tr("Menu bar", language: language)
        case .dock: return L10n.tr("Dock", language: language)
        case .both: return L10n.tr("Menu bar and Dock", language: language)
        }
    }

    public var showsMenuBarIcon: Bool { self != .dock }
    public var showsDockIcon: Bool { self != .menuBar }
}

/// How long finished dictations and their audio stay in History.
public enum HistoryRetention: String, CaseIterable, Identifiable, Sendable {
    case forever
    case thirtyDays = "30d"
    case sevenDays = "7d"
    case twentyFourHours = "24h"
    case never

    public var id: Self { self }

    public var title: String { title(language: nil) }

    func title(language: AppLanguage?) -> String {
        switch self {
        case .forever: return L10n.tr("Forever", language: language)
        case .thirtyDays: return L10n.tr("30 days", language: language)
        case .sevenDays: return L10n.tr("7 days", language: language)
        case .twentyFourHours: return L10n.tr("24 hours", language: language)
        case .never: return L10n.tr("Never", language: language)
        }
    }

    public var maxAgeSeconds: TimeInterval? {
        switch self {
        case .forever: return nil
        case .thirtyDays: return 30 * 86_400
        case .sevenDays: return 7 * 86_400
        case .twentyFourHours: return 86_400
        case .never: return 0
        }
    }
}
