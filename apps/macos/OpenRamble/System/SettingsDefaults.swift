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
    public static let presence: AppPresence = .both
    public static let detailedLogging = true
    public static let stopsOnSilence = false
    public static let showsLivePreview = true
    public static let detectCalls = false
    public static let spotlightIndexingEnabled = false
    public static let voiceLockEnabled = false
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

    public var title: String {
        switch self {
        case .menuBar: return L10n.tr("Menu bar")
        case .dock: return L10n.tr("Dock")
        case .both: return L10n.tr("Menu bar and Dock")
        }
    }

    public var showsMenuBarIcon: Bool { self != .dock }
    public var showsDockIcon: Bool { self != .menuBar }
}
