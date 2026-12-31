import AppKit
import DictationCore
import RambleDevices
import SwiftUI
import UniformTypeIdentifiers

// The rows about what is kept, who may see it, and what macOS allows.

// MARK: - How long dictations stay

/// Both deleting the list and turning history off clear waiting dictation audio.
private var deletionNotice: String {
    L10n.mac("This deletes saved dictations and their audio, including pinned dictations and audio in Recovered Recordings.")
}

struct KeepRow: View {
    var state: AppState
    /// A choice that would delete something waits for an answer.
    @State private var asked: HistoryRetention?

    /// If the list is empty there is no deletion dialog. Keep the
    /// distinction between history and recovery visible on the row.
    private var recoveryHint: String {
        L10n.mac(
            "If no text came out, the sound can stay until you quit Ramble. Unfinished dictations wait in the menu under Recovered Recordings. Ramble deletes them after 7 days, or when you next open it."
        )
    }

    var body: some View {
        SettingRow(title: Setting.keep.title, hint: hint) {
            ChangeWord(
                value: KeepRule.value(state.historyRetention, limit: state.historyLimit),
                name: Setting.keep.title
            ) {
                ForEach(HistoryRetention.allCases) { choice in
                    Toggle(choice.title, isOn: Binding(
                        get: { state.historyRetention == choice && !hasLimit },
                        set: { _ in choose(choice) }
                    ))
                }
            }
        }
        .confirmationDialog(
            asked == .never ? L10n.tr("Delete all dictations?") : L10n.mac("Delete older dictations?"),
            isPresented: Binding(get: { asked != nil }, set: { if !$0 { asked = nil } }),
            titleVisibility: .visible,
            presenting: asked
        ) { choice in
            Button(L10n.tr("Delete"), role: .destructive) { keep(choice) }
            Button(L10n.tr("Cancel"), role: .cancel) {}
        } message: { choice in
            Text(warning(choice))
        }
    }

    private var hint: String? {
        if state.historyRetention == .never { return recoveryHint }
        guard state.isVoiceLockActive, state.diarizationModelState.isReady else { return nil }
        return L10n.mac("The saved sound can still have other voices in it.")
    }

    /// An earlier version let the person keep a number of dictations. It still
    /// counts until a time is chosen, which takes its place.
    private var hasLimit: Bool { state.historyLimit != DictationHistoryStore.keepAll }

    private func warning(_ choice: HistoryRetention) -> String {
        choice == .never
            ? deletionNotice + " " + recoveryHint
            : L10n.mac("Dictations older than %@ and their audio are removed from this Mac. Pinned ones stay.", choice.title)
    }

    private func choose(_ choice: HistoryRetention) {
        let dictations = state.history.map { (agesFrom: $0.agesFrom, isKept: $0.isKept) }
        let asks = KeepRule.asks(
            choice,
            insteadOf: state.historyRetention,
            // Words can also wait in a copy of a list that was damaged.
            isMoreThere: state.canClearHistory,
            dictations: dictations,
            drafts: state.pendingRecoveryDrafts.map(\.lastCheckpointAt)
        )
        // The same time again changes nothing, only a number of an earlier
        // version goes.
        if asks { asked = choice } else { keep(choice) }
    }

    private func keep(_ choice: HistoryRetention) {
        state.historyRetention = choice
        if hasLimit { state.historyLimit = DictationHistoryStore.keepAll }
    }
}

// MARK: - Everything I have said

/// What can be done with "My dictations on this Mac", shared with Settings search.
enum EverythingChoice: CaseIterable, Sendable {
    case showInFinder
    case export
    case deleteAll

    func title(language: AppLanguage? = nil) -> String {
        switch self {
        case .showInFinder: L10n.tr("Show in Finder", language: language)
        case .export: L10n.tr("Export…", language: language)
        case .deleteAll: L10n.tr("Delete all…", language: language)
        }
    }
}

struct EverythingRow: View {
    var state: AppState
    @State private var asksToDelete = false
    @State private var problem: String?

