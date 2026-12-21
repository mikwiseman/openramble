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
struct MenuContent: View {
    @ObservedObject var state: AppState
    let showOnboarding: () -> Void
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let sections = MenuSections.sections(for: state)

        ForEach(Array(sections.enumerated()), id: \.offset) { index, section in
            if index > 0 { Divider() }
            ForEach(Array(section.enumerated()), id: \.offset) { _, row in
                rowView(row)
            }
        }
    }

    @ViewBuilder
    private func rowView(_ row: MenuRow) -> some View {
        switch row {
        case .statusLine:
            Text(
                MenuBarStatus.statusLine(
                    state: state.dictationState,
                    isDictationReady: state.isDictationReady,
                    isHandsFreeActive: state.isHandsFreeActive,
                    hotkeyTitle: state.hotkey.title,
                    waitingReason: state.waitingWords?.reason(key: state.hotkey.shortTitle),
                    voiceLockActive: state.isVoiceLockActiveForCurrentMicrophone,
                    ghostModeActive: state.ghostModeEnabled
                )
            )

        case .voiceUpgrade:
            voiceUpgradeRow

        case .stopAndInsert:
            Button { state.finishCurrentDictation() } label: {
                MenuLabel(L10n.tr("Stop and insert"), symbol: "checkmark.circle")
            }

        case .cancelDictation:
            // Not destructive: red is your voice, and cancelling loses nothing
            // the person meant to keep.
            Button {
                state.cancelCurrentDictation()
            } label: {
                Self.label(L10n.tr("Cancel dictation"), asset: "ic-close-16")
            }

        case .setupHints:
            setupHints

        case .finishSetup:
            Button {
                showOnboarding()
                state.openOnboardingSetup()
                openWindow(id: "onboarding")
                // Activation alone is not enough — the window does not exist
                // yet at this point and would open behind whatever the person
                // was working in. See `WindowFronting`.
                WindowFronting.raiseOpenedWindow(id: "onboarding")
            } label: {
                MenuLabel(L10n.tr("Finish setup…"), symbol: "checklist")
            }

        case let .take(index):
            let takes = state.menuTakes
            if takes.indices.contains(index) {
                // One row with no quoted words: click pastes the last dictation,
                // Option-click copies it.
                Button {
                    if NSEvent.modifierFlags.contains(.option) {
                        state.copyTake(at: index)
                    } else {
                        state.pasteTake(at: index)
                    }
                } label: {
                    Text(L10n.tr("Paste last dictation"))
                }
                .shortcutColumn(index == 0 ? state.lastTakeShortcut : nil)
                .optionAlternate {
                    Button(L10n.tr("Copy last dictation")) { state.copyTake(at: index) }
                }
                .disabled(state.dictationState != .idle)
                .accessibilityLabel(L10n.tr("Paste last dictation"))
                .accessibilityHint(
                    state.dictationState == .idle
                        ? L10n.tr("Pastes the last dictation into the app in front. Hold Option to copy it instead.")
                        : L10n.tr("Finish or cancel the current dictation first")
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
            Button { state.startRecording() } label: {
                MenuLabel(L10n.tr("Start recording"), symbol: "record.circle")
            }
            .shortcutColumn(state.recordingShortcut)
            .accessibilityHint(
                state.systemAudioMode == .enabled
                    ? L10n.tr("Records you and the other side until you stop")
                    : L10n.tr("Records your microphone until you stop")
            )

        case .startScreenRecording:
            Button {
                state.prepareScreenRecording()
            } label: {
                Self.label(L10n.tr("Record screen…"), asset: "il-screen-16")
            }
            .shortcutColumn(state.screenRecordingShortcut)
            .accessibilityHint(L10n.tr("Opens screen recording choices"))

        case .microphonePicker:
            Menu {
                Picker(L10n.tr("Microphone"), selection: $state.inputDeviceUID) {
                    Text(L10n.tr("System default")).tag(String?.none)
                    ForEach(state.availableInputDevices) { device in
                        Text(device.name).tag(String?.some(device.uid))
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                // The one being heard now, by name: a wrong input is the
                // usual reason a take comes out empty.
                Self.label(state.activeMicrophoneDisplayName, asset: "il-microphone-16")
            }
            .accessibilityLabel(L10n.tr("Microphone"))
            .accessibilityValue(state.activeMicrophoneDisplayName)

        case .voicePicker:
            Menu {
                Picker(L10n.tr("Voice Lock"), selection: writesOnlyMe) {
                    Text(L10n.mac("Only me")).tag(true)
                    Text(L10n.mac("Everyone here")).tag(false)
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                if state.isVoiceLockActiveForCurrentMicrophone {
                    Self.label(L10n.mac("Only me"), asset: "il-voice-lock-16")
                } else {
                    Self.label(L10n.mac("Everyone here"), asset: "il-voice-lock-open-16")
                }
            }
            .disabled(state.dictationState != .idle || (!state.isDiarizationModelAvailable && !state.voiceLockEnabled))
            .accessibilityLabel(L10n.tr("Voice Lock"))
            .accessibilityValue(
                state.isVoiceLockActiveForCurrentMicrophone ? L10n.mac("Only me") : L10n.mac("Everyone here")
            )

        case .recoverDrafts:
            Button {
                if let draft = state.pendingRecoveryDrafts.first {
                    state.restoreRecoveryDraft(draft)
                }
            } label: {
                MenuLabel(
                    L10n.tr("Recover interrupted draft (%@)", String(describing: state.pendingRecoveryDrafts.count)),
                    symbol: "arrow.uturn.backward.circle"
                )
            }

        case .continueLastTake:
            Button {
                state.beginContinueLastTake()
            } label: {
                MenuLabel(L10n.tr("Continue last take"), symbol: "plus.bubble")
            }
            .disabled(state.dictationState != .idle)

        case .whisperMode:
            Toggle(isOn: $state.whisperModeEnabled) {
                MenuLabel(L10n.tr("Whisper Mode"), symbol: "waveform.path.ecg")
            }

        case .ghostMode:
            Toggle(isOn: $state.ghostModeEnabled) {
                MenuLabel(
                    state.ghostModeEnabled ? L10n.tr("Ghost Mode (0 B saved)") : L10n.tr("Ghost Mode"),
                    symbol: "eye.slash"
                )
            }

        case .pinTargetApp:
            if let pinned = state.pinnedTargetApp {
                Button {
                    state.unpinTargetApplication()
                } label: {
                    MenuLabel(L10n.tr("Unpin target (%@)", pinned.displayName), symbol: "pin.slash")
                }
            } else {
                Button {
                    state.pinFrontmostApplication()
                } label: {
                    MenuLabel(L10n.tr("Pin target app"), symbol: "pin")
                }
            }

        case .rambleStats:
            Button {
                state.showsStatsSheet = true
                openWindow(id: RecordingsWindow.windowID)
                WindowFronting.raiseOpenedWindow(id: RecordingsWindow.windowID)
            } label: {
                MenuLabel(L10n.tr("Ramble Stats…"), symbol: "chart.bar.xaxis")
            }

        case .pauseRecording:
            Button { state.pauseRecording() } label: {
                Self.label(L10n.tr("Pause recording"), asset: "il-pause-16")
            }

        case .resumeRecording:
            Button { state.resumeRecording() } label: {
                Self.label(L10n.tr("Resume recording"), asset: "il-play-16")
            }

        case .stopRecording:
            Button { state.stopRecording() } label: {
                Self.label(L10n.tr("Stop recording"), asset: "sg-stop-mono-16")
            }
            .shortcutColumn(state.recordingShortcut)
            .accessibilityHint(L10n.tr("Ends the recording and keeps it"))

        case .openRecordings:
            Button {
                openWindow(id: RecordingsWindow.windowID)
                WindowFronting.raiseOpenedWindow(id: RecordingsWindow.windowID)
            } label: {
                Self.label(L10n.mac("History"), asset: "il-history-16")
            }
            // No shortcut here or on the two rows below. A shortcut printed in
            // this menu is one that works from any app, and ⌘R, ⌘, and ⌘Q
            // work only while an OpenRamble window is in front, where ⌘, and
            // ⌘Q still do.

        case .settings:
            Button {
                openWindow(id: "settings")
                // The Settings window is created after this action returns, so
                // it has to be raised once it exists. See `WindowFronting`.
                WindowFronting.raiseOpenedWindow(id: "settings")
            } label: {
                Self.label(L10n.tr("Settings…"), asset: "il-settings-16")
            }

        case .quit:
            Button { NSApplication.shared.terminate(nil) } label: {
                MenuLabel(L10n.tr("Quit Ramble"), symbol: "power")
            }
        }
    }

    /// "Only me" is said only when it is true for the microphone in use. Chosen
    /// before Ramble knows the voice there, it opens the page that teaches it.
    private var writesOnlyMe: Binding<Bool> {
        Binding {
            state.isVoiceLockActiveForCurrentMicrophone
        } set: { onlyMe in
            guard state.writeOnlyMe(onlyMe) else { return }
            state.showsHistoryVoiceTeaching = true
            openWindow(id: RecordingsWindow.windowID)
            WindowFronting.raiseOpenedWindow(id: RecordingsWindow.windowID)
        }
    }

    /// A row with the family's drawing, one colour, as the menu draws text.
    static func label(_ title: String, asset: String) -> some View {
        Label {
            Text(title)
        } icon: {
            Image(asset, bundle: .app)
                .renderingMode(.template)
        }
    }

    /// The take's first words on one line, short enough for a menu.
    static func firstWords(of text: String) -> String {
        let singleLine = text
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard singleLine.count > 44 else { return singleLine }
        return String(singleLine.prefix(43)) + "…"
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
            Button(L10n.tr("Allow microphone…")) { state.requestMicrophone() }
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
            case .available(let title):
                Button {
                    state.presentVoiceUpgradeOffer()
                    openWindow(id: VoiceUpgradeView.windowID)
                    WindowFronting.raiseOpenedWindow(id: VoiceUpgradeView.windowID)
                } label: {
                    MenuLabel(title, symbol: "sparkles")
                }
            case .updating(let title, _):
                Button {
                    state.openSetupSettings()
                    openWindow(id: "settings")
                    WindowFronting.raiseOpenedWindow(id: "settings")
                } label: {
                    Self.label(title, asset: "il-download-16")
                }
            case .failed(let title):
                Button {
                    state.installModel()
                } label: {
                    Self.label(title, asset: "sg-need-mono-16")
                }
            }
        }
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
    static func sections(for state: AppState) -> [[MenuRow]] {
        sections(
            state: state.dictationState,
            isDictationReady: state.isDictationReady,
            wordsAreWaiting: state.waitingWords != nil,
            recoveryStorageFaulted: state.recordingRecoveryStorageFaulted,
            takes: state.menuTakes.count,
            recordingState: state.meetingState,
            hasVoiceUpgrade: state.voiceUpgradeMenuCue != nil,
            canTellVoicesApart: state.diarizationModelState.isReady,
            pendingRecoveryDrafts: state.pendingRecoveryDrafts.count,
            canContinueLastTake: state.latestContinuableEntry != nil,
            includeQuickModes: true
        )
    }
}
