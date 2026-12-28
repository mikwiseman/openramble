import DictationCore
import SwiftUI

private enum SettingsFocus: Hashable {
    case search
}

/// Every setting on one page. The search field and five tabs stay at the top
/// while it scrolls: the tabs say which group is being read, and typing filters
/// down to the matching real rows under their group headings.
struct SettingsPage: View {
    var state: AppState
    @Bindable var window: WindowModel

    /// The group that the tabs show.
    @State private var read = SettingsGroup.dictation
    /// The groups whose head has passed under the tabs.
    @State private var begun: Set<SettingsGroup> = []
    @State private var isAtEnd = false
    /// Counts the ways to a place. While one is on, the groups that pass by are
    /// not read.
    @State private var trip = 0
    @State private var isLed = false
    /// The setting that a search pointed at.
    @State private var lit: Setting?
    @State private var tabsHeight: CGFloat = 107
    @State private var height: CGFloat = 600
    /// What the person typed into Settings' own search field. Never logged.
    @State private var query = ""
    /// Where the page stood before a search began, restored when cleared.
    @State private var groupBeforeSearch: SettingsGroup?
    @FocusState private var focus: SettingsFocus?
    @Environment(\.windowShape) private var shape
    @Environment(\.accessibilityReduceMotion) private var still

    private nonisolated static let space = "settings"
    private nonisolated static let topID = "settings-top"
    /// The top of the sheet lies under the window's own bar, which takes the
    /// clicks. The page scrolls below it, so that the search and tabs can be
    /// pressed.
    private static let bar = WindowSize.bar - WindowSize.margin

    private var isSearching: Bool { !SettingsFinder.isQueryEmpty(query) }