    var body: some View {
        let errorHint = state.problem(of: .deleteAllHistory)
            ?? (state.historyClearFailed ? L10n.tr("Couldn’t delete your dictations.") : problem)
        SettingRow(title: Setting.everything.title, hint: errorHint ?? (state.canClearHistory ? nil : L10n.mac("Nothing yet"))) {
            if state.isClearingHistory {
                WritingSign().accessibilityLabel(L10n.tr("Working"))
            } else if state.canClearHistory {
                MoreMenu(kind: .quiet, name: Setting.everything.title) {
                    Button(EverythingChoice.showInFinder.title()) { state.revealHistoryAudio() }
                        .disabled(state.history.isEmpty)
                    Button(EverythingChoice.export.title(), action: export)
                        .disabled(!state.history.contains { !$0.text.isEmpty })
                }
                Button(EverythingChoice.deleteAll.title()) { asksToDelete = true }.buttonStyle(.pill)
            }
        }
        // What was not deleted, the app says itself.
        .saysAloud(problem)
        .confirmationDialog(
            L10n.tr("Delete all dictations?"), isPresented: $asksToDelete, titleVisibility: .visible
        ) {
            Button(L10n.tr("Delete all"), role: .destructive) {
                state.clearHistory()
                problem = nil
            }
            Button(L10n.tr("Cancel"), role: .cancel) {}
        } message: {
            Text([deletionNotice, whatStays].joined(separator: " "))
        }
    }

    private var whatStays: String {
        state.lessons != nil || state.personalModel.directory != nil
            ? L10n.mac("Deleting them doesn’t touch your recordings, files, word count, dictionary or voice. What Ramble learned from your dictations stays too.")
            : L10n.mac("Deleting them doesn’t touch your recordings, files, word count, dictionary or voice.")
    }

    private func export() {
        guard let text = state.dictationsAsMarkdown() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = MarkdownExport.fileNameForAll()
        panel.canCreateDirectories = true
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try Data(text.utf8).write(to: url, options: .atomic)
                problem = nil
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}

// MARK: - What macOS allows

struct PermissionsRow: View {
    var state: AppState
    @State private var asksToRepair = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingRow(title: Setting.permissions.title, hint: hint) { EmptyView() }
            // What is allowed needs no line of its own.
            if !state.microphoneGranted {
                PermissionLine(
                    status: microphone,
                    act: state.microphoneRefused ? state.openMicrophoneSettings : state.requestMicrophone
                )
            }
            if state.accessibilityState != .granted {
                PermissionLine(status: typing, act: allowTyping)
                repairs
            }
            if PermissionsPlan.needsPerson(state.systemAudioPermission) {
                PermissionLine(
                    status: PermissionStatus.systemAudio(mode: state.systemAudioPermission),
                    act: state.performSystemAudioAction
                )
            }
        }
        .task { state.refreshPermissions() }
        .confirmationDialog(
            L10n.tr("Repair Accessibility access?"), isPresented: $asksToRepair, titleVisibility: .visible
        ) {
            Button(L10n.tr("Reset Ramble’s access and relaunch"), role: .destructive) { state.repairAccessibility() }
            Button(L10n.tr("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.tr("macOS will remove only Ramble’s Accessibility entries. After the relaunch you will need to grant access again."))
        }
    }

    private var isAllowed: Bool {
        PermissionsPlan.isAllowed(
            microphone: state.microphoneGranted, typing: state.accessibilityState, sound: state.systemAudioPermission
        )
    }

    private var hint: String {
        guard isAllowed else { return L10n.mac("Something is missing") }
        return switch state.systemAudioPermission {
        case .notChecked: L10n.mac("You can dictate. macOS asks once more when you first record.")
        case .unsupported: L10n.tr("Recording what you hear needs macOS 14.2 or later. Everything else works.")
        case .declined, .unheard, .working: L10n.tr("Allowed")
        }
    }

    private var microphone: PermissionStatus {
        PermissionStatus.microphone(
            granted: state.microphoneGranted,
            refused: state.microphoneRefused,
            detail: L10n.tr("Hears your voice during dictation and recordings you start.")
        )
    }

    private var typing: PermissionStatus {
        PermissionStatus.accessibility(
            state: state.accessibilityState,
            detail: L10n.tr("Notices your dictation key and types the finished text at your cursor."),
            returnedWithoutGrant: state.accessibilityReturnedWithoutGrant
        )
    }

    /// The way out when System Settings shows Ramble switched on and the Mac
    /// still does not trust it.
    @ViewBuilder
    private var repairs: some View {
        if case .failed = state.accessibilityState {
            HStack(spacing: 8) {
                Button(L10n.tr("Show in Finder")) { state.revealApplicationForAccessibility() }.buttonStyle(.pill)
                Button(L10n.tr("Open System Settings")) { state.openAccessibilitySettings() }.buttonStyle(.pill)
            }
            .padding(.leading, PermissionLine.inset)
            .padding(.vertical, 8)
        }
        if AccessibilityRepairLink.isShown(
            state: state.accessibilityState, returnedWithoutGrant: state.accessibilityReturnedWithoutGrant
        ) {
            // The repair starts the app again, and a download would begin anew.
            let isPossible = AccessibilityRepairLink.isEnabled(modelState: state.modelState)
            HStack(spacing: 12) {
                Button(L10n.tr("Already on? Repair")) { asksToRepair = true }
                    .buttonStyle(.pill)
                    .disabled(!isPossible)
                    .accessibilityHint(L10n.tr("Removes Ramble’s old Accessibility entry and relaunches the app."))
                if !isPossible {
                    Text(L10n.tr("Available once the model has downloaded."))
                        .written(WindowType.small, Bauspiel.Palette.secondary)
                }
            }
            .padding(.leading, PermissionLine.inset)
            .padding(.vertical, 8)
        }
    }

    private func allowTyping() {
        switch state.accessibilityState {
        case .denied: state.requestAccessibility()
        case .waitingForSettings: state.openAccessibilitySettings()
        case .failed: asksToRepair = true
        case .repairing, .granted: break
        }
    }
}

/// One permission that waits for the person: what it is for, and the button.
private struct PermissionLine: View {
    static let inset: CGFloat = 20

