import DictationCore
import Foundation
import LocalASR

// What the Settings page decides, without a view.

/// Which rows each group has, made once from the list of all settings.
enum SettingsPlan {
    private static let groups = Dictionary(grouping: Setting.allCases, by: \.group)

    static func rows(of group: SettingsGroup) -> [Setting] { groups[group] ?? [] }

    /// The group being read: the last one that has begun above the line under
    /// the tabs. The last group can be shorter than the window, so the end of
    /// the page is its. A page that fits whole has not been scrolled at all.
    static func read(begun: Set<SettingsGroup>, isAtEnd: Bool) -> SettingsGroup {
        guard !begun.isEmpty else { return .dictation }
        if isAtEnd, let last = SettingsGroup.allCases.last { return last }
        return SettingsGroup.allCases.last { begun.contains($0) } ?? .dictation
    }
}

/// "Send it" always works in terminals. The word names the other apps while
/// there is room for them.
enum SendItWords {
    struct Offer: Identifiable {
        let app: SendItAppRule
        let isOn: Bool
        var id: String { app.id }
    }

    /// The apps that are offered, and whether each one is on.
    static func offered(on enabled: Set<String>) -> [Offer] {
        SendItTargetPolicy.defaultOptInAppCatalog.map { app in
            Offer(app: app, isOn: enabled.contains(app.bundleIdentifier.lowercased()))
        }
    }

    static func value(on enabled: Set<String>) -> String {
        let names = offered(on: enabled).filter { $0.isOn }.map { $0.app.displayName }
        // An app set by an earlier version can be missing from the list.
        guard names.count == enabled.count, names.count < 3 else { return L10n.mac("In terminals and other apps") }
        switch names.count {
        case 0: return L10n.mac("In terminals")
        case 1: return L10n.mac("In terminals and %@", names[0])
        default: return L10n.mac("In terminals, %@ and %@", names[0], names[1])
        }
    }
}

/// How long dictations stay.
enum KeepRule {
    /// Whether a choice takes something away that is here now: then it is
    /// asked about first. `drafts` are the times of takes that were cut short;
    /// they live as long as the dictations do.
    static func deletes(
        _ choice: HistoryRetention,
        dictations: [(agesFrom: Date, isKept: Bool)],
        drafts: [Date],
        now: Date = Date()
    ) -> Bool {
        if choice == .never { return !dictations.isEmpty || !drafts.isEmpty }
        guard let age = choice.maxAgeSeconds else { return false }
        let oldest = now.addingTimeInterval(-age)
        return dictations.contains { !$0.isKept && $0.agesFrom < oldest } || drafts.contains { $0 < oldest }
    }

    /// A number of dictations that an earlier version let the person choose
    /// still counts, so the word says it.
    static func value(_ choice: HistoryRetention, limit: Int) -> String {
        guard limit > 0, choice != .never else { return choice.title }
        guard choice != .forever else { return L10n.tr("Last %@", String(limit)) }
        return L10n.mac("%@, and only the last %@", choice.title, String(limit))
    }
}

/// The people whose voices were saved, as one word that fits a row.
enum VoiceNames {
    static func value(_ names: [String]) -> String {
        names.count < 4 ? names.joined(separator: ", ") : names.prefix(3).joined(separator: ", ") + "…"
    }
}

/// Keys that another row has, with the name of that row.
enum ShortcutPlan {
    static func taken(_ all: [(row: Setting, keys: KeyCombination?)], except own: Setting) -> [KeyCombination: String] {
        var taken: [KeyCombination: String] = [:]
        for (row, keys) in all where row != own {
            if let keys { taken[keys] = row.title }
        }
        return taken
    }
}

/// What a row says and offers about a speech model, from the same `ModelStatus`
/// that every other place reads.
struct ModelRowPlan: Equatable {
    /// Under the name of the row: what is happening, and what a person should
    /// know about it.
    let hint: String?
    let progress: Double?
    let progressLabel: String?
    let pills: [ModelStatus.Action]
    let canDelete: Bool
    let isReady: Bool

    /// `idle` is what the row says when the model is there and all is well.
    init(_ status: ModelStatus, idle: String?) {
        isReady = status.tone == .success
        progress = status.progress
        progressLabel = status.progressLabel
        pills = status.actions.filter { $0 != .delete }
        canDelete = status.actions.contains(.delete)
        if isReady {
            hint = idle
        } else if status.actions == [.install] {
            // The row has the name of the model already.
            hint = status.detail
        } else {
            hint = [status.title, status.detail].compactMap { $0 }.joined(separator: "\n")
        }
    }

    /// The word that can be changed, or the fact at the end of the row.
    var showsReady: Bool { isReady && progress == nil && pills.isEmpty }
}

/// The three permissions as one word.
enum PermissionsPlan {
    /// macOS asks about its sound at the first recording. Until then, and on a
    /// Mac that cannot record it, there is nothing for the person to do.
    static func isAllowed(microphone: Bool, typing: AccessibilityPermissionState, sound: SystemAudioPermissionMode) -> Bool {
        microphone && typing == .granted && !needsPerson(sound)
    }

    static func needsPerson(_ sound: SystemAudioPermissionMode) -> Bool {
        switch sound {
        case .declined, .unheard: true
        case .unsupported, .notChecked, .working: false
        }
    }
}

/// How well Ramble knows the person's voice.
enum VoiceKnowledge: Equatable {
    case nothing
    /// Seconds heard, out of those that are needed.
    case part(Int, of: Int)
    case all

    static func of(isKnown: Bool, learned: Double, needed: Double) -> VoiceKnowledge {
        if isKnown { return .all }
        guard learned >= 1 else { return .nothing }
        return .part(Int(min(learned, needed)), of: Int(needed))
    }
}

/// A licence as parts that a list can draw one by one: the longest has
/// hundreds of lines.
enum LicenceText {
    static func parts(_ text: String) -> [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .newlines) }
            .filter { !$0.isEmpty }
    }
}

extension CommandLineToolInstaller {
    /// Takes away the link that `install` made, and nothing that somebody else
    /// put in its place. The tool itself is a part of the app.
    static func remove(
        bundleURL: URL = Bundle.main.bundleURL,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws {
        guard let link = installedLink(bundleURL: bundleURL, homeDirectory: homeDirectory) else { return }
        try FileManager.default.removeItem(at: link)
    }
}