    var body: some View {
        let result = SettingsPlan.search(
            query,
            showsReadsMyLips: state.showsReadsMyLipsSetting,
            showsLearnMyLips: state.showsLearnMyLipsSetting,
            showsForgetLips: state.showsForgetLearnedLipsSetting,
            language: L10n.shared.language
        )
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    PageTitle(L10n.tr("Settings"))
                        .padding(.top, max(0, shape.top - Self.bar))
                        .id(Self.topID)
                    Section {
                        switch result {
                        case .wholePage:
                            groups
                        case let .matches(sections):
                            searchResults(sections)
                        case .nothingFound:
                            Text(L10n.tr("Nothing found"))
                                .written(WindowType.text, Bauspiel.Palette.secondary)
                                .padding(.top, 16)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } header: {
                        header(proxy)
                    }
                }
                .frame(maxWidth: WindowSize.page - shape.side * 2, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, shape.side)
                .padding(.bottom, 32)
            }
            .coordinateSpace(.named(Self.space))
            // The rows end under the header and not above it.
            .clipped()
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { height = $0 }
            .onAppear {
                arrive(proxy, isMoving: false)
                if window.settingsSearchCalls > window.answeredSettingsSearchCalls {
                    window.answeredSettingsSearchCalls = window.settingsSearchCalls
                    Task { @MainActor in focus = .search }
                }
            }
            .onDisappear { window.isTypingSettingsSearch = false }
            .task {
                // The rows have their places only after the page was laid out
                // once.
                try? await Task.sleep(for: .milliseconds(60))
                arrive(proxy, isMoving: false)
                show(window.pointedSetting, proxy)
            }
            .onChange(of: focus) { _, now in window.isTypingSettingsSearch = now == .search }
            .onChange(of: window.settingsSearchCalls) { _, calls in
                window.answeredSettingsSearchCalls = calls
                focus = .search
            }
            .onChange(of: isSearching) { _, searching in
                if searching {
                    groupBeforeSearch = read
                    begun = []
                    isAtEnd = false
                } else {
                    restoreAfterSearch(proxy)
                }
            }
            .onChange(of: window.settingsGroup) { _, group in
                // Another page or the menu asks for a group while this one is
                // open.
                guard !isSearching else { return }
                if group != read, window.pointedSetting == nil { lead(to: group, proxy) }
            }
            .onChange(of: window.pointedSetting) { _, setting in show(setting, proxy) }
            .onExitCommand(perform: query.isEmpty ? nil : { query = "" })
        }
        .padding(.top, Self.bar)
        // Keep even the middle rows clear of Record while scrolling.
        .padding(.bottom, shape.lift)
    }

    // MARK: Parts

    private func header(_ proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            SearchWell(
                text: $query,
                focus: $focus,
                focusedValue: .search,
                onEscapeWhenEmpty: { focus = nil }
            )
            .padding(.top, 14)
            .padding(.bottom, isSearching ? 10 : 0)

            if !isSearching {
                TextTabs(name: L10n.tr("Settings"), options: SettingsGroup.allCases, choice: read, title: { $0.title }) { group in
                    lead(to: group, proxy)
                }
                .padding(.top, 12)
                .padding(.bottom, 10)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // The rows go under it, with the ring of a row that has the keyboard.
        .background { Bauspiel.Palette.sheet.padding(.horizontal, -16) }
        .overlay(alignment: .bottom) {
            SheetFade(edge: .top, height: 12).padding(.horizontal, -16).offset(y: 12)
        }
        .onGeometryChange(for: CGFloat.self, of: \.size.height) { tabsHeight = $0 }
    }

    private func searchResults(_ sections: [SettingsFinder.GroupMatches<SettingsGroup, Setting>]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(sections, id: \.group) { section in
                Text(section.group.title)
                    .written(WindowType.smallStrong, Bauspiel.Palette.caption)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, section.group == sections.first?.group ? 12 : 28)
                    .padding(.bottom, 4)
                ForEach(section.matches) { setting in
                    SettingsRow(setting: setting, state: state, window: window)
                        .id(setting)
                }
            }
        }
    }

    private var groups: some View {
        let line = tabsHeight + 1
        let end = height - 32 + 2
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(SettingsGroup.allCases) { group in
                // Where a tab leads.
                Color.clear.frame(height: 0).id(group)
                SettingsGroupRows(group: group, lit: lit, state: state, window: window)
                    .onGeometryChange(for: Bool.self) { geometry in
                        geometry.frame(in: .named(Self.space)).minY <= line
                    } action: { hasBegun in
                        if hasBegun { begun.insert(group) } else { begun.remove(group) }
                        follow()
                    }
            }
        }
        .onGeometryChange(for: Bool.self) { geometry in
            geometry.frame(in: .named(Self.space)).maxY <= end
        } action: { isThere in
            isAtEnd = isThere
            follow()
        }
    }

    // MARK: Reading and being led

    /// The tabs follow what is read.
    private func follow() {
        guard !isLed, !isSearching else { return }
        let now = SettingsPlan.read(begun: begun, isAtEnd: isAtEnd)
        guard now != read else { return }
        withAnimation(still ? nil : Bauspiel.Motion.slide) { read = now }
        window.settingsGroup = now
    }

    /// Brings the page back to the group it was reading before the search.
    private func restoreAfterSearch(_ proxy: ScrollViewProxy) {
        guard let saved = groupBeforeSearch else { return }
        groupBeforeSearch = nil
        read = saved
        window.settingsGroup = saved
        Task { @MainActor in
            // Wait for the tabs and full groups to lay out before scrolling back.
            try? await Task.sleep(for: .milliseconds(30))
            guard !isSearching else { return }
            if saved == .dictation {
                go(isMoving: false) { proxy.scrollTo(Self.topID, anchor: .top) }
            } else {
                lead(to: saved, proxy, isMoving: false)
            }
        }
    }

    /// The page opens where it was asked for.
    private func arrive(_ proxy: ScrollViewProxy, isMoving: Bool) {
        guard !isSearching, window.pointedSetting == nil, window.settingsGroup != .dictation else { return }
        lead(to: window.settingsGroup, proxy, isMoving: isMoving)
    }

    private func lead(to group: SettingsGroup, _ proxy: ScrollViewProxy, isMoving: Bool = true) {
        read = group
        window.settingsGroup = group
        // Its head stands right under the tabs.
        go(isMoving: isMoving) {
            proxy.scrollTo(group, anchor: UnitPoint(x: 0.5, y: tabsHeight / max(height, tabsHeight)))
        }
    }

    /// Scrolls to one setting and lights it for a moment.
    private func show(_ setting: Setting?, _ proxy: ScrollViewProxy) {
        guard let setting else { return }
        window.pointedSetting = nil
        guard setting.isShown(
            showsReadsMyLips: state.showsReadsMyLipsSetting,
            showsLearnMyLips: state.showsLearnMyLipsSetting,
            showsForgetLips: state.showsForgetLearnedLipsSetting
        ) else { return }
        if !query.isEmpty {
            groupBeforeSearch = nil
            query = ""
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(30))
                scrollAndLight(setting, proxy)
            }
            return
        }
        scrollAndLight(setting, proxy)
    }

    private func scrollAndLight(_ setting: Setting, _ proxy: ScrollViewProxy) {
        read = setting.group
        window.settingsGroup = setting.group
        go(isMoving: true) { proxy.scrollTo(setting, anchor: UnitPoint(x: 0.5, y: 0.4)) }
        lit = setting
        AccessibilityNotification.Announcement(setting.title).post()
        Task {
            try? await Task.sleep(for: .milliseconds(1200))
            if lit == setting { lit = nil }
        }
    }

    private func go(isMoving: Bool, _ scroll: () -> Void) {
        trip += 1
        isLed = true
        let own = trip
        withAnimation(isMoving && !still ? Bauspiel.Motion.move : nil, scroll)
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            if trip == own { isLed = false }
        }
    }
}

