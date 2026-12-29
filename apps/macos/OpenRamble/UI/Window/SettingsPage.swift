import DictationCore
import SwiftUI

/// What most people ever change stands on the first page. Under it are the doors to the rest,
/// each a page of its own in the same place, with a way back.
struct SettingsPage: View {
    var state: AppState
    let window: WindowModel
    @Environment(\.windowShape) private var shape

    var body: some View {
        let group = window.settingsGroup
        ZStack(alignment: .topLeading) {
            // Nothing slides: the word "Settings" is on every page, and it stays where it is.
            SettingsGroupPage(group: group, state: state, window: window)
                .id(group)
                .transition(.opacity)
        }
        .animation(Bauspiel.Motion.quick, value: group)
        .background {
            if group != .dictation { keysBack }
        }
        .onChange(of: group) { _, group in
            // A setting that was asked for says its own name.
            if window.pointedSetting == nil { AccessibilityNotification.Announcement(group.pageTitle).post() }
        }
    }

    /// Command [ and Escape lead back from wherever the page was scrolled to. One button has one
    /// shortcut.
    private var keysBack: some View {
        ZStack {
            Button(L10n.mac("Back"), action: window.leaveSettingsGroup).keyboardShortcut("[", modifiers: .command)
            // Escape puts the list away first.
            Button(L10n.mac("Back"), action: window.leaveSettingsGroup)
                .keyboardShortcut(shape.isNarrow && shape.showsList ? nil : window.key(.cancelAction))
        }
        .opacity(0)
        .allowsHitTesting(false)
        .focusable(false)
        .accessibilityHidden(true)
    }
}

/// The title of the first page, and on an opened page the way to it: "Settings" stands where it
/// stood, now on a pill that leads back, and the name of the page follows it.
private struct SettingsTitle: View {
    let group: SettingsGroup
    let window: WindowModel
    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    private static let pillInset: CGFloat = 12

    var body: some View {
        HStack(spacing: 8) {
            if group == .dictation {
                PageTitle(group.pageTitle)
            } else {
                Button(action: window.leaveSettingsGroup) {
                    Text(SettingsGroup.dictation.pageTitle)
                        .written(WindowType.title, isHovered ? Bauspiel.Palette.ink : Bauspiel.Palette.secondary)
                        .fixedSize()
                        .padding(.horizontal, Self.pillInset)
                        .frame(minHeight: WindowSize.pill)
                        .background(isHovered ? Bauspiel.Palette.wellHi : Bauspiel.Palette.well, in: outline)
                        .modifier(ContrastEdge(shape: outline))
                        .contentShape(outline)
                }
                .buttonStyle(.plain)
                .focused($isFocused)
                .modifier(FocusRing(shape: outline, isShown: isFocused))
                .onHover { isHovered = $0 }
                .animation(Bauspiel.Motion.quick, value: isHovered)
                .help(L10n.mac("Back"))
                .accessibilityHint(L10n.mac("Back"))
                // The pill hangs into the margin, so that the word stays where it stood.
                .padding(.leading, -Self.pillInset)
                ToolIcon(symbol: "chevron.right", size: 18)
                    .foregroundStyle(Bauspiel.Palette.secondary)
                PageTitle(group.pageTitle)
            }
        }
        .frame(minHeight: WindowSize.pill)
    }

    private var outline: Capsule { Capsule(style: .circular) }
}

/// One page: its title, its rows in blocks, and on the first one the doors to the others.
private struct SettingsGroupPage: View {
    let group: SettingsGroup
    var state: AppState
    let window: WindowModel
    /// The row that a search pointed at.
    @State private var lit: Setting?
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        ScrollViewReader { proxy in
            PageScroll(spacing: 24) {
                head
                ForEach(SettingsPlan.blocks(rows)) { block in
                    VStack(alignment: .leading, spacing: 12) {
                        if let heading = block.id.heading { SettingsHeading(heading) }
                        SettingsBlock {
                            ForEach(block.rows) { setting in
                                SettingsRow(setting: setting, state: state, window: window)
                                    .padding(.horizontal, 16)
                                    .background { RowGlow(isShown: lit == setting, isStrong: true) }
                                    .id(setting)
                            }
                        }
                    }
                }
                if group == .dictation { doors }
            }
            .onChange(of: window.pointedSetting, initial: true) { _, setting in
                guard let setting, setting.group == group else { return }
                Task { await show(setting, proxy) }
            }
        }
    }

    private var rows: [Setting] {
        SettingsPlan.rows(
            of: group,
            showsReadsMyLips: state.showsReadsMyLipsSetting,
            showsLearnMyLips: state.showsLearnMyLipsSetting,
            showsForgetLips: state.showsForgetLearnedLipsSetting
        )
    }

    private var head: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsTitle(group: group, window: window)
            if group == .privacy {
                Text(L10n.tr("Your speech becomes text on this Mac, not on the internet. Ramble goes online only for updates and for downloads you ask for."))
                    .written(WindowType.text, Bauspiel.Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 600, alignment: .leading)
            }
        }
    }

    private var doors: some View {
        SettingsBlock {
            ForEach(SettingsGroup.opened) { next in
                DoorRow(title: next.pageTitle, hint: next.inside) { window.settingsGroup = next }
            }
        }
    }

    /// Scrolls to one setting and lights it for a moment.
    private func show(_ setting: Setting, _ proxy: ScrollViewProxy) async {
        // The rows have their places only after the page was laid out once.
        try? await Task.sleep(for: .milliseconds(60))
        guard window.pointedSetting == setting else { return }
        window.pointedSetting = nil
        guard rows.contains(setting) else { return }
        withAnimation(still ? nil : Bauspiel.Motion.move) {
            proxy.scrollTo(setting, anchor: UnitPoint(x: 0.5, y: 0.4))
        }
        lit = setting
        AccessibilityNotification.Announcement(setting.title).post()
        try? await Task.sleep(for: .milliseconds(1200))
        if lit == setting { lit = nil }
    }
}

