import AppKit
import CoreImage.CIFilterBuiltins
import DictationCore
import LocalASR
import SwiftUI
import UniformTypeIdentifiers

/// Seven settings panes share the native sidebar.
struct SettingsView: View {
    @ObservedObject var state: AppState
    @State private var pane: Pane

    init(state: AppState, pane: Pane = .general) {
        self.state = state
        _pane = State(initialValue: pane)
    }

    enum Pane: String, CaseIterable, Identifiable {
        case general, voiceLock, dictionary, shortcuts, integrations, privacy, about
        var id: Self { self }

        var title: String {
            switch self {
            case .general: return L10n.tr("General")
            case .voiceLock: return L10n.tr("Voice Lock")
            case .dictionary: return L10n.tr("Dictionary")
            case .shortcuts: return L10n.tr("Shortcuts")
            case .integrations: return L10n.tr("Integrations")
            case .privacy: return L10n.tr("Privacy")
            case .about: return L10n.tr("About")
            }
        }

        var symbol: String {
            switch self {
            case .general: return "gearshape"
            case .voiceLock: return "voice-lock"
            case .dictionary: return "character.book.closed"
            case .shortcuts: return "keyboard"
            case .integrations: return "checklist"
            case .privacy: return "eye.slash"
            case .about: return "info.circle"
            }
        }
    }

    var body: some View {
        NavigationSplitView {
            List(Pane.allCases, selection: $pane) { candidate in
                HStack(spacing: 10) {
                    ToolIcon(symbol: candidate.symbol)
                    Text(candidate.title).lineLimit(2)
                }
                .padding(.vertical, 5)
                .tag(candidate)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 156, ideal: 185, max: 240)
        } detail: {
            detail
                .background { NeutralSurface() }
        }
        .frame(minWidth: 680, idealWidth: 930, minHeight: 540, idealHeight: 650)
        .tint(Bauspiel.Palette.ink)
            .navigationTitle(L10n.tr("Settings"))
            .modifier(WithoutToolbarTitle())
            .onChange(of: state.requestedSettingsPane, initial: true) { _, requested in
                guard let requested else { return }
                pane = requested
                state.requestedSettingsPane = nil
            }
    }

    @ViewBuilder
    private var detail: some View {
        switch pane {
        case .general:
            GeneralSettings(state: state) {
                pane = (!state.microphoneGranted || !state.accessibilityGranted) ? .privacy : .about
            }
        case .voiceLock:
            VoiceLockSettings(state: state)
        case .dictionary:
            DictionarySettings(state: state)
        case .shortcuts:
            ShortcutsSettings(state: state)
        case .integrations:
            IntegrationsSettings(state: state)
        case .privacy:
            PrivacySettings(state: state)
        case .about:
            AboutView(
                state: state,
                updater: state.updater,
                restartOnboarding: state.startOnboardingReplay
            )
        }
    }
}

// MARK: - General