/// One group: its name, what is said about all of it, and its rows.
private struct SettingsGroupRows: View {
    let group: SettingsGroup
    let lit: Setting?
    var state: AppState
    let window: WindowModel

    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The first one stands right under its tab, which has the name.
            if group != .dictation {
                Text(group.title)
                    .written(WindowType.smallStrong, Bauspiel.Palette.caption)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 28)
                    // Words need more air under the head than rows, which bring
                    // their own.
                    .padding(.bottom, group == .privacy ? 10 : 4)
            }
            if group == .privacy {
                Text(state.offersExtraFiles
                    ? L10n.tr("Speech is recognized on this Mac. Ramble goes online only for updates and to download speech models, extra models, or lesson files you ask for. If you add another device, it syncs over your local network only.")
                    : L10n.tr("Speech is recognized on this Mac. Ramble goes online only for updates and to download speech models you ask for. If you add another device, it syncs over your local network only."))
                    .written(WindowType.text, Bauspiel.Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 600, alignment: .leading)
                    .padding(.bottom, 8)
            }
            ForEach(SettingsPlan.rows(
                of: group,
                showsReadsMyLips: state.showsReadsMyLipsSetting,
                showsLearnMyLips: state.showsLearnMyLipsSetting,
                showsForgetLips: state.showsForgetLearnedLipsSetting
            )) { setting in
                SettingsRow(setting: setting, state: state, window: window)
                    .background {
                        RoundedRectangle(cornerRadius: WindowSize.rowRadius, style: .continuous)
                            .fill(Bauspiel.Palette.well)
                            .padding(.horizontal, -12)
                            .opacity(lit == setting ? 1 : 0)
                            .animation(still ? nil : Bauspiel.Motion.move, value: lit)
                    }
                    .id(setting)
            }
        }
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
        case .whoIsHeard: HearsRow(state: state, window: window)
        case .voice: VoiceRow(state: state, window: window)
        case .readsMyLips: ReadsMyLipsRow(state: state)
        case .learnMyLips: LearnMyLipsRow(state: state)
        case .liveWords: LiveWordsRow(state: state)
        case .wordsPlace: WordsPlaceRow(state: state)
        case .windowSize: WindowSizeRow(state: state)
        case .handsFreeEnd: HandsFreeEndRow(state: state)
        case .quieterSound: turn(\.quieterSound, L10n.mac("Only on built-in speakers, unless Ramble detects a call"))
        case .pauseMusic: turn(\.autoPauseMedia, L10n.mac("Sound in a browser keeps playing"))
        case .startingApp: turn(\.targetAppLockEnabled, L10n.mac("Even if you look at another window"))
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
        case .version: VersionRow(updater: state.updater)
        case .problemLog: turn(\.detailedLogging, L10n.mac("Never your words"))
        case .report: ReportRow(state: state)
        case .howItWorks: HowItWorksRow()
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
