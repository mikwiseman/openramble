import AppKit
import DictationCore
import SwiftUI

/// Menu in the menu bar — the entire application interface at rest.
///
/// Lives separately from the entry point intentionally: `OpenRambleApp.swift`
/// is not compiled into the test target (it holds `@main`), and everything a
/// person sees here must be checked.
///
/// Which rows appear when is decided by `MenuSections`, a pure type with its
/// own tests; this view only knows how each row looks and what it calls.
/// The rows are words without pictures: the only sign beside them is the tick.
struct MenuContent: View {
    var state: AppState
    let show: @MainActor (WindowRequest) -> Void

    var body: some View {
        let isTypingProtected = state.currentTypingProtection.isOn
        let sections = MenuSections.sections(for: state, isTypingProtected: isTypingProtected)

        ForEach(Array(sections.enumerated()), id: \.offset) { index, section in
            if index > 0 { Divider() }
            ForEach(Array(section.enumerated()), id: \.offset) { _, row in
                rowView(row, isTypingProtected: isTypingProtected)
            }
        }
    }

    @ViewBuilder
    private func rowView(_ row: MenuRow, isTypingProtected: Bool) -> some View {
        switch row {
        case .statusLine:
            Text(
                MenuBarStatus.statusLine(
                    state: state.isRamblePaused ? .listening : state.menuBarState,
                    isDictationReady: state.isDictationReady,
                    isHandsFreeActive: state.isHandsFreeActive,
                    isPaused: state.isRamblePaused,
                    hotkeyTitle: state.hotkey.titleInSentence,
                    waitingLine: state.waitingWords?.menuLine(key: state.hotkey.shortTitle),
                    voiceLockActive: state.isVoiceLockActive,
                    isTypingProtected: isTypingProtected
                )
            )

        case .voiceUpgrade:
            voiceUpgradeRow

        case .stopAndInsert:
            Button(L10n.tr("Stop and insert")) { state.finishCurrentDictation() }

        case .cancelDictation:
            // Not destructive: red is your voice, and cancelling loses nothing
            // the person meant to keep.
            Button(L10n.tr("Cancel dictation")) { state.cancelCurrentDictation() }

        case .setupHints:
            setupHints

        case .finishSetup:
            Button(L10n.tr("Finish setup…")) {
                state.openOnboardingSetup()
                show(.page(.welcome))
            }

        case let .take(index):
            let takes = state.menuTakes
            if takes.indices.contains(index) {
                // One row with no quoted words: click pastes the dictation that waits,
                // Option-click copies it. It isn't always the last one.
                let paste = index == 0 ? L10n.tr("Paste last dictation") : L10n.tr("Paste")
                Button(paste) {
                    if NSEvent.modifierFlags.contains(.option) {
                        state.copyTake(at: index)
                    } else {
                        state.pasteTake(at: index)
                    }
                }
                .shortcutColumn(index == 0 ? state.lastTakeShortcut : nil)
                .optionAlternate {
                    Button(index == 0 ? L10n.tr("Copy last dictation") : L10n.tr("Copy")) { state.copyTake(at: index) }
                }
                .disabled(state.dictationState != .idle)
                .accessibilityLabel(paste)
                .accessibilityHint(
                    state.dictationState != .idle ? L10n.tr("Finish or cancel the current dictation first")
                        : index == 0 ? L10n.tr("Pastes the last dictation into the app in front. Hold Option to copy it instead.")
                        : ""
                )
            }

        case .revealRecoveredRecordings:
            Button(
                state.recordingRecoveryStorageFaulted
                    ? L10n.tr("Recovery is off: show files…")
                    : L10n.tr("Recovered Recordings (%@)…", String(describing: state.recoveredRecordingCount))
            ) {
                state.revealRecoveredRecordings()
            }

        case .recordingLine:
            switch state.meetingState {
            case .starting: Text(L10n.tr("Starting recording"))
            case .stopping: Text(L10n.tr("Saving recording"))
            case .idle, .recording, .paused:
                Text(MenuBarStatus.recordingLine(
                    isPaused: state.meetingState == .paused,
                    duration: state.liveDuration,
                    isDegraded: state.liveCaptureHealth.marksRecordingDegraded,
                    microphoneMissing: state.liveMicrophoneHealth.marksRecordingDegraded
                ))
            }

        case .startRecording:
            Button(L10n.tr("Record")) { state.startRecording() }
                .shortcutColumn(state.recordingShortcut)
                .accessibilityHint(
                    state.systemAudioMode == .enabled
                        ? L10n.tr("Records you and this Mac’s sound until you stop")
                        : L10n.tr("Records your microphone until you stop")
                )

        case .copyLast:
            // Without the words themselves: a menu is open in front of others.
            Button(L10n.tr("Copy last dictation")) { state.copyLastDictation() }
                .disabled(state.lastWordsToCopy == nil)

        case .microphonePicker:
            MicrophoneMenu(state: state)

        case let .turn(one):
            Toggle(one.title(), isOn: isOn(one))

        case .recoverDrafts:
            Button(L10n.tr("Restore an unfinished dictation")) {
                if let draft = state.pendingRecoveryDrafts.first {
                    state.restoreRecoveryDraft(draft)
                }
            }

        case .pauseRecording:
            Button(L10n.tr("Pause recording")) { state.pauseRecording() }

        case .resumeRecording:
            Button(L10n.tr("Resume recording")) { state.resumeRecording() }

        case .markMoment:
            Button(L10n.mac("Bookmark this moment")) { state.dropMomentFlag() }
                .shortcutColumn(state.momentFlagShortcut)

        case .stopRecording:
            Button(L10n.tr("Stop recording")) { state.stopRecording() }
                .shortcutColumn(state.recordingShortcut)
                .accessibilityHint(L10n.tr("Ends the recording and keeps it"))

        case .openRamble:
            // No shortcut here: one printed in this menu works from any app,
            // and there is none that opens the window.
            Button(L10n.mac("Open Ramble")) { show(.asItIs) }

        case .settings:
            Button(L10n.tr("Settings…")) { show(whereSetupIs) }

        case .quit:
            // The one key here that works only while this menu is open or
            // Ramble is in front: every Mac menu prints it beside Quit.
            Button(L10n.mac("Quit")) { NSApplication.shared.terminate(nil) }
                .keyboardShortcut("q", modifiers: .command)
        }
    }