/// Two tactile hardware instrument cards at the top (the dictation key and the
/// active microphone), followed by calm elevated grouped sections.
private struct GeneralSettings: View {
    @AppStorage(RambleAppearance.key) private var appearance: RambleAppearance = .system
    @ObservedObject var state: AppState
    let showSetup: () -> Void
    @State private var isMicHovered = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        BlockPage {
            if let waiting = SetupBlock.reason(for: state) {
                SetupBlock(reason: waiting, action: showSetup)
            }

            HStack(alignment: .top, spacing: 16) {
                keyBlock
                microphoneBlock
            }
            .fixedSize(horizontal: false, vertical: true)

            BlockSection(L10n.tr("Dictation")) {
                toggleRow(
                    L10n.tr("Show words while I talk"),
                    symbol: "text.bubble",
                    hint: L10n.tr("This dictation’s words, as you say them."),
                    isOn: $state.showsLivePreview,
                    default: SettingsDefaults.showsLivePreview
                )
                BlockDivider(inset: 54)
                toggleRow(
                    L10n.tr("Add a space after each dictation"),
                    symbol: "space",
                    hint: L10n.tr("Keeps the next dictation from running into the last word."),
                    isOn: $state.appendsTrailingSpace,
                    default: SettingsDefaults.appendsTrailingSpace
                )
                BlockDivider(inset: 54)
                toggleRow(
                    L10n.tr("Finish hands-free dictation on silence"),
                    symbol: "waveform.badge.mic",
                    hint: L10n.tr("Only in hands-free mode. While you hold the key, a pause is never treated as the end."),
                    isOn: $state.stopsOnSilence,
                    default: SettingsDefaults.stopsOnSilence
                )
                BlockDivider(inset: 54)
                toggleRow(
                    L10n.tr("Play a sound when something needs you"),
                    symbol: "speaker.wave.2",
                    hint: L10n.tr("A quiet tone when the text didn't reach the field or nothing was recognized. A dictation that works stays silent."),
                    isOn: $state.soundsEnabled,
                    default: SettingsDefaults.soundsEnabled
                )
                BlockDivider(inset: 54)
                BlockRow(
                    title: L10n.tr("Dictation panel"),
                    symbol: "macwindow",
                    isChanged: state.overlayPlacement != SettingsDefaults.overlayPlacement,
                    revert: { state.overlayPlacement = SettingsDefaults.overlayPlacement }
                ) {
                    Picker("", selection: $state.overlayPlacement) {
                        ForEach(DictationOverlayPlacement.allCases) { placement in
                            Text(placement.title).tag(placement)
                        }
                    }
                    .labelsHidden()
                    .accessibilityLabel(L10n.tr("Dictation panel"))
                    .accessibilityHint(L10n.tr("Places dictation feedback at the top, under the notch, or at the bottom of the active screen"))
                }
            }

            appModesSection

            BlockSection(
                L10n.tr("Audio & capture"),
                footer: L10n.tr("Keeps Bluetooth headphones in stereo A2DP, pauses local playback only when Ramble paused it, buffers 400 ms before key-down, and boosts quiet whispered speech locally.")
            ) {
                toggleRow(
                    L10n.tr("Protect Bluetooth audio (A2DP)"),
                    symbol: "airpodspro",
                    hint: L10n.tr("Prefer MacBook or USB microphone while Bluetooth headphones stay in stereo A2DP."),
                    isOn: $state.protectBluetoothA2DP,
                    default: SettingsDefaults.protectBluetoothA2DP
                )
                BlockDivider(inset: 54)
                toggleRow(
                    L10n.tr("Auto-pause media while dictating"),
                    symbol: "playpause",
                    hint: L10n.tr("Pauses local media when dictation starts and resumes only what Ramble paused."),
                    isOn: $state.autoPauseMedia,
                    default: SettingsDefaults.autoPauseMedia
                )
                BlockDivider(inset: 54)
                toggleRow(
                    L10n.tr("400 ms pre-roll buffer"),
                    symbol: "waveform.and.magnifyingglass",
                    hint: L10n.tr("Captures 400 ms leading audio so first syllables are never clipped."),
                    isOn: $state.preRollEnabled,
                    default: SettingsDefaults.preRollEnabled
                )
                BlockDivider(inset: 54)
                toggleRow(
                    L10n.tr("Whisper Mode"),
                    symbol: "waveform.path.ecg",
                    hint: L10n.tr("Raises sensitivity and local gain calibration for quiet late-night or shared-office speech."),
                    isOn: $state.whisperModeEnabled,
                    default: SettingsDefaults.whisperModeEnabled
                )
            }

            BlockSection(
                L10n.tr("Focus & coding"),
                footer: L10n.tr("Repository context stays strictly in RAM for Terminal and IDE windows and is never persisted or logged.")
            ) {
                toggleRow(
                    L10n.tr("Zero-config Git repo context"),
                    symbol: "chevron.left.forwardslash.chevron.right",
                    hint: L10n.tr("Reads the active repository's filenames and branch into RAM to bias recognition and @file mentions."),
                    isOn: $state.useRepoContext,
                    default: SettingsDefaults.useRepoContext
                )
                BlockDivider(inset: 54)
                toggleRow(
                    L10n.tr("Spoken shell idioms"),
                    symbol: "terminal",
                    hint: L10n.tr("Normalizes spoken flags like dash dash dry run and git push force with lease in coding apps."),
                    isOn: $state.formatSpokenShellIdioms,
                    default: SettingsDefaults.formatSpokenShellIdioms
                )
                BlockDivider(inset: 54)
                toggleRow(
                    L10n.tr("Cursor landing dot"),
                    symbol: "cursorarrow.rays",
                    hint: L10n.tr("Shows a minimal dot beside your focused text caret while dictating."),
                    isOn: $state.cursorLandingDotEnabled,
                    default: SettingsDefaults.cursorLandingDotEnabled
                )
                BlockDivider(inset: 54)
                toggleRow(
                    L10n.tr("Target-app lock while speaking"),
                    symbol: "lock.rectangle",
                    hint: L10n.tr("Keeps dictation landing in the origin app even if you click another window to read mid-ramble."),
                    isOn: $state.targetAppLockEnabled,
                    default: SettingsDefaults.targetAppLockEnabled
                )
            }

            BlockSection(
                L10n.tr("Offline translate"),
                footer: state.offlineTranslator.availability.userMessage
            ) {
                toggleRow(
                    L10n.tr("Offline translate helper"),
                    symbol: "translate",
                    hint: L10n.tr("Enables local on-device translation actions in History with zero network access."),
                    isOn: $state.translateModeEnabled,
                    default: SettingsDefaults.translateModeEnabled
                )
                BlockDivider(inset: 54)
                BlockRow(
                    title: L10n.tr("Target language"),
                    symbol: "globe",
                    isChanged: state.translateTargetLanguage != SettingsDefaults.translateTargetLanguage,
                    revert: { state.translateTargetLanguage = SettingsDefaults.translateTargetLanguage }
                ) {
                    Picker("", selection: $state.translateTargetLanguage) {
                        ForEach(OfflineTranslationLanguage.supported) { language in
                            Text(language.displayName).tag(language.code)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 170)
                }
            }

            BlockSection("Ramble", footer: PrivacySentence.text) {
                BlockRow(title: L10n.mac("Appearance"), symbol: "circle.lefthalf.filled") {
                    Picker(L10n.mac("Appearance"), selection: $appearance) {
                        Text(L10n.mac("System")).tag(RambleAppearance.system)
                        Text(L10n.mac("Light")).tag(RambleAppearance.light)
                        Text(L10n.mac("Dark")).tag(RambleAppearance.dark)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                    .onChange(of: appearance) { _, choice in choice.apply() }
                }
                BlockDivider(inset: 54)
                BlockRow(
                    title: L10n.tr("App language"),
                    symbol: "globe"
                ) {
                    LanguagePicker().labelsHidden()
                }
                BlockDivider(inset: 54)
                BlockRow(
                    title: L10n.tr("Show Ramble in"),
                    symbol: "dock.rectangle",
                    isChanged: state.presence != SettingsDefaults.presence,
                    revert: { state.presence = SettingsDefaults.presence }
                ) {
                    Picker("", selection: $state.presence) {
                        ForEach(AppPresence.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .labelsHidden()
                    .accessibilityLabel(L10n.tr("Show Ramble in"))
                    .accessibilityHint(L10n.tr("Ramble always stays visible in at least one place."))
                }
                BlockDivider(inset: 54)
                toggleRow(
                    L10n.tr("Start Ramble at login"),
                    symbol: "power",
                    hint: L10n.tr("Starts Ramble automatically when you sign in"),
                    isOn: $state.launchAtLogin,
                    default: SettingsDefaults.launchAtLogin
                )
            }
        }
    }

    // MARK: Tone & casing profiles

    private static let builtInToneApps: [(bundleID: String, name: String)] = [
        ("com.apple.mobilesms", "Messages"),
        ("ru.keepcoder.telegram", "Telegram"),
        ("net.whatsapp.whatsapp", "WhatsApp"),
        ("com.twitter.twitter-mac", "X"),
        ("com.tinyspeck.slackmacgap", "Slack"),
        ("com.hnc.discord", "Discord"),
        ("com.apple.mail", "Mail"),
        ("com.apple.notes", "Notes"),
        ("notion.id", "Notion"),
        ("com.apple.terminal", "Terminal"),
        ("com.mitchellh.ghostty", "Ghostty"),
        ("dev.warp.warp-stable", "Warp"),
        ("com.googlecode.iterm2", "iTerm2"),
        ("com.todesktop.230313mzl4w4u92", "Cursor"),
        ("com.microsoft.vscode", "VS Code"),
        ("com.apple.dt.xcode", "Xcode"),
    ]

    private func toneLabel(_ profile: ToneProfile) -> String {
        switch profile {
        case .casual: return L10n.tr("Casual")
        case .prose: return L10n.tr("Prose")
        case .codeTerminal: return L10n.tr("Code / Terminal")
        case .literal: return L10n.tr("Literal")
        }
    }

    private var appModesSection: some View {
        let overrides = state.toneProfilePolicy.overrides
        let sortedOverrides = overrides.sorted { $0.key < $1.key }
        let runningApps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
            .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }

        return BlockSection(
            L10n.tr("Tone & casing"),
            footer: L10n.tr("Zero-LLM formatting profiles applied instantly per app. Built-in defaults: chat/social use Casual, Mail/Notes/Docs/Notion use Prose, and terminals/IDEs use Code / Terminal.")
        ) {
            BlockRow(
                title: L10n.tr("Fallback for other apps"),
                detail: L10n.tr("Used when an app has no built-in default or override."),
                symbol: "textformat"
            ) {
                HStack(spacing: 8) {
                    Picker("", selection: $state.defaultToneProfile) {
                        ForEach(ToneProfile.allCases, id: \.self) { profile in
                            Text(toneLabel(profile)).tag(profile)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 144)

                    RevertToDefault(
                        isChanged: state.defaultToneProfile != SettingsDefaults.defaultToneProfile,
                        revert: { state.defaultToneProfile = SettingsDefaults.defaultToneProfile }
                    )
                }
            }

            if !sortedOverrides.isEmpty {
                ForEach(sortedOverrides, id: \.key) { entry in
                    BlockDivider(inset: 54)
                    BlockRow(
                        title: Self.displayName(for: entry.key),
                        symbol: "app"
                    ) {
                        HStack(spacing: 8) {
                            Picker("", selection: Binding(
                                get: { entry.value },
                                set: { state.setAppToneProfile($0, for: entry.key) }
                            )) {
                                ForEach(ToneProfile.allCases, id: \.self) { profile in
                                    Text(toneLabel(profile)).tag(profile)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 144)

                            Button {
                                state.setAppToneProfile(nil, for: entry.key)
                            } label: {
                                ToolIcon(symbol: "xmark", size: 12)
                                    .foregroundStyle(Bauspiel.Palette.grey)
                            }
                            .buttonStyle(.plain)
                            .help(L10n.tr("Reset to automatic mode"))
                            .accessibilityLabel(L10n.tr("Reset to automatic mode"))
                        }
                    }
                }
            }

            BlockDivider(inset: 54)
            BlockRow(
                title: sortedOverrides.isEmpty ? L10n.tr("Automatic per app") : L10n.tr("Add app override"),
                symbol: sortedOverrides.isEmpty ? "app.badge.checkmark" : "plus.app"
            ) {
                addAppModeMenu(runningApps: runningApps)
            }
        }
    }

    private func addAppModeMenu(runningApps: [NSRunningApplication]) -> some View {
        Menu {
            if !runningApps.isEmpty {
                Section(L10n.tr("Open apps")) {
                    ForEach(runningApps, id: \.processIdentifier) { app in
                        if let bundleID = app.bundleIdentifier {
                            let name = app.localizedName ?? bundleID
                            Menu(name) {
                                ForEach(ToneProfile.allCases, id: \.self) { profile in
                                    Button(toneLabel(profile)) {
                                        state.setAppToneProfile(profile, for: bundleID)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            Section(L10n.tr("Common apps")) {
                ForEach(Self.builtInToneApps, id: \.bundleID) { item in
                    Menu(item.name) {
                        ForEach(ToneProfile.allCases, id: \.self) { profile in
                            Button(toneLabel(profile)) {
                                state.setAppToneProfile(profile, for: item.bundleID)
                            }
                        }
                    }
                }
            }
        } label: {
            Text(L10n.tr("Add app…"))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private static func displayName(for bundleIdentifier: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) {
            return FileManager.default.displayName(atPath: url.path)
                .replacingOccurrences(of: ".app", with: "")
        }
        if let known = builtInToneApps.first(where: { $0.bundleID == bundleIdentifier.lowercased() }) {
            return known.name
        }
        return bundleIdentifier
    }

    // MARK: The two hardware instrument cards

    private var isKeyHeld: Bool {
        (state.dictationState == .preparing || state.dictationState == .listening)
            && !state.isHandsFreeActive
    }

    private var keyBlock: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                BlockLabel(L10n.tr("Dictation key"), symbol: "keyboard")
                Spacer()
                RevertToDefault(
                    isChanged: state.hotkey != SettingsDefaults.hotkey,
                    revert: { state.hotkey = SettingsDefaults.hotkey }
                )
            }
            Spacer(minLength: 16)
            DictationKeyMenu(hotkey: $state.hotkey, isPressed: isKeyHeld)
                .frame(maxWidth: .infinity)
            Spacer(minLength: 16)
            if let warning = state.hotkeyWarning {
                attention(warning)
                    .accessibilityLabel(L10n.tr("Key warning. %@", String(describing: warning)))
            } else {
                Text(L10n.tr("Press %@ twice for hands-free.", state.hotkey.title))
                    .font(.detail)
                    .foregroundStyle(Bauspiel.Palette.grey)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 132, maxHeight: .infinity, alignment: .topLeading)
        .contentBlock(padding: 20)
    }

    private var microphoneBlock: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                BlockLabel(L10n.tr("Microphone"), symbol: "mic")
                Spacer()
                RevertToDefault(
                    isChanged: state.inputDeviceUID != nil,
                    revert: { state.inputDeviceUID = nil }
                )
            }
            Spacer(minLength: 16)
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
                HStack(alignment: .center, spacing: 10) {
                    Text(microphoneName)
                        .bauspiel(Bauspiel.Typography.heading)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    ToolIcon(symbol: "chevron.up.chevron.down", size: 12)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .frame(width: 24, height: 24)
                        .background(
                            isMicHovered ? Bauspiel.Palette.soft2 : Bauspiel.Palette.page,
                            in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous)
                        )
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(
                    isMicHovered ? Bauspiel.Palette.soft2 : .clear,
                    in: RoundedRectangle(cornerRadius: Bauspiel.Radius.large, style: .continuous)
                )
                .contentShape(RoundedRectangle(cornerRadius: Bauspiel.Radius.large, style: .continuous))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .padding(.horizontal, -12)
            .onHover { isMicHovered = $0 }
            .animation(reduceMotion ? nil : Bauspiel.Motion.quick, value: isMicHovered)
            .accessibilityLabel(L10n.tr("Microphone"))
            .accessibilityValue(microphoneName)
            .accessibilityHint(L10n.tr("Which input to record through. The system default follows whatever your Mac is using."))

            Spacer(minLength: 16)
            if let notice = state.inputDeviceNotice {
                attention(notice)
            } else {
                Text(state.inputDeviceUID == nil ? L10n.tr("Follows your Mac.") : L10n.tr("Always this one, while it is connected."))
                    .font(.detail)
                    .foregroundStyle(Bauspiel.Palette.grey)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 132, maxHeight: .infinity, alignment: .topLeading)
        .contentBlock(padding: 20)
    }

    private var microphoneName: String {
        AudioInputDevices.recordingName(of: state.preferredInputDeviceID)
            ?? L10n.tr("System default")
    }

    // MARK: Pieces

    private func attention(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            StateGlyphView(glyph: .attention, size: 12)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
            Text(text)
                .font(.detail)
                .foregroundStyle(Bauspiel.Palette.grey)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func toggleRow(
        _ title: String,
        symbol: String,
        hint: String,
        isOn: Binding<Bool>,
        default defaultValue: Bool
    ) -> some View {
        BlockRow(
            title: title,
            symbol: symbol,
            isChanged: isOn.wrappedValue != defaultValue,
            revert: { isOn.wrappedValue = defaultValue }
        ) {
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(BlockSwitchStyle())
                .accessibilityLabel(title)
                .accessibilityHint(hint)
        }
    }
}

// MARK: - Voice Lock

private struct VoiceLockSettings: View {
    @ObservedObject var state: AppState
    @State private var showsTeaching = false
    @State private var teachingFresh = false
    @State private var confirmsDelete = false

    private var activeMicrophoneName: String {
        AudioInputDevices.recordingName(of: state.preferredInputDeviceID)
            ?? L10n.tr("System default")
    }

    var body: some View {
        let explanation = L10n.mac("Follows your voice and leaves out everyone else, even when they talk during your pauses.")
        BlockPage {
            BlockSection {
                BlockRow(
                    title: L10n.tr("Voice Lock"),
                    detail: voiceLockStatusDetail ?? explanation,
                    symbol: "voice-lock",
                    isChanged: state.voiceLockEnabled != SettingsDefaults.voiceLockEnabled,
                    revert: { state.voiceLockEnabled = SettingsDefaults.voiceLockEnabled }
                ) {
                    Toggle("", isOn: Binding(
                        get: { state.voiceLockEnabled },
                        set: { enabled in
                            if state.writeOnlyMe(enabled) {
                                teachingFresh = false
                                showsTeaching = true
                            }
                        }
                    ))
                        .labelsHidden()
                        .toggleStyle(BlockSwitchStyle())
                        .accessibilityLabel(L10n.tr("Voice Lock"))
                        .accessibilityHint(explanation)
                        .disabled(state.dictationState != .idle || (!state.isDiarizationModelAvailable && !state.voiceLockEnabled))
                }

                if state.voiceLockEnabled, state.isDiarizationModelAvailable, let speaker = ModelStatus.speakerSupplement(
                    for: state.diarizationModelState,
                    megabytes: max(1, state.diarizationModelMegabytes)
                ) {
                    BlockDivider(inset: 54)
                    BlockRow(
                        title: speaker.title,
                        detail: speaker.progressLabel ?? L10n.tr("Dictation keeps working without it."),
                        symbol: "arrow.down.circle"
                    ) {
                        if let title = speaker.actionTitle, let action = speaker.actionRole {
                            switch action {
                            case .install:
                                Button(title) { state.installDiarizationModel() }
                                    .buttonStyle(SoftButtonStyle())
                            case .cancel:
                                Button(title) { state.cancelDiarizationModelInstall() }
                                    .buttonStyle(QuietButtonStyle())
                            }
                        } else {
                            ProgressView(value: speaker.progress)
                                .controlSize(.small)
                                .frame(maxWidth: 96)
                                .accessibilityLabel(speaker.title)
                        }
                    }
                }
            }

            if state.isDiarizationModelAvailable, state.diarizationModelState.isReady {
                BlockSection {
                    BlockRow(
                        title: activeMicrophoneLearned
                            ? L10n.tr("Knows your voice")
                            : activeMicrophoneName,
                        detail: activeMicrophoneLearned
                            ? L10n.tr("Learned on %@ · 12 of 12 s", activeMicrophoneName)
                            : (state.voiceLockProfileForActiveDevice == nil && !state.voiceLockProfiles.isEmpty
                                ? L10n.tr("Teach each microphone you use. Ramble tells you when it has not heard you on one yet.")
                                : L10n.tr("Read the line aloud. It takes about 15 seconds, once, somewhere quiet.")),
                        symbol: activeMicrophoneLearned ? "checkmark.circle" : "mic"
                    ) {
                        Button(
                            activeMicrophoneLearned
                                ? L10n.tr("Teach again")
                                : L10n.tr("Teach")
                        ) {
                            teachingFresh = activeMicrophoneLearned
                            showsTeaching = true
                        }
                        .buttonStyle(SoftButtonStyle())
                    }
                }
            }

            if state.voiceLockProfile != nil || !state.voiceLockProfiles.isEmpty {
                BlockSection(
                    footer: L10n.tr("Your voice profile is about 1 KB and is saved only on this Mac. It is never uploaded.")
                ) {
                    BlockRow(
                        title: L10n.tr("Delete voice profile"),
                        symbol: "trash"
                    ) {
                        Button(L10n.tr("Delete voice profile"), role: .destructive) {
                            confirmsDelete = true
                        }
                        .buttonStyle(QuietButtonStyle())
                        .accessibilityLabel(L10n.tr("Delete voice profile"))
                    }
                }
                .confirmationDialog(
                    L10n.tr("Delete your voice profile?"),
                    isPresented: $confirmsDelete,
                    titleVisibility: .visible
                ) {
                    Button(L10n.tr("Delete"), role: .destructive) {
                        state.resetVoiceLockProfile()
                    }
                    Button(L10n.tr("Cancel"), role: .cancel) {}
                } message: {
                    Text(L10n.tr("Voice Lock turns off until you teach Ramble again."))
                }
            } else {
                Text(L10n.tr("Your voice profile is about 1 KB and is saved only on this Mac. It is never uploaded."))
                    .bauspiel(Bauspiel.Typography.meta)
                    .foregroundStyle(Bauspiel.Palette.caption)
                    .padding(.horizontal, 4)
            }
        }
        .sheet(isPresented: $showsTeaching) {
            VoiceLockTeachingView(
                state: state,
                fresh: teachingFresh,
                onSkip: { showsTeaching = false },
                onCompleted: { showsTeaching = false }
            )
        }
    }

    private var activeMicrophoneLearned: Bool {
        state.voiceLockProfileForActiveDevice?.isReady == true
    }

    private var voiceLockStatusDetail: String? {
        guard state.isDiarizationModelAvailable else { return L10n.tr("This Mac cannot run Voice Lock.") }
        if case .downloading = state.diarizationModelState {
            return L10n.tr("Getting Voice Lock ready…")
        }
        guard state.voiceLockEnabled, state.diarizationModelState.isReady else { return nil }
        if state.isVoiceLockActiveForCurrentMicrophone {
            return L10n.tr("On. Following your voice on %@.", activeMicrophoneName)
        }
        let activeProfile = state.voiceLockProfileForActiveDevice
        if activeProfile == nil && !state.voiceLockProfiles.isEmpty {
            return L10n.tr("Teach each microphone you use. Ramble tells you when it has not heard you on one yet.")
        }
        let required = VoiceLockGate.defaultRequiredEnrolledSeconds
        let learned = min(required, activeProfile?.enrolledSeconds ?? 0)
        return L10n.mac("Learning your voice: %@ of %@ seconds.", String(Int(learned)), String(Int(required)))
    }
}

// MARK: - Shortcuts

private struct ShortcutsSettings: View {
    @ObservedObject var state: AppState

    var body: some View {
        BlockPage {
            BlockSection(
                L10n.tr("Shortcuts"),
                footer: L10n.tr("These work from any app. The same shortcut stops a recording.")
            ) {
                BlockRow(
                    title: L10n.tr("Paste last dictation"),
                    symbol: "doc.on.clipboard",
                    isChanged: state.lastTakeShortcut != SettingsDefaults.lastTakeShortcut,
                    revert: { state.lastTakeShortcut = SettingsDefaults.lastTakeShortcut }
                ) {
                    ShortcutRecorder(
                        shortcut: $state.lastTakeShortcut,
                        reserved: reservedShortcuts(except: \.lastTakeShortcut)
                    )
                }
                .accessibilityHint(L10n.tr("Press this shortcut to paste the last dictation into the app in front"))
                BlockDivider(inset: 54)
                BlockRow(
                    title: L10n.tr("Edit selected text"),
                    symbol: "wand.and.stars",
                    isChanged: state.editSelectionShortcut != SettingsDefaults.editSelectionShortcut,
                    revert: { state.editSelectionShortcut = SettingsDefaults.editSelectionShortcut }
                ) {
                    ShortcutRecorder(
                        shortcut: $state.editSelectionShortcut,
                        reserved: reservedShortcuts(except: \.editSelectionShortcut)
                    )
                }
                .accessibilityHint(L10n.tr("Select text, press this shortcut, and say how to rewrite it on-device"))
                BlockDivider(inset: 54)
                BlockRow(
                    title: L10n.tr("Record"),
                    symbol: "record.circle",
                    isChanged: state.recordingShortcut != SettingsDefaults.recordingShortcut,
                    revert: { state.recordingShortcut = SettingsDefaults.recordingShortcut }
                ) {
                    ShortcutRecorder(
                        shortcut: $state.recordingShortcut,
                        reserved: reservedShortcuts(except: \.recordingShortcut)
                    )
                }
                .accessibilityHint(L10n.tr("Press this shortcut to start or stop a recording"))
                BlockDivider(inset: 54)
                BlockRow(
                    title: L10n.tr("Record screen"),
                    symbol: "rectangle.inset.filled",
                    isChanged: state.screenRecordingShortcut != SettingsDefaults.screenRecordingShortcut,
                    revert: { state.screenRecordingShortcut = SettingsDefaults.screenRecordingShortcut }
                ) {
                    ShortcutRecorder(
                        shortcut: $state.screenRecordingShortcut,
                        reserved: reservedShortcuts(except: \.screenRecordingShortcut)
                    )
                }
                .accessibilityHint(L10n.tr("Press this shortcut to open the screen recording choices, or to stop a recording"))
                BlockDivider(inset: 54)
                BlockRow(
                    title: L10n.tr("Drop Moment Flag"),
                    symbol: "flag",
                    isChanged: state.momentFlagShortcut != SettingsDefaults.momentFlagShortcut,
                    revert: { state.momentFlagShortcut = SettingsDefaults.momentFlagShortcut }
                ) {
                    ShortcutRecorder(
                        shortcut: $state.momentFlagShortcut,
                        reserved: reservedShortcuts(except: \.momentFlagShortcut)
                    )
                }
                .accessibilityHint(L10n.tr("Marks the current timestamp during dictations or meetings"))
                BlockDivider(inset: 54)
                BlockRow(
                    title: L10n.tr("Shape / Command dictation"),
                    symbol: "sparkles",
                    isChanged: state.shapeDictationShortcut != SettingsDefaults.shapeDictationShortcut,
                    revert: { state.shapeDictationShortcut = SettingsDefaults.shapeDictationShortcut }
                ) {
                    ShortcutRecorder(
                        shortcut: $state.shapeDictationShortcut,
                        reserved: reservedShortcuts(except: \.shapeDictationShortcut)
                    )
                }
                .accessibilityHint(L10n.tr("Starts a dual-action shaped or command ramble from any app"))
            }

            HardwareTriggersSection(controller: state.hardwareTriggers)
        }
    }

    private func reservedShortcuts(
        except own: KeyPath<AppState, KeyCombination?>
    ) -> [KeyCombination: String] {
        let all: [(KeyPath<AppState, KeyCombination?>, String)] = [
            (\.lastTakeShortcut, L10n.tr("Paste last dictation")),
            (\.editSelectionShortcut, L10n.tr("Edit selected text")),
            (\.recordingShortcut, L10n.tr("Record")),
            (\.screenRecordingShortcut, L10n.tr("Record screen")),
            (\.momentFlagShortcut, L10n.tr("Drop Moment Flag")),
            (\.shapeDictationShortcut, L10n.tr("Shape / Command dictation")),
        ]
        var reserved: [KeyCombination: String] = [:]
        for (path, name) in all where path != own {
            if let shortcut = state[keyPath: path] { reserved[shortcut] = name }
        }
        return reserved
    }
}

// MARK: - Integrations

private struct IntegrationsSettings: View {
    @ObservedObject var state: AppState

    var body: some View {
        BlockPage {
            BlockSection(
                L10n.tr("Meetings"),
                footer: L10n.tr("Watches locally for active conferencing calls without joining them or reading your calendar. Nothing is recorded until you click Record.")
            ) {
                BlockRow(
                    title: L10n.tr("Notify when a call starts"),
                    detail: L10n.tr("Offers a quiet floating Record button when a calling app is using the microphone."),
                    symbol: "phone.badge.waveform",
                    isChanged: state.detectCalls != SettingsDefaults.detectCalls,
                    revert: { state.detectCalls = SettingsDefaults.detectCalls }
                ) {
                    Toggle("", isOn: $state.detectCalls)
                        .labelsHidden()
                        .toggleStyle(BlockSwitchStyle())
                        .accessibilityLabel(L10n.tr("Notify when a call starts"))
                }
            }

            if !state.voiceprints.isEmpty {
                BlockSection(
                    L10n.tr("Saved speakers"),
                    footer: L10n.tr("Recognized voices stored on this Mac for meeting and audio transcripts.")
                ) {
                    ForEach(Array(state.voiceprints.enumerated()), id: \.element.id) { index, vp in
                        if index > 0 { BlockDivider(inset: 54) }
                        BlockRow(title: vp.name, symbol: "person.2") {
                            Button(role: .destructive) {
                                state.deleteVoiceprint(vp.id)
                            } label: {
                                ToolIcon(symbol: "trash", size: 12)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(Bauspiel.Palette.grey)
                            .help(L10n.tr("Remove saved Voiceprint"))
                            .accessibilityLabel(L10n.tr("Remove saved Voiceprint"))
                        }
                    }
                }
            }

            AIWorkflowSettings()

            SendItSettingsSection(state: state)

            MarkdownVaultSettingsSection(state: state)

            ContinuityPackSettingsSection(state: state)

            CommandLineToolSettings()
        }
    }
}

private struct HardwareTriggersSection: View {
    @ObservedObject var controller: HardwareTriggerController

    var body: some View {
        BlockSection(
            L10n.tr("Hardware triggers"),
            footer: L10n.tr("Primary mouse clicks (left, right, middle) are never intercepted. Side Button 4 holds Clean Verbatim; Side Button 5 holds Shape / Command.")
        ) {
            BlockRow(
                title: L10n.tr("Mouse side buttons (Buttons 4 & 5)"),
                detail: L10n.tr("Hold Button 4 for Clean Verbatim or Button 5 for Shape / Command."),
                symbol: "computermouse"
            ) {
                Toggle("", isOn: Binding(
                    get: { controller.isMouseSideButtonsEnabled },
                    set: { controller.setMouseSideButtonsEnabled($0) }
                ))
                .labelsHidden()
                .toggleStyle(BlockSwitchStyle())
                .accessibilityLabel(L10n.tr("Mouse side buttons"))
            }
            BlockDivider(inset: 54)
            BlockRow(
                title: L10n.tr("USB / Bluetooth foot pedal"),
                detail: L10n.tr("Hold pedal down to dictate hands-free with your keyboard untouched."),
                symbol: "figure.walk"
            ) {
                Toggle("", isOn: Binding(
                    get: { controller.isFootPedalEnabled },
                    set: { controller.setFootPedalEnabled($0) }
                ))
                .labelsHidden()
                .toggleStyle(BlockSwitchStyle())
                .accessibilityLabel(L10n.tr("Foot pedal"))
            }
            BlockDivider(inset: 54)
            BlockRow(
                title: L10n.tr("Bluetooth clicker (Page Up toggle)"),
                detail: L10n.tr("Tap once to start hands-free dictation, tap again to finish."),
                symbol: "dot.radiowaves.left.and.right"
            ) {
                Toggle("", isOn: Binding(
                    get: { controller.isBluetoothClickerEnabled },
                    set: { controller.setBluetoothClickerEnabled($0) }
                ))
                .labelsHidden()
                .toggleStyle(BlockSwitchStyle())
                .accessibilityLabel(L10n.tr("Bluetooth clicker"))
            }
        }
    }
}

private struct SendItSettingsSection: View {
    @ObservedObject var state: AppState

    var body: some View {
        BlockSection(
            L10n.tr("Send it everywhere"),
            footer: L10n.tr("Terminals always accept sentence-final “Send it.” Opt in individual AI chat, editor, or messaging apps below; mid-sentence mentions never submit.")
        ) {
            ForEach(Array(SendItTargetPolicy.defaultOptInAppCatalog.enumerated()), id: \.element.id) { index, rule in
                if index > 0 { BlockDivider(inset: 54) }
                BlockRow(
                    title: rule.displayName,
                    symbol: "paperplane"
                ) {
                    Toggle("", isOn: Binding(
                        get: { state.sendItPolicy.enabledBundleIdentifiers.contains(rule.bundleIdentifier) },
                        set: { state.setSendItEnabled($0, forBundleIdentifier: rule.bundleIdentifier) }
                    ))
                    .labelsHidden()
                    .toggleStyle(BlockSwitchStyle())
                    .accessibilityLabel(L10n.tr("Send it in %@", rule.displayName))
                }
            }
        }
    }
}

private struct MarkdownVaultSettingsSection: View {
    @ObservedObject var state: AppState

    var body: some View {
        BlockSection(
            L10n.tr("Markdown / Obsidian vault"),
            footer: L10n.tr("Writes every finished dictation and meeting as local Markdown files. Automatically skipped while Ghost Mode is enabled.")
        ) {
            BlockRow(
                title: L10n.tr("Auto-drop into local vault"),
                symbol: "doc.plaintext",
                isChanged: state.markdownVaultEnabled != SettingsDefaults.markdownVaultEnabled,
                revert: { state.markdownVaultEnabled = SettingsDefaults.markdownVaultEnabled }
            ) {
                Toggle("", isOn: $state.markdownVaultEnabled)
                    .labelsHidden()
                    .toggleStyle(BlockSwitchStyle())
                    .disabled(state.markdownVaultPath == nil)
                    .accessibilityLabel(L10n.tr("Auto-drop into local vault"))
            }
            BlockDivider(inset: 54)
            BlockRow(
                title: L10n.tr("Vault folder"),
                detail: state.markdownVaultPath ?? L10n.tr("No folder selected"),
                symbol: "folder"
            ) {
                HStack(spacing: 8) {
                    Button(L10n.tr("Choose…"), action: pickVaultFolder)
                        .buttonStyle(SoftButtonStyle())
                    if state.markdownVaultPath != nil {
                        Button(L10n.tr("Clear")) {
                            state.clearMarkdownVaultDirectory()
                        }
                        .buttonStyle(QuietButtonStyle())
                    }
                }
            }
            BlockDivider(inset: 54)
            BlockRow(
                title: L10n.tr("File layout"),
                symbol: "list.bullet.rectangle"
            ) {
                Picker("", selection: $state.markdownVaultConfig.layout) {
                    Text(L10n.tr("One File Per Take")).tag(MarkdownVaultLayout.oneFilePerTake)
                    Text(L10n.tr("Daily Voice Log (YYYY-MM-DD.md)")).tag(MarkdownVaultLayout.dailyVoiceLog)
                }
                .labelsHidden()
                .frame(width: 220)
            }
            BlockDivider(inset: 54)
            BlockRow(
                title: L10n.tr("Obsidian wikilinks"),
                detail: L10n.tr("Format audio attachments as ![[filename]] instead of standard Markdown links."),
                symbol: "link"
            ) {
                Toggle("", isOn: $state.markdownVaultConfig.useObsidianWikilinks)
                    .labelsHidden()
                    .toggleStyle(BlockSwitchStyle())
                    .accessibilityLabel(L10n.tr("Obsidian wikilinks"))
            }
        }
    }

    private func pickVaultFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        state.chooseMarkdownVaultDirectory(url)
        state.markdownVaultEnabled = true
    }
}

private struct ContinuityPackSettingsSection: View {
    @ObservedObject var state: AppState
    @State private var statusMessage: String?

    var body: some View {
        BlockSection(
            L10n.tr("Continuity pack (.ramblepack)"),
            footer: L10n.tr("Bundles recent takes, Moment Flags, dictionary, snippets, and Voice Lock metadata into one signed local file for AirDrop or Files — zero cloud, zero network.")
        ) {
            BlockRow(
                title: L10n.tr("Transfer between Mac & iPhone"),
                detail: statusMessage,
                symbol: "shippingbox"
            ) {
                HStack(spacing: 8) {
                    Button(L10n.tr("Export .ramblepack…"), action: exportPack)
                        .buttonStyle(SoftButtonStyle())
                    Button(L10n.tr("Import .ramblepack…"), action: importPack)
                        .buttonStyle(SoftButtonStyle())
                }
            }
        }
    }

    private func exportPack() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "OpenRamble.ramblepack"
        panel.allowedContentTypes = [UTType(filenameExtension: ContinuityBundle.fileExtension) ?? .data]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let sha = try state.exportContinuityBundle(to: url)
            statusMessage = L10n.tr("Exported pack (%@…)", String(sha.prefix(8)))
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func importPack() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: ContinuityBundle.fileExtension) ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let summary = try state.importContinuityBundle(from: url)
            statusMessage = L10n.tr(
                "Imported %@ takes, %@ words, %@ snippets, %@ flags.",
                String(describing: summary.importedTakes),
                String(describing: summary.importedDictionaryEntries),
                String(describing: summary.importedSnippets),
                String(describing: summary.importedFlags)
            )
        } catch {
            statusMessage = error.localizedDescription
        }
    }
}

/// Removes the redundant toolbar title when the segmented switcher identifies the window.
struct WithoutToolbarTitle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.toolbar(removing: .title)
        } else {
            content
        }
    }
}

/// The privacy promise, in one sentence that names its two exceptions.
enum PrivacySentence {
    static var text: String {
        L10n.tr("Speech is recognized on this Mac. Ramble goes online only to download the speech model and to check for updates.")
    }
}

/// A soft block with the needs-you sign, shown only while setup is incomplete.
struct SetupBlock: View {
    let reason: String
    let action: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            SetupStateBadge(glyph: .attention)
            VStack(alignment: .leading, spacing: 3) {
                LabelText(LabelCase.text(L10n.tr("Almost ready")), role: Bauspiel.Typography.heading)
                    .foregroundStyle(Bauspiel.Palette.ink)
                Text(reason)
                    .bauspiel(Bauspiel.Typography.body)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Button(L10n.tr("Set up"), action: action)
                .buttonStyle(InkButtonStyle())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentBlock(padding: 18)
        .accessibilityElement(children: .contain)
    }

    @MainActor
    static func reason(for state: AppState) -> String? {
        reason(
            microphoneGranted: state.microphoneGranted,
            accessibilityGranted: state.accessibilityGranted,
            modelState: state.modelState
        )
    }

    static func reason(
        microphoneGranted: Bool,
        accessibilityGranted: Bool,
        modelState: ModelState
    ) -> String? {
        if !microphoneGranted {
            return L10n.tr("Allow the microphone so Ramble can hear you.")
        }
        if !accessibilityGranted {
            return L10n.tr("Allow Accessibility so your words can land.")
        }
        switch modelState {
        case .notInstalled:
            return L10n.tr("Download the speech model to start dictating.")
        case .repairRequired, .failed:
            return L10n.tr("The speech model needs a repair.")
        case .downloading, .verifying, .deleting, .ready:
            return nil
        }
    }
}

// MARK: - Privacy

private struct PrivacySettings: View {
    @ObservedObject var state: AppState
    @State private var showClearConfirmation = false
    @State private var showAccessibilityRepairConfirmation = false
    @State private var isSavingReport = false
    @State private var reportSaveFailed = false

    private func saveErrorReport() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = "OpenRamble-Error-Report.zip"
        panel.canCreateDirectories = true
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            isSavingReport = true
            Task { @MainActor in
                defer { isSavingReport = false }
                do {
                    let journal = state.diagnostics
                    try await Task.detached(priority: .utility) {
                        try ErrorReport.save(to: url, journal: journal)
                    }.value
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } catch { reportSaveFailed = true }
            }
        }
    }

    var body: some View {
        BlockPage {
            BlockSection(
                L10n.tr("Ghost Mode"),
                footer: L10n.tr("While Ghost Mode is on, dictations stay strictly in RAM — zero bytes are written to History, crash recovery, Markdown vaults, Spotlight, or Ramble Stats.")
            ) {
                BlockRow(
                    title: L10n.tr("Ghost Mode (RAM-only)"),
                    detail: state.ghostModeEnabled
                        ? (state.ghostModeAuditStatus.isZeroTraceVerified
                            ? L10n.tr("Active · 0 bytes persisted during this session.")
                            : L10n.tr("Active"))
                        : L10n.tr("Off · Finished dictations follow your History settings below."),
                    symbol: "eye.slash"
                ) {
                    Toggle("", isOn: $state.ghostModeEnabled)
                        .labelsHidden()
                        .toggleStyle(BlockSwitchStyle())
                        .accessibilityLabel(L10n.tr("Ghost Mode"))
                }
            }

            BlockSection(
                L10n.tr("History"),
                footer: L10n.mac("Your dictations live in history, next to your recordings. Kept ones stay past the limit.")
            ) {
                BlockRow(
                    title: L10n.tr("Cover text in History"),
                    detail: L10n.tr("Text stays covered until you ask for it."),
                    symbol: "eye.slash",
                    isChanged: state.coverHistoryText != SettingsDefaults.coverHistoryText,
                    revert: { state.coverHistoryText = SettingsDefaults.coverHistoryText }
                ) {
                    Toggle("", isOn: $state.coverHistoryText)
                        .labelsHidden()
                        .toggleStyle(BlockSwitchStyle())
                        .accessibilityLabel(L10n.tr("Cover text in History"))
                }
                BlockDivider(inset: 54)
                BlockRow(
                    title: L10n.tr("Keep dictations"),
                    symbol: "clock.arrow.circlepath",
                    isChanged: state.historyRetention != SettingsDefaults.historyRetention,
                    revert: { state.historyRetention = SettingsDefaults.historyRetention }
                ) {
                    Picker(L10n.tr("Keep dictations"), selection: $state.historyRetention) {
                        ForEach(HistoryRetention.allCases) { retention in
                            Text(retention.title).tag(retention)
                        }
                    }
                    .labelsHidden()
                    .accessibilityLabel(L10n.tr("Keep dictations"))
                }
                BlockDivider(inset: 54)
                BlockRow(
                    title: L10n.tr("History keeps"),
                    symbol: "tray.full"
                ) {
                    Picker(L10n.tr("Keep"), selection: $state.historyLimit) {
                        Text(L10n.tr("All")).tag(DictationHistoryStore.keepAll)
                        ForEach([5, 10, 20, 50], id: \.self) { count in
                            Text(L10n.tr("Last %@", String(describing: count))).tag(count)
                        }
                    }
                    .labelsHidden()
                    .accessibilityLabel(L10n.tr("History keeps"))
                }
                BlockDivider(inset: 54)
                BlockRow(
                    title: L10n.tr("Index transcripts in Spotlight"),
                    detail: L10n.tr("Lets you find recordings and dictations from macOS Spotlight on this Mac only. Turning this off clears Spotlight immediately."),
                    symbol: "magnifyingglass",
                    isChanged: state.spotlightIndexingEnabled != SettingsDefaults.spotlightIndexingEnabled,
                    revert: { state.spotlightIndexingEnabled = SettingsDefaults.spotlightIndexingEnabled }
                ) {
                    Toggle("", isOn: $state.spotlightIndexingEnabled)
                        .labelsHidden()
                        .toggleStyle(BlockSwitchStyle())
                        .accessibilityLabel(L10n.tr("Index transcripts in Spotlight"))
                }
                BlockDivider(inset: 54)
                BlockRow(
                    title: L10n.tr("Dictations and their audio"),
                    symbol: "folder"
                ) {
                    HStack(spacing: 8) {
                        Button { state.revealHistoryAudio() } label: { LabelText(L10n.tr("Show in Finder")) }
                            .buttonStyle(SoftButtonStyle())
                            .disabled(state.history.isEmpty)
                        Button(L10n.tr("Delete all…"), role: .destructive) { showClearConfirmation = true }
                            .buttonStyle(QuietButtonStyle())
                            .disabled(state.history.isEmpty)
                    }
                }
            }
            .confirmationDialog(
                L10n.tr("Delete all dictation history?"),
                isPresented: $showClearConfirmation,
                titleVisibility: .visible
            ) {
                Button(L10n.tr("Delete all"), role: .destructive) { state.clearHistory() }
                Button(L10n.tr("Cancel"), role: .cancel) {}
            } message: {
                Text(L10n.tr("The dictations and their audio are removed from this Mac."))
            }

            BlockSection(
                L10n.tr("Permissions"),
                footer: L10n.tr("Finished text is pasted through the clipboard; its previous contents are restored shortly afterward.")
            ) {
                PermissionRow(
                    status: PermissionStatus.accessibility(
                        state: state.accessibilityState,
                        detail: L10n.tr("Notices your dictation key and types the finished text at your cursor.")
                    ),
                    symbol: "accessibility",
                    action: performAccessibilityAction
                ) {
                    if needsAccessibilityRepair {
                        HStack(spacing: 8) {
                            Button {
                                state.revealApplicationForAccessibility()
                            } label: {
                                LabelText(L10n.tr("Show in Finder"))
                            }
                            .buttonStyle(SoftButtonStyle())
                            Button {
                                state.openAccessibilitySettings()
                            } label: {
                                LabelText(L10n.tr("Open System Settings"))
                            }
                            .buttonStyle(SoftButtonStyle())
                        }
                        .padding(.top, 6)
                    }
                    if AccessibilityRepairLink.isShown(
                        state: state.accessibilityState,
                        returnedWithoutGrant: state.accessibilityReturnedWithoutGrant
                    ) {
                        AccessibilityRepairLinkButton(modelState: state.modelState) {
                            showAccessibilityRepairConfirmation = true
                        }
                        .padding(.top, 4)
                    }
                }
                BlockDivider(inset: 56)
                PermissionRow(
                    status: PermissionStatus(
                        title: L10n.tr("Microphone"),
                        detail: L10n.tr("Hears your voice during dictation and recordings you start."),
                        granted: state.microphoneGranted
                    ),
                    symbol: "mic.fill",
                    action: state.requestMicrophone
                )
                BlockDivider(inset: 56)
                PermissionRow(
                    status: PermissionStatus.systemAudio(mode: state.systemAudioPermission),
                    symbol: "speaker.wave.2.fill",
                    action: state.performSystemAudioAction
                )
            }

            BlockSection(
                L10n.tr("Privacy"),
                footer: L10n.tr("No account, no analytics, no cloud. Reports hold technical events only, never your speech, and are sent only if you send them.")
            ) {
                BlockCell {
                    HStack(alignment: .top, spacing: 12) {
                        RowIconBadge(symbol: "laptopcomputer")
                        Text(PrivacySentence.text)
                            .bauspiel(Bauspiel.Typography.body)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                BlockDivider(inset: 54)
                BlockRow(
                    title: L10n.tr("Keep local diagnostics"),
                    symbol: "doc.text.magnifyingglass",
                    isChanged: state.detailedLogging != SettingsDefaults.detailedLogging,
                    revert: { state.detailedLogging = SettingsDefaults.detailedLogging }
                ) {
                    Toggle("", isOn: $state.detailedLogging)
                        .labelsHidden()
                        .toggleStyle(BlockSwitchStyle())
                        .accessibilityLabel(L10n.tr("Keep local diagnostics"))
                        .accessibilityHint(
                            L10n.tr("Keeps technical events for up to 7 days, limited to 5 MB. No speech or personal content. Turning this off clears the journal.")
                        )
                }
                BlockDivider(inset: 16)
                BlockCell {
                    HStack(spacing: 10) {
                        Button(action: saveErrorReport) {
                            MenuLabel(
                                isSavingReport ? L10n.tr("Saving report") : L10n.tr("Save error report…"),
                                symbol: "doc.zipper"
                            )
                        }
                        .buttonStyle(SoftButtonStyle())
                        .disabled(isSavingReport)

                        Button(action: state.revealSupportFolder) {
                            MenuLabel(L10n.tr("Show support folder"), symbol: "folder")
                        }
                        .buttonStyle(SoftButtonStyle())
                        .accessibilityLabel(L10n.tr("Show support folder"))
                    }
                }
            }
        }
        .task { state.refreshPermissions() }
        .confirmationDialog(
            L10n.tr("Repair Accessibility access?"),
            isPresented: $showAccessibilityRepairConfirmation,
            titleVisibility: .visible
        ) {
            Button(L10n.tr("Reset Ramble’s access and relaunch"), role: .destructive) {
                state.repairAccessibility()
            }
            Button(L10n.tr("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.tr("macOS will remove only Ramble’s Accessibility entries. After the relaunch you will need to grant access again."))
        }
        .alert(L10n.tr("Couldn’t save the report"), isPresented: $reportSaveFailed) {
            Button(L10n.tr("OK"), role: .cancel) {}
        } message: {
            Text(L10n.tr("Try another location with available disk space."))
        }
    }

    private var needsAccessibilityRepair: Bool {
        if case .failed = state.accessibilityState { return true }
        return false
    }

    private func performAccessibilityAction() {
        switch state.accessibilityState {
        case .denied:
            state.requestAccessibility()
        case .waitingForSettings:
            state.openAccessibilitySettings()
        case .failed:
            showAccessibilityRepairConfirmation = true
        case .repairing, .granted:
            break
        }
    }
}

struct AccessibilityRepairLinkButton: View {
    let modelState: ModelState
    let action: () -> Void

    var body: some View {
        let enabled = AccessibilityRepairLink.isEnabled(modelState: modelState)
        Button(L10n.tr("Already on? Repair"), action: action)
            .buttonStyle(.link)
            .font(.detail)
            .disabled(!enabled)
            .help(enabled ? "" : L10n.tr("Available once the model has downloaded."))
            .accessibilityHint(
                enabled
                    ? L10n.tr("Removes Ramble’s old Accessibility entry and relaunches the app.")
                    : L10n.tr("Available once the model has downloaded.")
            )
    }
}

/// A permission row inside Setup, unified with onboarding's checklist rows.
private struct PermissionRow<Secondary: View>: View {
    let status: PermissionStatus
    let symbol: String
    let action: () -> Void
    @ViewBuilder var secondary: () -> Secondary

    init(
        status: PermissionStatus,
        symbol: String,
        action: @escaping () -> Void,
        @ViewBuilder secondary: @escaping () -> Secondary = { EmptyView() }
    ) {
        self.status = status
        self.symbol = symbol
        self.action = action
        self.secondary = secondary
    }

    var body: some View {
        SetupRow(
            glyph: status.glyph,
            title: status.title,
            detail: status.detail,
            symbol: symbol,
            spoken: (status.accessibilityLabel, status.accessibilityValue),
            action: {
                if let title = status.actionTitle {
                    Button(action: action) { LabelText(title) }
                        .buttonStyle(SoftButtonStyle())
                        .accessibilityLabel(status.actionAccessibilityLabel ?? title)
                } else if status.glyph == .pasted {
                    // The leading sign already says done.
                    StatusPill(title: L10n.tr("Allowed"))
                        .accessibilityHidden(true)
                }
            },
            below: secondary
        )
    }
}

// MARK: - Dictionary

private struct DictionarySettings: View {
    @ObservedObject var state: AppState
    @State private var spoken = ""
    @State private var written = ""
    @State private var wordQuery = ""
    @State private var snippetTrigger = ""
    @State private var snippetExpansion = ""
    @State private var showImporter = false
    @State private var showExporter = false
    @State private var showPhoneSync = false
    @State private var syncLinkCopied = false
    @State private var exportDocument: DictionaryTransferFile?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        BlockPage {
            if let problem = state.dictionaryProblem {
                HStack(alignment: .top, spacing: 12) {
                    SetupStateBadge(glyph: .attention)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L10n.tr("Dictionary can't be edited"))
                            .bauspiel(Bauspiel.Typography.label, weight: .semibold)
                        Text(problem.message)
                            .font(.detail)
                            .foregroundStyle(Bauspiel.Palette.grey)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentBlock(padding: 16)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(L10n.tr("Dictionary can't be edited. %@", String(describing: problem.message)))
            }

            let groups = DictionaryWordGroup.group(state.replacements)
            let visibleGroups = filteredWordGroups(groups)
            let wordsTitle = groups.isEmpty
                ? L10n.tr("Words")
                : "\(L10n.tr("Words")) · \(groups.count)"

            BlockSection(
                wordsTitle,
                footer: L10n.tr("Ramble listens for every word here and spells it your way. Add “heard as” variants if a word still gets misheard. Common technical terms are built in.")
            ) {
                if groups.isEmpty {
                    VStack(spacing: 8) {
                        ToolIcon(symbol: "character.book.closed", size: 24)
                            .foregroundStyle(Bauspiel.Palette.grey)
                        Text(L10n.tr("No personal words yet"))
                            .bauspiel(Bauspiel.Typography.label)
                            .foregroundStyle(Bauspiel.Palette.grey)
                        Text(L10n.tr("Add a name or term below so Ramble listens for it. Include “heard as” if it gets spelled differently."))
                            .font(.detail)
                            .foregroundStyle(Bauspiel.Palette.grey)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 380)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                    .padding(.horizontal, 20)
                    .accessibilityElement(children: .combine)
                } else {
                    if groups.count > 8 {
                        HStack(spacing: 8) {
                            ToolIcon(symbol: "magnifyingglass", size: 16)
                                .foregroundStyle(Bauspiel.Palette.grey)
                                .accessibilityHidden(true)
                            TextField(
                                L10n.mac("Filter words or heard-as…"),
                                text: $wordQuery,
                                prompt: Text(L10n.mac("Filter words or heard-as…"))
                            )
                            .textFieldStyle(.plain)
                            .font(.detail)
                            .accessibilityLabel(L10n.mac("Filter words or heard-as…"))
                            if !wordQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Text("\(visibleGroups.count) / \(groups.count)")
                                    .font(.small.monospacedDigit())
                                    .foregroundStyle(Bauspiel.Palette.grey)
                                Button {
                                    wordQuery = ""
                                } label: {
                                    ToolIcon(symbol: "xmark.circle.fill", size: 16)
                                        .foregroundStyle(Bauspiel.Palette.grey)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(L10n.mac("Clear filter"))
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        BlockDivider(inset: 0)
                    }

                    if visibleGroups.isEmpty {
                        Text(L10n.mac("No matching words"))
                            .font(.detail)
                            .foregroundStyle(Bauspiel.Palette.grey)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 20)
                            .padding(.horizontal, 16)
                    } else {
                        ForEach(Array(visibleGroups.enumerated()), id: \.element.id) { index, group in
                            if index > 0 { BlockDivider(inset: 16) }
                            DictionaryWordRow(
                                group: group,
                                isEditable: state.isDictionaryEditable,
                                onDeleteWord: { removeWordGroup(group) },
                                onDeleteVariant: { removeReplacement($0) }
                            )
                        }
                    }
                }
                BlockDivider(inset: 0)
                // Add bar embedded cleanly inside the bottom of the words card.
                HStack(spacing: 8) {
                    TextField(L10n.tr("Write as"), text: $written, prompt: Text(L10n.tr("Word or name")))
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                        .accessibilityLabel(L10n.tr("Write as"))
                        .onSubmit(addWord)
                    TextField(L10n.tr("Heard as"), text: $spoken, prompt: Text(L10n.tr("Heard as (optional)")))
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                        .accessibilityLabel(L10n.tr("Heard as"))
                        .onSubmit(addWord)
                    Button(L10n.tr("Add"), action: addWord)
                        .buttonStyle(InkButtonStyle())
                        .disabled(!canAddWord)
                        .accessibilityLabel(L10n.tr("Add word"))
                        .accessibilityHint(addWordHint)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                if canAddWord && !spoken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    replacementPreview
                }
            } accessory: {
                HStack(spacing: 6) {
                    Button {
                        showImporter = true
                    } label: {
                        Text(LabelCase.text(L10n.tr("Import…"))).textCase(nil)
                    }
                    .buttonStyle(QuietButtonStyle())
                    .disabled(!state.isDictionaryEditable)
                    .accessibilityHint(L10n.tr("Adds phrases from a Ramble dictionary file"))

                    Button {
                        guard let data = try? state.exportedDictionary() else { return }
                        exportDocument = DictionaryTransferFile(data: data)
                        showExporter = true
                    } label: {
                        Text(LabelCase.text(L10n.tr("Export…"))).textCase(nil)
                    }
                    .buttonStyle(QuietButtonStyle())
                    .disabled(state.replacements.isEmpty && state.snippets.isEmpty)
                    .accessibilityHint(L10n.tr("Saves all phrases and snippets to a file"))

                    Button {
                        syncLinkCopied = false
                        showPhoneSync.toggle()
                    } label: {
                        Text(LabelCase.text(L10n.tr("Sync to iPhone"))).textCase(nil)
                    }
                    .buttonStyle(QuietButtonStyle())
                    .disabled(state.replacements.isEmpty && state.snippets.isEmpty)
                    .accessibilityHint(L10n.tr("Sync your words and snippets to iPhone without cloud storage"))
                    .popover(isPresented: $showPhoneSync, arrowEdge: .bottom) {
                        DictionarySyncPopover(
                            state: state,
                            syncLinkCopied: $syncLinkCopied
                        )
                    }
                }
            }

            let snippetsTitle = state.snippets.isEmpty
                ? L10n.tr("Voice snippets")
                : "\(L10n.tr("Voice snippets")) · \(state.snippets.count)"

            BlockSection(
                snippetsTitle,
                footer: L10n.tr("Say a short phrase such as “my calendar” to expand it verbatim into a link, address, or template. Expands completely offline.")
            ) {
                if state.snippets.isEmpty {
                    VStack(spacing: 8) {
                        ToolIcon(symbol: "text.badge.plus", size: 24)
                            .foregroundStyle(Bauspiel.Palette.grey)
                        Text(L10n.tr("No voice snippets yet"))
                            .bauspiel(Bauspiel.Typography.label)
                            .foregroundStyle(Bauspiel.Palette.grey)
                        Text(L10n.tr("Add a trigger phrase on the left and the exact text or link to insert on the right."))
                            .font(.detail)
                            .foregroundStyle(Bauspiel.Palette.grey)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 380)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                    .padding(.horizontal, 20)
                    .accessibilityElement(children: .combine)
                } else {
                    ForEach(Array(state.snippets.enumerated()), id: \.element.id) { index, snippet in
                        if index > 0 { BlockDivider(inset: 16) }
                        VoiceSnippetRow(
                            snippet: snippet,
                            isEditable: state.areSnippetsEditable,
                            onDelete: { removeSnippet(snippet) }
                        )
                    }
                }
                BlockDivider(inset: 0)
                HStack(spacing: 8) {
                    TextField(L10n.tr("When I say"), text: $snippetTrigger, prompt: Text(L10n.tr("Trigger phrase")))
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                        .frame(maxWidth: 180)
                        .accessibilityLabel(L10n.tr("When I say"))
                        .onSubmit(addSnippet)
                    ToolIcon(symbol: "arrow.right", size: 14)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .accessibilityHidden(true)
                    TextField(L10n.tr("Insert text"), text: $snippetExpansion, prompt: Text(L10n.tr("Exact text, link, or template")))
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                        .accessibilityLabel(L10n.tr("Insert text"))
                        .onSubmit(addSnippet)
                    Button(L10n.tr("Add"), action: addSnippet)
                        .buttonStyle(InkButtonStyle())
                        .disabled(!canAddSnippet)
                        .accessibilityLabel(L10n.tr("Add voice snippet"))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }

            BlockSection(
                L10n.tr("Personalization"),
                footer: L10n.tr("Off unless you turn it on. Ramble reads only the text field you are dictating into, and only on this Mac.")
            ) {
                BlockRow(
                    title: L10n.tr("Learn from your edits"),
                    symbol: "pencil.and.outline"
                ) {
                    Toggle("", isOn: $state.learnFromEdits)
                        .labelsHidden()
                        .toggleStyle(BlockSwitchStyle())
                        .accessibilityLabel(L10n.tr("Learn from your edits"))
                        .accessibilityHint(L10n.tr("Reads back the field it pasted into, to learn words you fix by hand"))
                }
                BlockRow(
                    title: L10n.tr("Use focused field context"),
                    symbol: "text.viewfinder"
                ) {
                    Toggle("", isOn: $state.useFieldContext)
                        .labelsHidden()
                        .toggleStyle(BlockSwitchStyle())
                        .accessibilityLabel(L10n.tr("Use focused field context"))
                        .accessibilityHint(L10n.tr("Reads the active text field at dictation start to bias names and code terms for that take only"))
                }
            }
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.json]
        ) { result in
            switch result {
            case let .success(url):
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if url.isFileURL, let data = FileManager.default.contents(atPath: url.path) {
                    state.importDictionary(from: data)
                } else {
                    state.reportDictionaryFileProblem(L10n.tr("The file couldn't be opened."))
                }
            case let .failure(error):
                state.reportDictionaryFileProblem(
                    L10n.tr("The file couldn't be opened: %@", String(describing: error.localizedDescription))
                )
            }
        }
        .fileExporter(
            isPresented: $showExporter,
            document: exportDocument,
            contentType: .json,
            defaultFilename: L10n.tr("Ramble Dictionary")
        ) { result in
            if case let .failure(error) = result {
                state.reportDictionaryFileProblem(
                    L10n.tr("The dictionary couldn't be exported: %@", String(describing: error.localizedDescription))
                )
            }
        }
        .userActivity(
            DictionarySyncLink.handoffActivityType,
            isActive: !state.replacements.isEmpty || !state.snippets.isEmpty
        ) { activity in
            activity.title = L10n.tr("Ramble Dictionary")
            activity.isEligibleForHandoff = true
            if let payload = try? DictionarySyncLink.handoffPayload(state.replacements, snippets: state.snippets) {
                activity.userInfo = ["bundle": payload]
            }
        }
    }

    private func filteredWordGroups(_ groups: [DictionaryWordGroup]) -> [DictionaryWordGroup] {
        let needle = wordQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return groups }
        return groups.filter { group in
            if group.written.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
                return true
            }
            return group.entries.contains {
                $0.spoken.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
        }
    }

    private func removeReplacement(_ replacement: DictionaryReplacement) {
        state.removeReplacements(ids: [replacement.id])
    }

    private func removeWordGroup(_ group: DictionaryWordGroup) {
        state.removeReplacements(ids: Set(group.entries.map(\.id)))
    }

    /// Preview the exact pair that the Add action will save, without
    /// requesting microphone access or writing to the dictionary.
    private var replacementPreview: some View {
        let heard = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = written.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(L10n.tr("You say")).foregroundStyle(Bauspiel.Palette.secondary)
                Text(heard)
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(L10n.tr("It types")).foregroundStyle(Bauspiel.Palette.secondary)
                Text(result).fontWeight(.medium)
            }
        }
        .font(.body)
        .foregroundStyle(Bauspiel.Palette.ink)
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
        .accessibilityElement(children: .combine)
    }

    private var canAddWord: Bool {
        !written.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && state.isDictionaryEditable
    }

    private var addWordHint: String {
        if !state.isDictionaryEditable {
            return L10n.tr("The dictionary can't be edited until the previous data has been read")
        }
        return canAddWord
            ? L10n.tr("Adds this word to future dictations")
            : L10n.tr("Enter a word or name")
    }

    private func addWord() {
        guard canAddWord else { return }
        state.addDictionaryWord(written: written, heardAs: spoken)
        written = ""
        spoken = ""
    }

    private var canAddSnippet: Bool {
        !snippetTrigger.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !snippetExpansion.isEmpty
            && state.areSnippetsEditable
    }

    private func addSnippet() {
        guard canAddSnippet else { return }
        state.addSnippet(trigger: snippetTrigger, expansion: snippetExpansion)
        snippetTrigger = ""
        snippetExpansion = ""
    }

    private func removeSnippet(_ snippet: VoiceSnippet) {
        guard let index = state.snippets.firstIndex(of: snippet) else { return }
        state.removeSnippets(at: IndexSet(integer: index))
    }
}

private struct VoiceSnippetRow: View {
    let snippet: VoiceSnippet
    let isEditable: Bool
    let onDelete: () -> Void

    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 10) {
            Text(snippet.trigger)
                .bauspiel(Bauspiel.Typography.label)
                .foregroundStyle(Bauspiel.Palette.grey)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Bauspiel.Palette.page, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
            ToolIcon(symbol: "arrow.right", size: 12)
                .foregroundStyle(Bauspiel.Palette.grey)
                .accessibilityHidden(true)
            Text(snippet.expansion)
                .font(.system(size: 13).monospaced())
                .lineLimit(2)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            Button(action: onDelete) {
                ToolIcon(symbol: "trash")
                    .foregroundStyle(isHovered ? Bauspiel.Palette.ink : Bauspiel.Palette.grey)
                    .frame(width: Bauspiel.Size.target, height: Bauspiel.Size.target)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!isEditable)
            .accessibilityLabel(L10n.tr("Delete snippet “%@”", String(describing: snippet.trigger)))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .frame(minHeight: 44)
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .contain)
    }
}

