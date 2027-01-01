import DictationAudio
import DictationCore
import Foundation
import LocalASR

// What the Settings page decides, without a view.

/// The pages that are opened in the browser. Ramble itself asks for none of
/// them.
enum RambleLinks {
    static let source = URL(string: "https://github.com/mikwiseman/openramble")!
    /// The keys, the commands and the limits, for whoever wants to know more
    /// than the window says.
    static let guide = source.appending(path: "blob/main/docs/guide.md")
    /// Open a blank public form in the browser. No text, logs or device details travel with the link.
    static let feedback = source.appending(path: "issues/new")
        .appending(queryItems: [URLQueryItem(name: "template", value: "dictation.yml")])
}

extension SettingsGroup {
    /// The pages that the first one opens. It has itself what most people ever change.
    static let opened: [SettingsGroup] = [.recordings, .shortcuts, .privacy, .ramble]

    /// What stands over its page.
    var pageTitle: String {
        switch self {
        case .dictation: L10n.tr("Settings")
        case .recordings, .shortcuts, .privacy: title
        case .ramble: L10n.mac("Advanced")
        }
    }

    /// What is in there, for whoever has not opened it yet.
    var inside: String? {
        switch self {
        case .dictation: nil
        case .recordings: L10n.mac("Calls, saved voices and video quality")
        case .shortcuts: L10n.mac("Keys to record, paste and edit")
        case .privacy: L10n.mac("What is kept, permissions and your devices")
        case .ramble: L10n.mac("Sounds, how it looks, languages and updates")
        }
    }
}

/// The rows that stand together in one block, page by page.
enum SettingsPart: CaseIterable, Sendable {
    case first
    case recordings
    case keys, clicker
    case saved, access
    case talking, looks, languages, apps, about

    var group: SettingsGroup {
        switch self {
        case .first: .dictation
        case .recordings: .recordings
        case .keys, .clicker: .shortcuts
        case .saved, .access: .privacy
        case .talking, .looks, .languages, .apps, .about: .ramble
        }
    }

    /// Only a page with several kinds of things needs names for them.
    var heading: String? {
        switch self {
        case .first, .recordings, .keys, .clicker, .saved, .access: nil
        case .talking: L10n.tr("Dictation")
        case .looks: L10n.mac("On the screen")
        case .languages: L10n.mac("Languages")
        case .apps: L10n.mac("Other apps")
        case .about: L10n.mac("About Ramble")
        }
    }
}

/// Which rows each page has, made once from the list of all settings.
enum SettingsPlan {
    struct Block: Identifiable, Equatable {
        let id: SettingsPart
        let rows: [Setting]
    }

    private static let groups = Dictionary(grouping: Setting.allCases, by: \.group)

    static func rows(
        of group: SettingsGroup,
        showsReadsMyLips: Bool = true,
        showsLearnMyLips: Bool = true,
        showsForgetLips: Bool = false,
        hasAudioProcesses: Bool = SystemAudioAvailability.isSupported
    ) -> [Setting] {
        (groups[group] ?? []).filter {
            $0.isShown(
                showsReadsMyLips: showsReadsMyLips,
                showsLearnMyLips: showsLearnMyLips,
                showsForgetLips: showsForgetLips,
                hasAudioProcesses: hasAudioProcesses
            )
        }
    }

    /// The rows as they stand on the page.
    static func blocks(_ rows: [Setting]) -> [Block] {
        SettingsPart.allCases.compactMap { part in
            let own = rows.filter { $0.part == part }
            return own.isEmpty ? nil : Block(id: part, rows: own)
        }
    }
}

/// Terminals and individual apps are independent. Name the active apps when they fit.
enum SendItWords {
    struct Offer: Identifiable {
        let app: SendItAppRule
        let isOn: Bool
        var id: String { app.id }
    }

    static func terminalsTitle(language: AppLanguage? = nil) -> String {
        L10n.mac("In terminals", language: language)
    }

    /// All menu entries shown in `SendItRow`, pulled from the same catalog.
    static func menuTitles(language: AppLanguage? = nil) -> [String] {
        [terminalsTitle(language: language)] + SendItTargetPolicy.defaultOptInAppCatalog.map(\.displayName)
    }

    /// The apps that are offered, and whether each one is on.
    static func offered(
        on enabled: Set<String>, of apps: [SendItAppRule] = SendItTargetPolicy.defaultOptInAppCatalog
    ) -> [Offer] {
        // An older per-app permission still works. Keep it visible and revocable.
        let previous = enabled.subtracting(apps.map(\.bundleIdentifier)).sorted()
        let catalog = apps + previous.map { SendItAppRule(bundleIdentifier: $0, displayName: $0, isEnabled: true) }
        return catalog.map { Offer(app: $0, isOn: enabled.contains($0.bundleIdentifier)) }
    }

