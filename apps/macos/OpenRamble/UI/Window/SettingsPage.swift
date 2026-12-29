import DictationCore
import SwiftUI

/// What most people ever change stands on the first page. Under it are the doors to the rest,
/// each a page of its own in the same place, with a way back.
struct SettingsPage: View {
    var state: AppState
    let window: WindowModel
    @Environment(\.windowShape) private var shape
    @Environment(\.layoutDirection) private var direction
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let group = window.settingsGroup
        ZStack(alignment: .topLeading) {
            SettingsGroupPage(group: group, state: state, window: window)
                .id(group)
                .transition(.asymmetric(insertion: arrival(of: group), removal: .opacity))
            if group != .dictation {
                WayBack(window: window)
                    .padding(.leading, SettingsWay.leading(shape))
                    .padding(.top, shape.top)
                    .transition(.opacity)
            }
        }
        .animation(still ? Bauspiel.Motion.quick : Bauspiel.Motion.move, value: group)
        .onChange(of: group) { _, group in
            // A setting that was asked for says its own name.
            if window.pointedSetting == nil { AccessibilityNotification.Announcement(group.pageTitle).post() }
        }
    }

    /// A page comes from the side that its door or the way back points to.
    private func arrival(of group: SettingsGroup) -> AnyTransition {
        guard !still else { return .opacity }
        let ahead: CGFloat = direction == .leftToRight ? 16 : -16
        return .offset(x: group == .dictation ? -ahead : ahead).combined(with: .opacity)
    }
}

/// Where the way back stands. A wide page has room for it in the margin, so that nothing that
/// scrolls goes under it.
private enum SettingsWay {
    private static let gap: CGFloat = 8

    static func leading(_ shape: WindowShape) -> CGFloat {
        isInMargin(shape) ? shape.side - gap - WindowSize.pill : shape.side
    }

    /// What the title leaves free.
    static func inset(_ shape: WindowShape) -> CGFloat {
        isInMargin(shape) ? 0 : WindowSize.pill + gap + 4
    }

    private static func isInMargin(_ shape: WindowShape) -> Bool { shape.side >= WindowSize.pill + 2 * gap }
}

/// Back to the first page: this button, Command [ or Escape.
private struct WayBack: View {
    let window: WindowModel
    @Environment(\.windowShape) private var shape

    var body: some View {
        Button(action: goBack) { ToolIcon(symbol: "chevron.left", size: 18) }
            .buttonStyle(.pill(.soft, round: true))
            .keyboardShortcut("[", modifiers: .command)
            .help(L10n.mac("Back"))
            .accessibilityLabel(L10n.mac("Back"))
            .background {
                // One button has one shortcut.
                Button(L10n.mac("Back"), action: goBack)
                    .keyboardShortcut(isUnderTheList ? nil : window.key(.cancelAction))
                    .opacity(0)
                    .allowsHitTesting(false)
                    .focusable(false)
                    .accessibilityHidden(true)
            }
    }

    /// Escape puts the list away first.
    private var isUnderTheList: Bool { shape.isNarrow && shape.showsList }

    private func goBack() { window.settingsGroup = .dictation }
}

/// One page: its title, its rows in blocks, and on the first one the doors to the others.
private struct SettingsGroupPage: View {
    let group: SettingsGroup
    var state: AppState
    let window: WindowModel
    /// The row that a search pointed at.
    @State private var lit: Setting?
    @Environment(\.windowShape) private var shape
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
                                    .background { RowGlow(isShown: lit == setting) }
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
            PageTitle(group.pageTitle)
                .frame(minHeight: WindowSize.pill)
                .padding(.leading, group == .dictation ? 0 : SettingsWay.inset(shape))
            if group == .privacy {
                Text(L10n.tr("Your speech becomes text on this Mac, not on the internet. Ramble goes online only for updates and for downloads you ask for. If you add another device, they connect only over your own network."))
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
        let row = setting.row
        guard rows.contains(row) else { return }
        withAnimation(still ? nil : Bauspiel.Motion.move) {
            proxy.scrollTo(row, anchor: UnitPoint(x: 0.5, y: 0.4))
        }
        lit = row
        AccessibilityNotification.Announcement(setting.title).post()
        try? await Task.sleep(for: .milliseconds(1200))
        if lit == row { lit = nil }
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
        case .whoIsHeard, .voice: VoiceRow(state: state, window: window)
        case .readsMyLips: ReadsMyLipsRow(state: state, window: window)
        case .learnMyLips: LearnMyLipsRow(state: state)
        case .liveWords: LiveWordsRow(state: state)
        case .wordsPlace: WordsPlaceRow(state: state)
        case .windowSize: WindowSizeRow(state: state)
        case .handsFreeEnd: HandsFreeEndRow(state: state)
        case .quieterSound: turn(\.quieterSound, L10n.mac("Only on the Mac’s own speakers, and not during calls"))
        case .pauseMusic: turn(\.autoPauseMedia, L10n.mac("Music in a browser keeps playing"))
        case .spaceAfter: turn(\.appendsTrailingSpace)
        case .soundWhenNotLanded: turn(\.soundsEnabled)
        case .sendIt: SendItRow(state: state)
        case .callOffer: turn(\.detectCalls, L10n.mac("Nothing is recorded until you press Record"))
        case .knownVoices: KnownVoicesRow(state: state)
        case .recordKeys: keys(\.recordingShortcut, SettingsDefaults.recordingShortcut)
        case .screenKeys: keys(\.screenRecordingShortcut, SettingsDefaults.screenRecordingShortcut)
        case .momentKeys: keys(\.momentFlagShortcut, SettingsDefaults.momentFlagShortcut)
        case .pasteKeys: keys(\.lastTakeShortcut, SettingsDefaults.lastTakeShortcut)
        case .editKeys: keys(\.editSelectionShortcut, SettingsDefaults.editSelectionShortcut, hint: howToEdit)
        case .clicker: ClickerRow(triggers: state.hardwareTriggers)
        case .keep: KeepRow(state: state)
        case .cover: turn(\.coverHistoryText)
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