private struct DictionaryWordRow: View {
    let group: DictionaryWordGroup
    let isEditable: Bool
    let onDeleteWord: () -> Void
    let onDeleteVariant: (DictionaryReplacement) -> Void

    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let variants = group.variants
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(group.written)
                    .bauspiel(Bauspiel.Typography.label)
                    .foregroundStyle(Bauspiel.Palette.ink)
                Spacer(minLength: 8)
                if group.isTextOnly {
                    LabelText(LabelCase.text(L10n.tr("text only")), role: Bauspiel.Typography.smallLabel)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Bauspiel.Palette.page, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
                        .help(L10n.tr("Text only — replaces exact matches without guiding speech recognition"))
                }
                Button(action: onDeleteWord) {
                    ToolIcon(symbol: "trash")
                        .foregroundStyle(isHovered ? Bauspiel.Palette.ink : Bauspiel.Palette.grey)
                        .frame(width: Bauspiel.Size.target, height: Bauspiel.Size.target)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!isEditable)
                .accessibilityLabel(L10n.tr("Delete word “%@”", group.written))
            }

            if !variants.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Text(L10n.tr("heard as"))
                        .font(.small)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .fixedSize()
                        .padding(.top, 4)
                    DictionaryChipFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                        ForEach(variants) { variant in
                            DictionaryVariantChip(
                                spoken: variant.spoken,
                                canRemove: isEditable && group.entries.count > 1,
                                onRemove: { onDeleteVariant(variant) }
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.bottom, 4)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, variants.isEmpty ? 6 : 8)
        .frame(minHeight: 44)
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilitySummary(variants: variants))
    }

    private func accessibilitySummary(variants: [DictionaryReplacement]) -> String {
        guard !variants.isEmpty else {
            return L10n.tr("Word “%@”", group.written)
        }
        let joined = variants.map(\.spoken).joined(separator: ", ")
        return group.isTextOnly
            ? L10n.tr("Word “%@”, heard as %@, text only — not used to help recognition", group.written, joined)
            : L10n.tr("Word “%@”, heard as %@", group.written, joined)
    }
}