    static func value(
        on enabled: Set<String>, of apps: [SendItAppRule] = SendItTargetPolicy.defaultOptInAppCatalog,
        terminals: Bool = true, language: AppLanguage? = nil
    ) -> String {
        let names = offered(on: enabled, of: apps).filter { $0.isOn }.map { $0.app.displayName }
        if !terminals {
            guard let first = names.first else { return L10n.tr("Off", language: language) }
            if names.count <= 2, names.joined().count <= 30 {
                let selected = language ?? L10n.shared.language
                let list = ListFormatter()
                list.locale = selected.locale
                return selected.inItsDirection(list.string(from: names) ?? names.joined(separator: ", "))
            }
            let short = first.count > 24 ? String(first.prefix(23)) + "…" : first
            return names.count == 1 ? short : "\(short) +\(names.count - 1)"
        }
        guard names.count < 3, enabled.isSubset(of: SendItTargetPolicy.defaultOptInAppCatalog.map(\.bundleIdentifier))
        else { return L10n.mac("In terminals and other apps", language: language) }
        switch names.count {
        case 0: return terminalsTitle(language: language)
        case 1: return L10n.mac("In terminals and %@", names[0], language: language)
        default: return L10n.mac("In terminals, %@ and %@", names[0], names[1], language: language)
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

    /// Whether a new choice is asked about before it counts. The time that
    /// counts already has deleted what it deletes. `isMoreThere`: words are
    /// kept that the list does not show, and "Never" takes those too.
    static func asks(
        _ choice: HistoryRetention,
        insteadOf current: HistoryRetention,
        isMoreThere: Bool,
        dictations: [(agesFrom: Date, isKept: Bool)],
        drafts: [Date]
    ) -> Bool {
        guard choice != current else { return false }
        return choice == .never && isMoreThere || deletes(choice, dictations: dictations, drafts: drafts)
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
    /// Menu shortcuts in `AppCommands` whose modifiers are accepted by the global
    /// shortcut recorder, so binding them would collide while Ramble is in front.
    static func menuShortcuts(language: AppLanguage? = nil) -> [KeyCombination: String] {
        let current = language ?? L10n.shared.language
        var reserved: [KeyCombination: String] = [
            .controlCommandS: L10n.mac("Show or hide the list", language: current),
        ]
        if let voice = VoiceControlSheet.menuTitle(for: current) {
            reserved[.shiftCommandK] = voice
        }
        return reserved
    }

    static func taken(
        _ all: [(row: Setting, keys: KeyCombination?)],
        except own: Setting,
        including extra: [KeyCombination: String] = [:]
    ) -> [KeyCombination: String] {
        var taken = extra
        for (row, keys) in all where row != own {
            if let keys { taken[keys] = row.title }
        }
        return taken
    }

    static func isUsed(_ keys: KeyCombination, in all: [(row: Setting, keys: KeyCombination?)]) -> Bool {
        all.contains { $0.keys == keys }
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

/// The small model that tells voices apart.
enum VoiceModelPlan {
    /// Whether Settings speaks of it. It comes with the speech model, so only a
    /// Mac that has the one and not the other has something to fetch, or
    /// somebody whose voice waits for it.
    static func isShown(_ state: ModelState, hasSpeechModel: Bool, isWaitedFor: Bool) -> Bool {
        switch state {
        case .downloading, .verifying: true
        case .notInstalled, .repairRequired, .failed: hasSpeechModel || isWaitedFor
        case .ready, .deleting: false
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

/// Hint text for the "Learns your lips" Settings row: how many minutes have
/// been learned and whether the personal map is currently in use. Nothing before
/// there is a minute of it.
enum LipLearningWords {
    static func hint(for summary: LearnLipsSummary) -> String? {
        guard summary.learnedMinutes > 0 else { return nil }
        let minutes = String(summary.learnedMinutes)
        if summary.isPersonalMapInUse {
            return L10n.mac("Learned from %@ min · in use", minutes)
        }
        return L10n.mac("Learned from %@ min · not in use yet", minutes)
    }
}

/// A licence as parts that a list can draw one by one: the longest has
/// hundreds of lines.
enum LicenceText {
    /// What `project.yml`, `build-dmg.sh` and `build-lesson-helper.sh` put into the app.
    static let bundledFiles: [(name: String, extension: String)] = [
        ("LICENSE", ""),
        ("NOTICE", ""),
        ("THIRD_PARTY_LICENSES", "md"),
        ("Onest-OFL", "txt"),
        ("eyo-kernel-MIT", "txt"),
        ("ore-NOTICE", "txt"),
        ("Sparkle-LICENSE", "txt"),
        ("Rust-LICENSES", "txt"),
        ("Parakeet-CC-BY-4.0", "txt"),
        ("lessons-LICENSES", "txt"),
        ("CC-BY-SA-4.0", "txt"),
        ("Apache-2.0", "txt"),
        ("MPL-2.0", "txt"),
        ("ODC-By-1.0", "txt"),
    ]

    static func loadAll(in bundle: Bundle = .main) -> [String] {
        bundledFiles.compactMap { name, kind in
            bundle.path(forResource: name, ofType: kind.isEmpty ? nil : kind)
                .flatMap { FileManager.default.contents(atPath: $0) }
                .map { String(decoding: $0, as: UTF8.self) }
        }
    }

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