/// The row of each setting. Every one is a view of its own, so that a change
/// draws one row again. A setting without a row does not compile.
private struct SettingsRow: View {
    let setting: Setting
    var state: AppState
    let window: WindowModel

    var body: some View {
        switch setting {
        case .key: KeyRow(state: state)
        case .microphone: MicrophoneRow(state: state)
        case .whoIsHeard: OnlyMeRow(state: state, window: window)
        case .voice: VoiceRow(state: state, window: window)
        case .readsMyLips: ReadsMyLipsRow(state: state, window: window)
        case .learnMyLips: LearnMyLipsRow(state: state)
        case .liveWords: LiveWordsRow(state: state)
        case .wordsPlace: WordsPlaceRow(state: state)
        case .windowSize: WindowSizeRow(state: state)
        case .handsFreeEnd: HandsFreeEndRow(state: state)
        case .quieterSound: turn(\.quieterSound, L10n.mac("Only on the Mac’s own speakers, and not during calls"))
        case .pauseMusic: turn(\.autoPauseMedia, L10n.mac("Music in a browser keeps playing."))
        case .spaceAfter: turn(\.appendsTrailingSpace)
        case .soundWhenNotLanded: turn(\.soundsEnabled)
        case .sendIt: SendItRow(state: state)
        case .callOffer: turn(\.detectCalls, L10n.mac("Nothing is recorded until you press Record."))
        case .knownVoices: KnownVoicesRow(state: state)
        case .recordKeys: keys(\.recordingShortcut, SettingsDefaults.recordingShortcut)
        case .screenKeys: keys(\.screenRecordingShortcut, SettingsDefaults.screenRecordingShortcut)
        case .momentKeys: keys(\.momentFlagShortcut, SettingsDefaults.momentFlagShortcut)
        case .pasteKeys: keys(\.lastTakeShortcut, SettingsDefaults.lastTakeShortcut)
        case .editKeys: keys(\.editSelectionShortcut, SettingsDefaults.editSelectionShortcut, hint: howToEdit)
        case .clicker: ClickerRow(triggers: state.hardwareTriggers)
        case .keep: KeepRow(state: state)
        case .cover: turn(\.coverHistoryText, L10n.mac("For when others can see your screen"))
        case .spotlight: turn(\.spotlightIndexingEnabled, L10n.mac("Only on this Mac"))
        case .everything: EverythingRow(state: state)
        case .permissions: PermissionsRow(state: state)
        case .devices: DevicesRow(state: state)
        case .appearance: AppearanceRow()
        case .language: LanguageRow()
        case .presence: PresenceRow(state: state)
        case .login: LoginRow(state: state)
        case .aiApps: AIAppsRow()
        case .commandLine: CommandLineRow()
        case .speechModel: SpeechModelRow(state: state)
        case .hebrew: HebrewRow(state: state)
        case .updates: UpdatesRow(updater: state.updater)
        case .tryEarly: EarlyRow(state: state)
        case .version: VersionRow(updater: state.updater)
        case .problemLog: turn(\.detailedLogging, L10n.mac("Only on this Mac, and never your words"))
        case .report: ReportRow(state: state)
        case .howItWorks: HowItWorksRow(state: state, window: window)
        case .credits: CreditsRow(state: state)
        }
    }

    private func turn(_ path: ReferenceWritableKeyPath<AppState, Bool>, _ hint: String? = nil) -> SettingSwitch {
        SettingSwitch(state: state, title: setting.title, path: path, hint: hint)
    }

    private func keys(
        _ path: ReferenceWritableKeyPath<AppState, KeyCombination?>, _ standard: KeyCombination?, hint: String? = nil
    ) -> KeysRow {
        KeysRow(state: state, setting: setting, path: path, standard: standard, hint: hint)
    }

    /// It works on a selection, and with a model that not every Mac has.
    private var howToEdit: String? {
        guard state.isOnDeviceIntelligenceAvailable else {
            return L10n.tr("On-device Apple Intelligence is not available on this Mac.")
        }
        return state.editSelectionShortcut.map {
            L10n.tr("Select text first, then press %@ and say how to edit it.", $0.displayString)
        }
    }
}