private struct DictionaryVariantChip: View {
    let spoken: String
    let canRemove: Bool
    let onRemove: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 4) {
            Text(spoken)
                .bauspiel(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.grey)
                .lineLimit(1)
            if canRemove {
                Button(action: onRemove) {
                    ToolIcon(symbol: "xmark", size: 11)
                        .foregroundStyle(isHovered ? Bauspiel.Palette.ink : Bauspiel.Palette.grey.opacity(0.75))
                        .frame(width: 14, height: 14)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.tr("Remove variant “%@”", spoken))
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, canRemove ? 5 : 8)
        .padding(.vertical, 3)
        .background(
            Bauspiel.Palette.page,
            in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous)
        )
        .onHover { isHovered = $0 }
    }
}

private struct DictionaryChipFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 6

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let childProposal = ProposedViewSize(width: maxWidth.isFinite ? maxWidth : nil, height: nil)
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(childProposal)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            usedWidth = max(usedWidth, x + size.width)
            x += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(
            width: maxWidth.isFinite ? maxWidth : usedWidth,
            height: y + rowHeight
        )
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        let childProposal = ProposedViewSize(width: bounds.width, height: nil)
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(childProposal)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: x, y: y),
                proposal: ProposedViewSize(width: min(size.width, bounds.width), height: size.height)
            )
            x += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