    let status: PermissionStatus
    let act: () -> Void

    var body: some View {
        SettingRow(title: status.title, hint: status.detail) {
            if let title = status.actionTitle {
                Button(title, action: act)
                    .buttonStyle(.pill)
                    .accessibilityLabel(status.actionAccessibilityLabel ?? title)
            } else {
                RowFact(status.accessibilityValue)
            }
        }
        .padding(.leading, Self.inset)
    }
}

// MARK: - My devices

/// Items in the "My devices" row and menu, shared with Settings search.
enum DevicesChoice: CaseIterable, Sendable {
    case add
    case addNearby
    case show

    func title(language: AppLanguage? = nil) -> String {
        switch self {
        case .add: L10n.tr("Add a device", language: language)
        case .addNearby: L10n.mac("Add a device nearby…", language: language)
        case .show: L10n.mac("Show my devices…", language: language)
        }
    }
}

struct DevicesRow: View {
    var state: AppState
    @State private var isOpen = false

    var body: some View {
        if let devices = state.devices {
            row(devices)
        } else {
            SettingRow(title: Setting.devices.title, hint: L10n.tr("Unavailable on this Mac")) { EmptyView() }
        }
    }

    private func row(_ devices: Devices) -> some View {
        let known = devices.view.devices
        return SettingRow(title: Setting.devices.title, hint: hint(devices)) {
            if known.isEmpty {
                Button(DevicesChoice.add.title()) { add(devices) }.buttonStyle(.pill)
            } else {
                ChangeWord(value: VoiceNames.value(known.map(\.name)), name: Setting.devices.title) {
                    Button(DevicesChoice.addNearby.title()) { add(devices) }
                    Button(DevicesChoice.show.title()) { isOpen = true }
                    Divider()
                    ForEach(known) { device in
                        Button(L10n.mac("Remove %@", device.name)) { devices.tell(.forget(id: device.id)) }
                    }
                }
            }
        }
        // Another device asks to compare the numbers: the question is in the
        // sheet.
        .onChange(of: devices.view.asking != nil, initial: true) { _, isAsked in
            if isAsked { isOpen = true }
        }
        .sheet(isPresented: $isOpen, onDismiss: { devices.tell(.adding(false)) }) {
            SettingsSheet(title: Setting.devices.title) {
                DevicesCard(view: devices.view, isRefused: devices.isRefused, tell: devices.tell)
            }
        }
        // This Mac says its name to others only while the page is open.
        .onDisappear { devices.tell(.adding(false)) }
    }

    private func hint(_ devices: Devices) -> String {
        devices.isRefused && !devices.view.devices.isEmpty
            ? L10n.tr("Allow Ramble to use your local network in Settings.")
            : L10n.mac("Share your dictionary and word count between your devices, without the internet.")
    }

    private func add(_ devices: Devices) {
        devices.tell(.adding(true))
        isOpen = true
    }
}