    private var whereSetupIs: WindowRequest {
        .setup(microphoneGranted: state.microphoneGranted, accessibilityGranted: state.accessibilityGranted)
    }

    /// The tick is there only when it is true. Where something comes first, a
    /// voice to teach or a camera to allow, the window opens at it.
    private func isOn(_ one: MainSwitch) -> Binding<Bool> {
        Binding {
            state.isOn(one)
        } set: { on in
            if let first = state.turnFromTheMenu(one, on: on) { show(first) }
        }
    }

    @ViewBuilder
    private var setupHints: some View {
        if !state.accessibilityGranted {
            switch state.accessibilityState {
            case .denied:
                Button(L10n.tr("Allow typing…")) { state.requestAccessibility() }
            case .waitingForSettings:
                Button(L10n.tr("Open Accessibility settings")) { state.openAccessibilitySettings() }
            case .failed:
                Text(L10n.tr("Accessibility access needs repair"))
            case .repairing:
                Text(L10n.tr("Repairing Accessibility access"))
            case .granted:
                EmptyView()
            }
        }
        if !state.microphoneGranted {
            if state.microphoneRefused {
                Button(L10n.tr("Open System Settings")) { state.openMicrophoneSettings() }
            } else {
                Button(L10n.tr("Allow microphone…")) { state.requestMicrophone() }
            }
        }
        // Via the same type as both screens. Previously, the menu knew one
        // boolean about the model and suggested "Download" even mid-download —
        // the click went nowhere while the first line said "Setup needed"
        // without even mentioning the running download.
        // The remaining volume is passed in, not defaulted: the button must
        // name the actual download (~103 MB after an update), not always the
        // full 586 MB — people decide about hotel Wi-Fi with this number.
        let model = ModelStatus.make(
            state: state.modelState,
            preparation: state.enginePreparation,
            place: .settings,
            downloadMegabytes: state.remainingDownloadMegabytes,
            isEngineReady: state.isEngineReady,
            isPreparingEngine: state.isPreparingEngine
        )
        // What to say, and whether to say anything, is the card type's decision
        // — see `ModelStatus.setupLine`. The menu used to answer that question
        // a second time and reached a different answer than the card standing
        // next to it.
        if let line = model.setupLine {
            Text(line)

            ForEach(model.actions.filter { $0 != .delete }, id: \.self) { action in
                Button(model.title(for: action)) {
                    switch action {
                    case .install, .upgrade, .retry, .repair: state.installModel()
                    case .cancel: state.cancelModelInstall()
                    case .delete, .keyboardSettings: break
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var voiceUpgradeRow: some View {
        if let cue = state.voiceUpgradeMenuCue {
            switch cue {
            case .available(let title), .updating(let title, _):
                // To the row that has the button: Home shows one need at a time,
                // and it may be another one.
                Button(title) { show(.setting(.speechModel)) }
            case .failed(let title):
                Button(title) { state.installModel() }
            }
        }
    }
}

/// The microphones of this Mac. The system is asked when the menu is first
/// opened, and then when one is plugged in or taken out: nobody waits for it
/// each time the menu changes.
private struct MicrophoneMenu: View {
    var state: AppState
    @State private var microphones = Microphones()

    var body: some View {
        Menu(L10n.tr("Microphone")) {
            Picker(L10n.tr("Microphone"), selection: state.binding(\.inputDeviceUID)) {
                Text(L10n.tr("System default")).tag(String?.none)
                ForEach(all) { device in
                    Text(device.name).tag(String?.some(device.uid))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        .accessibilityValue(microphones.name ?? state.activeMicrophoneDisplayName)
        .onAppear { microphones.start(for: state) }
        .onChange(of: state.inputDeviceUID) { microphones.ask() }
    }

    private var all: [AudioInputDevice] {
        microphones.all.isEmpty ? state.availableInputDevices : microphones.all
    }
}

extension View {
    /// Show a global shortcut where a menu shows shortcuts: in its own
    /// column, right-aligned and dimmed.
    ///
    /// The chord itself is a Carbon hot key and works from any app. This
    /// only prints it, and lets the same keys work while the menu is open.
    /// A chord the menu cannot print leaves the row without one; Settings
    /// still shows it.
    @ViewBuilder
    func shortcutColumn(_ shortcut: KeyCombination?) -> some View {
        if let key = shortcut?.menuShortcut {
            keyboardShortcut(key)
        } else {
            self
        }
    }

    /// What the row becomes while Option is held. Before macOS 15 a menu row
    /// has no alternate, and the row's own action asks for the modifier.
    @ViewBuilder
    func optionAlternate<Alternate: View>(@ViewBuilder _ alternate: () -> Alternate) -> some View {
        if #available(macOS 15.0, *) {
            modifierKeyAlternate(.option, alternate)
        } else {
            self
        }
    }
}

extension MenuSections {
    /// The rows for the app as it is now: the one place the menu reads its
    /// inputs, so a test can check the real wiring.
    @MainActor
    static func sections(for state: AppState, isTypingProtected: Bool? = nil) -> [[MenuRow]] {
        sections(
            state: state.dictationState,
            isDictationReady: state.isDictationReady,
            wordsAreWaiting: state.waitingWords != nil,
            recoveryStorageFaulted: state.recordingRecoveryStorageFaulted,
            recoveredRecordings: state.recoveredRecordingCount,
            takes: state.menuTakes.count,
            take: state.menuTake,
            recordingState: state.meetingState,
            hasVoiceUpgrade: state.voiceUpgradeMenuCue != nil,
            switches: MainSwitch.allCases.filter { state.has($0) },
            pendingRecoveryDrafts: state.pendingRecoveryDrafts.count,
            isTypingProtected: isTypingProtected ?? state.currentTypingProtection.isOn
        )
    }
}