private struct DictionaryTransferFile: FileDocument, Transferable {
    static let readableContentTypes: [UTType] = [.json]

    var data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .json) { $0.data }
            .suggestedFileName("Ramble Dictionary.json")
    }
}

/// Zero-cloud sync popover: QR code for instant iPhone camera scan, native
/// AirDrop file sharing, and local Continuity Handoff hint.
struct DictionarySyncPopover: View {
    @ObservedObject var state: AppState
    @Binding var syncLinkCopied: Bool

    private var syncURL: URL? {
        try? state.dictionarySyncURL()
    }

    private var qrImage: NSImage? {
        guard let url = syncURL,
              url.absoluteString.count <= DictionarySyncLink.recommendedQRMaxLength else {
            return nil
        }
        return Self.makeQRCode(from: url.absoluteString)
    }

    var body: some View {
        VStack(alignment: .center, spacing: 14) {
            Text(L10n.tr("Sync to iPhone or another Mac"))
                .bauspiel(Bauspiel.Typography.label, weight: .semibold)

            if let qrImage {
                Image(nsImage: qrImage)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 176, height: 176)
                    .padding(12)
                    // A code reads only dark on light, in either theme.
                    .background(Color.white, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.large, style: .continuous))

                Text(L10n.tr("Scan with iPhone Camera to merge your words and snippets offline."))
                    .font(.detail)
                    .foregroundStyle(Bauspiel.Palette.grey)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(L10n.tr("Your dictionary is large for a QR code. Share the JSON file via AirDrop or open Ramble on a nearby iPhone via Handoff."))
                    .font(.detail)
                    .foregroundStyle(Bauspiel.Palette.grey)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                if let data = try? state.exportedDictionary() {
                    ShareLink(
                        item: DictionaryTransferFile(data: data),
                        preview: SharePreview(L10n.tr("Ramble Dictionary"))
                    ) {
                        ToolLabel(L10n.tr("Share…"), symbol: "square.and.arrow.up")
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(InkButtonStyle())
                }

                Button {
                    if state.copyDictionarySyncLink() {
                        syncLinkCopied = true
                    }
                } label: {
                    ToolLabel(
                        syncLinkCopied ? L10n.tr("Copied") : L10n.tr("Copy link"),
                        symbol: "doc.on.doc",
                        done: syncLinkCopied
                    )
                    .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(SoftButtonStyle())
                .disabled(syncURL == nil)
            }

            Text(L10n.tr("Nearby iPhones signed into the same Apple Account can also pick this up through Handoff."))
                .font(.small)
                .foregroundStyle(Bauspiel.Palette.grey)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(width: 304)
    }

    private static func makeQRCode(from string: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: scaled.extent.width, height: scaled.extent.height))
    }
}

// MARK: - About

private struct AboutView: View {
    @ObservedObject var state: AppState
    @ObservedObject var updater: SparkleUpdater
    let restartOnboarding: () -> Void
    @State private var showDeleteConfirmation = false
    @State private var showHebrewRemovalConfirmation = false
    @State private var showsCredits = false
    @State private var showsStats = false
    @State private var versionCopied = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openWindow) private var openWindow

    static let sourceURL = URL(string: "https://github.com/mikwiseman/openramble")!

    private var version: String {
        let info = Bundle.main.infoDictionary
        let marketing = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return L10n.tr("Version %@ (%@)", String(describing: marketing), String(describing: build))
    }

    private func copyVersion() {
        try? HostOnlyPasteboard().copyHostOnly(version)
        versionCopied = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1500))
            versionCopied = false
        }
    }

    var body: some View {
        BlockPage {
            // Who this is: the mark on the page, the name, the version.
            HStack(spacing: 18) {
                BrandMarkGlyph(size: 40)
                    .frame(width: 68, height: 68)
                    .background(Bauspiel.Palette.page, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.large, style: .continuous))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 6) {
                    LabelText("Ramble", role: Bauspiel.Typography.display)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .accessibilityAddTraits(.isHeader)
                    Text(L10n.tr("Hears you, not the room."))
                        .bauspiel(Bauspiel.Typography.body)
                        .foregroundStyle(Bauspiel.Palette.grey)
                    HStack(spacing: 12) {
                        Button(action: copyVersion) {
                            HStack(spacing: 6) {
                                if versionCopied {
                                    SignView(sign: .done, size: 16)
                                } else {
                                    ToolIcon(symbol: "doc.on.doc")
                                }
                                Text(versionCopied ? L10n.tr("Version copied") : version)
                                    .bauspiel(Bauspiel.Typography.meta)
                                    .textCase(nil)
                            }
                        }
                        .buttonStyle(SoftButtonStyle())
                        .help(L10n.tr("Copy version"))

                        HStack(spacing: 6) {
                            ToolIcon(symbol: "laptopcomputer")
                            Text(L10n.tr("All on this Mac"))
                                .bauspiel(Bauspiel.Typography.note)
                        }
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(L10n.tr("All on this Mac"))
                    }
                    .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentBlock(padding: 22)

            BlockSection(
                L10n.tr("Speech model"),
                footer: L10n.tr("The speech model runs on this Mac for speech recognition and speaker identification. Audio stays offline and never leaves your computer.")
            ) {
                ModelStatusView(
                    status: ModelStatus.make(
                        state: state.modelState,
                        preparation: state.enginePreparation,
                        place: .settings,
                        downloadMegabytes: state.remainingDownloadMegabytes,
                        isEngineReady: state.isEngineReady,
                        isPreparingEngine: state.isPreparingEngine,
                        hasMirror: state.modelHasMirror,
                        modelName: state.activeModelName.isEmpty ? state.availableUpgradeName : state.activeModelName,
                        isUsingPrevious: state.isUsingPreviousModel,
                        speakerState: state.diarizationModelState,
                        speakerMegabytes: state.diarizationModelMegabytes
                    ),
                    symbol: "waveform.circle",
                    install: state.installModel,
                    cancel: state.cancelModelInstall,
                    delete: { showDeleteConfirmation = true }
                )
                if let upgrade = state.upgradeState {
                    BlockDivider(inset: 56)
                    ModelStatusView(
                        status: ModelStatus.upgrade(
                            state: upgrade,
                            downloadMegabytes: state.remainingDownloadMegabytes,
                            modelName: state.availableUpgradeName
                        ),
                        symbol: "sparkles",
                        install: state.installModel,
                        cancel: state.cancelModelInstall,
                        delete: {}
                    )
                }
            }
            .confirmationDialog(
                L10n.tr("Delete the speech model?"),
                isPresented: $showDeleteConfirmation,
                titleVisibility: .visible
            ) {
                Button(L10n.tr("Delete speech model…"), role: .destructive) { state.deleteModel() }
                Button(L10n.tr("Cancel"), role: .cancel) {}
            } message: {
                Text(L10n.tr("Dictation and speaker identification stop working until you download the %@ MB model again.", String(describing: state.fullModelDownloadMegabytes)))
            }

            if state.isHebrewModelAvailable {
                BlockSection(
                    L10n.tr("More languages"),
                    footer: L10n.tr("The speech model hears 25 European languages and tells them apart by itself. Hebrew needs a model of its own.")
                ) {
                    ModelStatusView(
                        status: ModelStatus.hebrew(
                            state: state.hebrewModelState,
                            place: .settings,
                            downloadMegabytes: state.hebrewModelMegabytes,
                            hasKeyboard: state.hasHebrewKeyboard
                        ),
                        symbol: "globe",
                        install: state.installHebrewModel,
                        cancel: state.cancelHebrewModelInstall,
                        delete: { showHebrewRemovalConfirmation = true },
                        openKeyboardSettings: state.openKeyboardSettings
                    )
                }
                .confirmationDialog(
                    L10n.tr("Remove Hebrew?"),
                    isPresented: $showHebrewRemovalConfirmation,
                    titleVisibility: .visible
                ) {
                    Button(L10n.tr("Remove"), role: .destructive) { state.deleteHebrewModel() }
                    Button(L10n.tr("Cancel"), role: .cancel) {}
                } message: {
                    Text(L10n.tr("Dictation in other languages keeps working. Getting Hebrew back is another %@ MB over the network.", String(describing: state.hebrewModelMegabytes)))
                }
            }

            BlockSection(L10n.tr("Guide")) {
                BlockRow(
                    title: L10n.tr("Ramble Stats"),
                    detail: L10n.tr("Local WPM, time reclaimed, and your shareable Bauspiel card."),
                    symbol: "chart.bar.xaxis"
                ) {
                    Button(L10n.tr("Open stats")) {
                        showsStats = true
                    }
                    .buttonStyle(SoftButtonStyle())
                }
                BlockDivider(inset: 54)
                BlockRow(
                    title: L10n.tr("How Ramble works"),
                    detail: L10n.tr("Shortcuts, voice commands, Clean-up, and meeting tools."),
                    symbol: "book.pages"
                ) {
                    Button(L10n.tr("Open guide")) {
                        openWindow(id: FeatureGuideWindowView.windowID)
                        WindowFronting.raiseOpenedWindow(id: FeatureGuideWindowView.windowID)
                    }
                    .buttonStyle(SoftButtonStyle())
                }
                BlockDivider(inset: 54)
                BlockRow(
                    title: L10n.tr("Show Welcome again…"),
                    detail: L10n.tr("Revisit setup, try dictation, and see how meetings and shortcuts work."),
                    symbol: "questionmark.circle"
                ) {
                    Button(L10n.tr("Start again")) {
                        restartOnboarding()
                        openWindow(id: "onboarding")
                        WindowFronting.raiseOpenedWindow(id: "onboarding")
                    }
                    .buttonStyle(SoftButtonStyle())
                    .accessibilityHint(L10n.tr("Shows Welcome again from the beginning"))
                }
            }

            BlockSection(
                L10n.tr("Updates"),
                footer: L10n.tr("Checks once a day. The check sends the app version and your IP address, nothing else. Turn it off to stop all scheduled network use.")
            ) {
                BlockRow(
                    title: L10n.tr("Check for updates automatically"),
                    symbol: "arrow.triangle.2.circlepath"
                ) {
                    HStack(spacing: 10) {
                        Button(L10n.tr("Check now"), action: updater.checkForUpdates)
                            .buttonStyle(SoftButtonStyle())
                            .disabled(!updater.canCheckForUpdates)
                        Toggle("", isOn: $updater.automaticChecksEnabled)
                            .labelsHidden()
                            .toggleStyle(BlockSwitchStyle())
                            .accessibilityLabel(L10n.tr("Check for updates automatically"))
                            .accessibilityHint(L10n.tr("The only switch that changes the app's network behavior"))
                            .disabled(updater.startupFailure != nil)
                    }
                }
                if let failure = updater.startupFailure {
                    BlockDivider(inset: 54)
                    SetupRow(
                        glyph: .attention,
                        title: L10n.tr("Updates are not working"),
                        detail: failure,
                        spoken: (L10n.tr("Updates are not working. %@", String(describing: failure)), ""),
                        action: { EmptyView() },
                        below: { EmptyView() }
                    )
                }
            }

            BlockSection(L10n.tr("Licences")) {
                BlockCell {
                    DisclosureGroup(L10n.tr("Model and library credits"), isExpanded: $showsCredits) {
                        VStack(alignment: .leading, spacing: 7) {
                            Text(L10n.tr("Speech recognition runs on Ramble’s own local engine (Metal on Apple silicon, CPU on Intel). Sparkle is licensed under MIT."))
                            Text(L10n.tr("OpenRamble Voice v5, fine-tuned from Parakeet Ultra © Moondream and Parakeet TDT 0.6B v3 © NVIDIA, licensed under CC BY 4.0."))
                            Text(L10n.tr("The optional Hebrew model is Parakeet TDT 0.6B v3 Hebrew © Yakov Kolani, licensed under CC BY 4.0, trained on ivrit.ai audio. GGUF conversion by vladkens."))
                            Text(L10n.tr("Speaker identification uses pyannote segmentation (MIT) and WeSpeaker ResNet34 (CC BY 4.0), CoreML conversions by FluidInference."))
                        }
                        .font(.detail)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .lineSpacing(2)
                        .padding(.top, 8)
                    }
                    .bauspiel(Bauspiel.Typography.label)
                }
                BlockDivider(inset: 16)
                BlockRow(
                    title: L10n.tr("View source on GitHub"),
                    symbol: "chevron.left.forwardslash.chevron.right"
                ) {
                    Link(destination: Self.sourceURL) {
                        HStack(spacing: 4) {
                            Text("github.com/mikwiseman/openramble")
                                .font(.detail)
                                .foregroundStyle(Bauspiel.Palette.grey)
                            ToolIcon(symbol: "arrow.up.right", size: 12)
                                .foregroundStyle(Bauspiel.Palette.grey)
                        }
                    }
                }
            }
        }
        .task { await state.refreshModelState() }
        .sheet(isPresented: $showsStats) {
            BauspielStatsSheet(state: state)
        }
    }
}
