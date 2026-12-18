import OpenRambleKit
import SwiftUI
import UniformTypeIdentifiers

/// Three-tab navigation: Dictate (the clean Stage), History (covered by default),
/// and Search. Opening Ramble always lands on Dictate so past words never appear
/// unasked.
struct HomeView: View {
    enum AppTab: Hashable {
        case dictate
        case history
        case dictionary
        case settings
        case search
    }

    @Environment(Dictation.self) private var dictation
    @Environment(TakeStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var selectedTab: AppTab = .dictate
    @State private var historyPath: [Take.ID] = []
    @State private var selectedHistoryID: Take.ID?
    @State private var searchPath: [Take.ID] = []
    @State private var showsSettings = false
    @State private var choosesFile = false
    @State private var query = ""
    @State private var shareItem: TakeShareItem?

    struct Kept: Equatable {
        let id: Take.ID
        let copiedAt: Date?
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            Tab("Dictate", systemImage: "mic.fill", value: AppTab.dictate) {
                StageView(
                    openSettings: {
                        if horizontalSizeClass == .regular {
                            selectedTab = .settings
                        } else {
                            showsSettings = true
                        }
                    },
                    openTake: { id in
                        selectedTab = .history
                        if horizontalSizeClass == .regular {
                            selectedHistoryID = id
                        } else {
                            historyPath = [id]
                        }
                    },
                    onShare: openShare
                )
            }

            Tab("History", systemImage: "clock.fill", value: AppTab.history) {
                HistoryTabView(
                    path: $historyPath,
                    selectedID: $selectedHistoryID,
                    openFile: { choosesFile = true },
                    onShare: openShare,
                    onStartDictation: {
                        selectedTab = .dictate
                        Task { await dictation.toggle() }
                    }
                )
            }

            if horizontalSizeClass == .regular {
                Tab("Dictionary", systemImage: "book.closed", value: AppTab.dictionary) {
                    NavigationStack {
                        WordsView()
                    }
                }

                Tab("Settings", systemImage: "slider.horizontal.3", value: AppTab.settings) {
                    SettingsView(showsCloseButton: false)
                }
            }

            Tab(value: AppTab.search, role: .search) {
                SearchTabView(path: $searchPath, query: $query)
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .tabBarMinimizeBehavior(.onScrollDown)
        .background {
            // Hardware keyboard shortcuts for iPad and external keyboards.
            Group {
                Button("") { selectedTab = .search }
                    .keyboardShortcut("f", modifiers: .command)
                Button("") {
                    selectedTab = .dictate
                    Task { await dictation.toggle() }
                }
                .keyboardShortcut("r", modifiers: .command)
            }
            .opacity(0)
            .accessibilityHidden(true)
        }
        .sheet(isPresented: $showsSettings) {
            SettingsView()
        }
        .sheet(item: $shareItem) { item in
            TakeShareSheet(item: item)
        }
        .fileImporter(isPresented: $choosesFile, allowedContentTypes: [.audio, .movie, .audiovisualContent]) { result in
            switch result {
            case let .success(url):
                Task { await dictation.open(file: url) }
            case let .failure(error):
                dictation.reportFilePickerFailure(error)
            }
        }
        .sensoryFeedback(trigger: dictation.isRecording) { _, recording in
            recording ? .start : .stop
        }
        .sensoryFeedback(.success, trigger: dictation.wordsArrived)
        .onChange(of: selectedTab) { oldTab, newTab in
            if oldTab == .dictate, newTab != .dictate {
                dictation.clearStageResult()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                dictation.clearStageResult()
                selectedHistoryID = nil
                query = ""
            }
        }
        .onChange(of: dictation.isRecording) { _, recording in
            if recording {
                selectedTab = .dictate
            }
        }
        .onChange(of: dictation.pendingSpotlightTakeID) { _, id in
            guard let id else { return }
            dictation.pendingSpotlightTakeID = nil
            selectedTab = .history
            if horizontalSizeClass == .regular {
                selectedHistoryID = id
            } else {
                historyPath = [id]
            }
        }
    }

    private func openShare(_ take: Take) {
        let audio = store.audioURL(for: take)
        if !take.hasWords, let audio {
            ShareSheetPresenter.shareTake(
                format: .audio,
                text: "",
                recordedAt: take.recordedAt,
                audioURL: audio,
                onFailure: { dictation.showMessage($0) }
            )
            return
        }
        shareItem = TakeShareItem(
            id: take.id,
            text: take.text,
            recordedAt: take.recordedAt,
            duration: take.duration,
            audioURL: audio
        )
    }
}

/// The Stage: ready, listening, or the single finished result. Never displays
/// earlier dictations.
private struct StageView: View {
    @Environment(Dictation.self) private var dictation
    @Environment(TakeStore.self) private var store
    @Environment(DiarizationSetup.self) private var diarization
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @AppStorage("iosHistoryMigrationNoteDismissed") private var migrationNoteDismissed = false
    @AppStorage("iosKeyboardCardDismissed") private var keyboardCardDismissed = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var keyboardReady = KeyboardBridge.hasKeyboardArrived()
    @State private var showsKeyboardSetup = false
    @State private var revealsSuppressed = false
    @State private var copiedLastChip = false
    @State private var showsVoiceLockTeaching = false
    let openSettings: () -> Void
    let openTake: (Take.ID) -> Void
    let onShare: (Take) -> Void

    private var lastRecentDictation: (recordedAt: Date, text: String)? {
        if let summary = dictation.lastDictationSummary,
           Date.now.timeIntervalSince(summary.recordedAt) < 86_400 {
            return summary
        }
        if let latest = store.takes.last(where: { $0.hasWords && $0.voiceLockSuppressed != true }),
           Date.now.timeIntervalSince(latest.recordedAt) < 86_400 {
            return (latest.recordedAt, latest.text)
        }
        return nil
    }

    private var voiceLockIsActive: Bool {
        dictation.isVoiceLockActiveForCurrentMicrophone
    }

    private var voiceLockHasOtherMicOnly: Bool {
        dictation.voiceLockProfileForActiveDevice == nil && !dictation.voiceLockProfiles.isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
                .padding(.horizontal, 20)
                .padding(.top, 12)

            Spacer(minLength: 16)

            centerContent
                .frame(maxWidth: 680)
                .padding(.horizontal, 24)

            Spacer(minLength: 16)

            bottomDeck
                .padding(.bottom, 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ZStack(alignment: .bottom) {
                Bauspiel.Palette.tone
                if !reduceTransparency, contrast != .increased {
                    RadialGradient(
                        colors: [Bauspiel.Palette.aura.opacity(dictation.isRecording ? 1.45 : 1.0), .clear],
                        center: .bottom,
                        startRadius: 12,
                        endRadius: 340
                    )
                    .allowsHitTesting(false)
                }
            }
            .ignoresSafeArea()
        }
        .toolbar(dictation.isRecording ? .hidden : .visible, for: .tabBar)
        .animation(reduceMotion ? nil : Bauspiel.Motion.move, value: dictation.isRecording)
        .onChange(of: dictation.stageResult?.id) { _, _ in
            revealsSuppressed = false
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                keyboardReady = KeyboardBridge.hasKeyboardArrived()
            }
        }
        .sheet(isPresented: $showsVoiceLockTeaching) {
            VoiceLockTeachingView(
                fresh: false,
                onSkip: { showsVoiceLockTeaching = false },
                onCompleted: { showsVoiceLockTeaching = false }
            )
        }
        .sheet(isPresented: $showsKeyboardSetup) {
            NavigationStack {
                ScrollView {
                    IOSKeyboardSetupCard()
                        .padding(20)
                }
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showsKeyboardSetup = false }
                    }
                }
            }
            .tint(Bauspiel.Palette.ink)
            .presentationDetents([.medium, .large])
        }
    }

    private var topBar: some View {
        FloatingGlassGroup {
            HStack {
                if dictation.isRecording {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(Bauspiel.Palette.live)
                            .frame(width: 8, height: 8)
                        RunningTime()
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 40)
                    .floatingGlassCapsule(interactive: false)

                    Spacer(minLength: 8)

                    if voiceLockIsActive {
                        HStack(spacing: 6) {
                            Image("ic-voice-lock")
                                .resizable()
                                .frame(width: 18, height: 18)
                                .foregroundStyle(Bauspiel.Palette.live)
                            Text("Following your voice")
                                .typeset(Bauspiel.Typography.smallLabel)
                                .foregroundStyle(Bauspiel.Palette.ink)
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 36)
                        .floatingGlassCapsule(interactive: false)
                    }
                } else {
                    Button {
                        if diarization.isReady && !voiceLockIsActive {
                            showsVoiceLockTeaching = true
                        } else {
                            openSettings()
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(voiceLockIsActive || (dictation.voiceLockEnabled && !voiceLockHasOtherMicOnly && diarization.isReady) ? "ic-voice-lock" : "ic-voice-lock-open")
                                .resizable()
                                .frame(width: 18, height: 18)
                                .foregroundStyle(voiceLockIsActive || (dictation.voiceLockEnabled && !voiceLockHasOtherMicOnly && diarization.isReady) ? Bauspiel.Palette.ink : Bauspiel.Palette.grey)
                            Text(voiceLockChipTitle)
                                .typeset(Bauspiel.Typography.labelCompact)
                                .foregroundStyle(Bauspiel.Palette.ink)
                        }
                        .padding(.horizontal, 14)
                        .frame(height: 44)
                        .floatingGlassCapsule(interactive: true)
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)

                    Spacer(minLength: 8)

                    if horizontalSizeClass != .regular {
                        GlassCircle(tool: "il-settings", diameter: 44, label: "Settings", action: openSettings)
                            .hoverEffect(.highlight)
                    }
                }
            }
        }
    }

    private var voiceLockChipTitle: LocalizedStringKey {
        if voiceLockIsActive { return "Voice Lock" }
        if voiceLockHasOtherMicOnly { return "Voice Lock off on this microphone" }
        if dictation.voiceLockEnabled && diarization.isReady { return "Learning your voice" }
        return "Voice Lock off"
    }

    @ViewBuilder private var centerContent: some View {
        if dictation.isRecording {
            listeningCenter
        } else if let result = dictation.stageResult {
            resultCenter(result)
        } else {
            readyCenter
        }
    }

    private var readyCenter: some View {
        VStack(spacing: 12) {
            Text("Tap and talk.")
                .typeset(Bauspiel.Typography.display)
                .foregroundStyle(Bauspiel.Palette.secondary)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)

            if !store.takes.isEmpty, !keyboardReady, !keyboardCardDismissed {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Use Ramble in every app")
                            .typeset(Bauspiel.Typography.label)
                            .foregroundStyle(Bauspiel.Palette.ink)
                        Text("Add the Ramble keyboard to dictate wherever you type.")
                            .typeset(Bauspiel.Typography.note)
                            .foregroundStyle(Bauspiel.Palette.grey)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 8) {
                        Button {
                            keyboardCardDismissed = true
                        } label: {
                            Image("ic-close-16")
                                .foregroundStyle(Bauspiel.Palette.grey)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Dismiss")

                        Button("Set up") {
                            showsKeyboardSetup = true
                        }
                        .buttonStyle(.soft)
                    }
                }
                .padding(14)
                .frame(maxWidth: 420, alignment: .leading)
                .background(Bauspiel.Palette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Bauspiel.Palette.divider, lineWidth: 1)
                )
            }

            if !store.takes.isEmpty, !migrationNoteDismissed {
                HStack(spacing: 8) {
                    Text("Your earlier dictations are in History.")
                        .typeset(Bauspiel.Typography.note)
                        .foregroundStyle(Bauspiel.Palette.grey)
                    Button {
                        migrationNoteDismissed = true
                    } label: {
                        Image("ic-close-16")
                            .foregroundStyle(Bauspiel.Palette.grey)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Bauspiel.Palette.soft, in: Capsule())
            }
        }
    }

    @ViewBuilder private var listeningCenter: some View {
        let live = dictation.live
        let settled = live?.settled ?? ""
        let tentative = live?.tentative ?? ""
        let hasLive = !settled.isEmpty || !tentative.isEmpty
        if dictation.showWordsWhileTalking, hasLive {
            ScrollView {
                Text(LivePage.words(settled: settled, tentative: tentative))
                    .typeset(Bauspiel.Typography.words)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .inItsOwnDirection(settled + tentative)
                    .privacySensitive()
            }
            .defaultScrollAnchor(.bottom)
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
            .frame(maxHeight: 260)
        } else {
            Text("Listening")
                .typeset(Bauspiel.Typography.title)
                .foregroundStyle(Bauspiel.Palette.secondary)
        }
    }

    private func resultCenter(_ take: Take) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if take.voiceLockSuppressed == true, !revealsSuppressed {
                VStack(spacing: 12) {
                    Text("That was not your voice. Nothing was written.")
                        .typeset(Bauspiel.Typography.body)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .multilineTextAlignment(.center)
                    Button("Show it anyway") {
                        revealsSuppressed = true
                    }
                    .buttonStyle(.soft)
                }
                .frame(maxWidth: .infinity)
            } else {
                let words = Text(take.text)
                    .typeset(Bauspiel.Typography.words)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .inItsOwnDirection(take.text)
                    .privacySensitive()
                ViewThatFits(in: .vertical) {
                    words.fixedSize(horizontal: false, vertical: true)
                    ScrollView { words }
                        .scrollIndicatorsFlash(onAppear: true)
                }

                let secs = Int(max(1, take.duration.rounded()))
                Group {
                    if dictation.copiesEachTake {
                        Text("Copied · \(secs) s")
                    } else {
                        Text("Done · \(secs) s")
                    }
                }
                .typeset(Bauspiel.Typography.meta)
                .foregroundStyle(Bauspiel.Palette.grey)

                if dictation.notifyWhenVoiceLeftOut, take.voiceLockPartialFiltered == true {
                    Text("Voice Lock left out another voice.")
                        .typeset(Bauspiel.Typography.note)
                        .foregroundStyle(Bauspiel.Palette.grey)
                }

                FloatingGlassGroup(spacing: 10) {
                    HStack(spacing: 10) {
                        Button {
                            dictation.copy(take)
                        } label: {
                            Label("Copy", image: "il-copy")
                        }
                        .prominentGlassAction()

                        GlassCircle(tool: "il-share", diameter: 44, label: "Share") {
                            onShare(take)
                        }

                        if store.take(take.id) != nil {
                            GlassCircle(tool: "il-more", diameter: 44, label: "More") {
                                openTake(take.id)
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: 680, alignment: .leading)
    }

    private var bottomDeck: some View {
        VStack(spacing: 16) {
            NoticeView()

            if dictation.isRecording {
                LiveSkyline(levels: dictation.levels)
                    .transition(.opacity)
                ListeningControls()
                Text("Tap to finish")
                    .typeset(Bauspiel.Typography.note)
                    .foregroundStyle(Bauspiel.Palette.grey)
            } else {
                if dictation.stageResult == nil, let recent = lastRecentDictation {
                    let relative = recent.recordedAt.formatted(.relative(presentation: .named))
                    FloatingGlassGroup {
                        HStack(spacing: 12) {
                            Text("Last dictation · \(relative)")
                                .typeset(Bauspiel.Typography.note)
                                .foregroundStyle(Bauspiel.Palette.ink)
                                .lineLimit(1)
                            Button {
                                Clipboard.copy(recent.text)
                                copiedLastChip = true
                                Task {
                                    try? await Task.sleep(for: .seconds(Bauspiel.Motion.Seconds.copiedHold))
                                    copiedLastChip = false
                                }
                            } label: {
                                Text(copiedLastChip ? "Copied" : "Copy")
                                    .typeset(Bauspiel.Typography.labelCompact)
                                    .foregroundStyle(Bauspiel.Palette.ink)
                                    .padding(.horizontal, 14)
                                    .frame(minHeight: 34)
                                    .background(Bauspiel.Palette.glassPress, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.leading, 16)
                        .padding(.trailing, 6)
                        .padding(.vertical, 5)
                        .floatingGlassCapsule(interactive: false)
                    }
                }

                RecordBlock(recording: false) {
                    Task { await dictation.toggle() }
                }
            }
        }
    }
}

/// History: opens covered by default, grouped by day, with eye toggle, swipe actions,
/// and automatic re-cover on leave or scene inactivity. Uses a two-column split view
/// with a floating record dot on iPad (regular width) and a NavigationStack on iPhone.
private struct HistoryTabView: View {
    @Environment(TakeStore.self) private var store
    @Environment(Dictation.self) private var dictation
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Binding var path: [Take.ID]
    @Binding var selectedID: Take.ID?
    @AppStorage("iosHistoryCoverNoteDismissed") private var coverNoteDismissed = false
    @State private var showCoveredText = false
    let openFile: () -> Void
    let onShare: (Take) -> Void
    let onStartDictation: () -> Void

    private var takesNewestFirst: [Take] {
        store.takes.filter { $0.id != dictation.recordingID }
    }

    private var daysNewestFirst: [TakeList.Day] {
        TakeList.days(takesNewestFirst)
            .reversed()
            .map { TakeList.Day(day: $0.day, takes: $0.takes.reversed()) }
    }

    var body: some View {
        Group {
            if horizontalSizeClass == .regular {
                splitHistory
            } else {
                compactHistory
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first(where: \.isFileURL) else { return false }
            Task { await dictation.open(file: url) }
            return true
        }
        .onDisappear {
            showCoveredText = false
            selectedID = nil
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                showCoveredText = false
                selectedID = nil
            }
        }
    }

    private var splitHistory: some View {
        NavigationSplitView {
            historyListBody(useSelection: true)
                .navigationTitle("History")
                .navigationBarTitleDisplayMode(.large)
                .toolbar { historyToolbar }
        } detail: {
            ZStack(alignment: .bottomTrailing) {
                if let id = selectedID, store.take(id) != nil {
                    TakeView(id: id)
                        .id(id)
                } else {
                    VStack(spacing: 12) {
                        Image("il-eye-off")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 44, height: 44)
                            .foregroundStyle(Bauspiel.Palette.grey)
                            .accessibilityHidden(true)
                        Text("Nothing is on show.")
                            .typeset(Bauspiel.Typography.title)
                            .foregroundStyle(Bauspiel.Palette.ink)
                        Text("Pick a dictation to read it. Ramble opens here every time, with the text covered.")
                            .typeset(Bauspiel.Typography.note)
                            .foregroundStyle(Bauspiel.Palette.grey)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 340)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Bauspiel.Palette.page)
                }

                RecordBlock(recording: false, action: onStartDictation)
                    .padding(24)
                    .hoverEffect(.lift)
            }
        }
    }

    private var compactHistory: some View {
        NavigationStack(path: $path) {
            historyListBody(useSelection: false)
                .navigationTitle("History")
                .navigationBarTitleDisplayMode(.large)
                .toolbar { historyToolbar }
                .navigationDestination(for: Take.ID.self) { id in
                    TakeView(id: id)
                }
        }
    }

    @ToolbarContentBuilder private var historyToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if dictation.coverHistoryText, !takesNewestFirst.isEmpty {
                Button {
                    showCoveredText.toggle()
                } label: {
                    Image(showCoveredText ? "il-eye-off" : "il-eye")
                }
                .accessibilityLabel(showCoveredText ? Text("Cover text") : Text("Show text"))
            }
            Button(action: openFile) {
                Image("il-folder")
            }
            .accessibilityLabel("Add audio or video")
        }
    }

    @ViewBuilder private func historyListBody(useSelection: Bool) -> some View {
        if takesNewestFirst.isEmpty {
            VStack(spacing: 8) {
                Text("No dictations yet")
                    .typeset(Bauspiel.Typography.title)
                    .foregroundStyle(Bauspiel.Palette.ink)
                Text("Tap the dot and talk. Text and audio stay on this \(DeviceName.current).")
                    .typeset(Bauspiel.Typography.note)
                    .foregroundStyle(Bauspiel.Palette.grey)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Bauspiel.Palette.soft)
        } else if useSelection {
            List(selection: $selectedID) {
                historySections(useSelection: true)
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Bauspiel.Palette.soft)
        } else {
            List {
                historySections(useSelection: false)
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Bauspiel.Palette.soft)
            .modifier(HistoryTabBarMinimizeModifier())
        }
    }

    @ViewBuilder private func historySections(useSelection: Bool) -> some View {
        if dictation.coverHistoryText, !coverNoteDismissed {
            Section {
                HStack(alignment: .top, spacing: 10) {
                    Text("Text is covered. Tap a dictation to read it, or the eye to show all.")
                        .typeset(Bauspiel.Typography.note)
                        .foregroundStyle(Bauspiel.Palette.grey)
                    Spacer(minLength: 4)
                    Button {
                        coverNoteDismissed = true
                    } label: {
                        Image("ic-close-16")
                            .foregroundStyle(Bauspiel.Palette.grey)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss")
                }
            }
        }

        ForEach(daysNewestFirst, id: \.day) { group in
            Section {
                ForEach(group.takes) { take in
                    let isCovered = take.voiceLockSuppressed == true || (dictation.coverHistoryText && !showCoveredText)
                    Group {
                        if useSelection {
                            CoveredHistoryRow(take: take, isCovered: isCovered)
                                .tag(take.id)
                                .hoverEffect(.highlight)
                        } else {
                            NavigationLink(value: take.id) {
                                CoveredHistoryRow(take: take, isCovered: isCovered)
                            }
                        }
                    }
                    .draggable(take.hasWords && !isCovered ? take.text : "")
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) {
                            if selectedID == take.id { selectedID = nil }
                            dictation.delete(take.id)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                        if take.hasWords {
                            Button {
                                dictation.copy(take)
                            } label: {
                                Label("Copy", systemImage: "doc.on.doc")
                            }
                            .tint(Bauspiel.Palette.ink)
                        }
                    }
                    .contextMenu {
                        if take.hasWords {
                            Button { dictation.copy(take) } label: {
                                Label("Copy", image: "il-copy")
                            }
                        }
                        if take.hasWords || store.audioURL(for: take) != nil {
                            Button { onShare(take) } label: {
                                Label("Share", image: "il-share")
                            }
                        }
                        Button(role: .destructive) {
                            if selectedID == take.id { selectedID = nil }
                            dictation.delete(take.id)
                        } label: {
                            Label("Delete", image: "il-delete")
                        }
                    }
                }
            } header: {
                Text(TakeList.title(for: group.day))
                    .typeset(Bauspiel.Typography.label)
                    .foregroundStyle(Bauspiel.Palette.secondary)
                    .textCase(nil)
            }
        }
    }
}

private struct CoveredHistoryRow: View {
    let take: Take
    let isCovered: Bool

    private var barFractions: (CGFloat, CGFloat) {
        let len = max(14, min(90, take.text.count))
        let first = CGFloat(0.45 + Double(len) / 180.0)
        return (min(0.92, first), min(0.72, max(0.26, first * 0.62)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(take.meta)
                    .typeset(Bauspiel.Typography.meta)
                    .foregroundStyle(Bauspiel.Palette.grey)
                if take.voiceLockSuppressed == true {
                    Text("Another voice")
                        .typeset(Bauspiel.Typography.meta)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Bauspiel.Palette.soft, in: Capsule())
                }
            }

            if isCovered, take.state == .written {
                let bars = barFractions
                GeometryReader { proxy in
                    VStack(alignment: .leading, spacing: 6) {
                        Capsule()
                            .fill(Bauspiel.Palette.soft3)
                            .frame(width: max(60, proxy.size.width * bars.0), height: 10)
                        Capsule()
                            .fill(Bauspiel.Palette.soft3)
                            .frame(width: max(40, proxy.size.width * bars.1), height: 10)
                    }
                }
                .frame(height: 26)
                .accessibilityHidden(true)
            } else if take.state == .written {
                Text(take.text)
                    .typeset(Bauspiel.Typography.wordsSmall)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .lineLimit(2)
                    .inItsOwnDirection(take.text)
                    .privacySensitive()
            } else if take.state == .writing {
                Text("Writing")
                    .typeset(Bauspiel.Typography.note)
                    .foregroundStyle(Bauspiel.Palette.grey)
            } else if take.state == .silent {
                Text("No speech detected")
                    .typeset(Bauspiel.Typography.note)
                    .foregroundStyle(Bauspiel.Palette.grey)
            } else {
                Text("Audio saved, not written yet.")
                    .typeset(Bauspiel.Typography.note)
                    .foregroundStyle(Bauspiel.Palette.grey)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(isCovered ? Text("Covered dictation") : Text(verbatim: take.text))
    }
}

private struct SearchTabView: View {
    @Binding var path: [Take.ID]
    @Binding var query: String

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if TakeSearch.terms(query).isEmpty {
                    Text("Search dictations")
                        .typeset(Bauspiel.Typography.note)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Bauspiel.Palette.page)
                } else {
                    SearchResults(query: query)
                }
            }
            .navigationTitle("Search")
            .searchable(text: $query, prompt: "Search")
            .navigationDestination(for: Take.ID.self) { id in
                TakeView(id: id)
            }
        }
    }
}

/// Your history, grouped by day, the newest take at the bottom.
struct TakeList: View {
    @Environment(TakeStore.self) private var store
    @Environment(Dictation.self) private var dictation
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let kept: HomeView.Kept?
    var onContinueInline: (Take.ID) -> Void = { _ in }
    var onContinueInDetail: (Take.ID) -> Void = { _ in }
    var onShare: (Take) -> Void = { _ in }

    private var shown: [Take] {
        // Never display earlier dictations while a new recording is running.
        if dictation.isRecording { return [] }
        return store.takes.filter { $0.id != dictation.recordingID }
    }

    var body: some View {
        let takes = shown
        let live = dictation.live
        let continuingTake = dictation.isRecording ? dictation.continuingID.flatMap { store.take($0) } : nil
        let hasLiveWords = !(live?.settled ?? "").isEmpty || !(live?.tentative ?? "").isEmpty
        let showsLiveRow = dictation.isRecording && (hasLiveWords || continuingTake != nil || takes.isEmpty)
        if takes.isEmpty, !showsLiveRow {
            EmptyPage()
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(Self.days(takes), id: \.day) { group in
                        Text(Self.title(for: group.day))
                            .typeset(Bauspiel.Typography.smallLabel)
                            .foregroundStyle(Bauspiel.Palette.grey)
                            .accessibilityAddTraits(.isHeader)
                            .padding(.horizontal, 16)
                            .padding(.top, 20)
                        ForEach(group.takes) { take in
                            NavigationLink(value: take.id) {
                                TakeRow(
                                    take: take,
                                    kept: kept?.id == take.id ? kept : nil,
                                    onContinueInline: { onContinueInline(take.id) },
                                    onContinueInDetail: { onContinueInDetail(take.id) },
                                    onShare: { onShare(take) }
                                )
                            }
                            .buttonStyle(RowStyle())
                            .id(take.id)
                        }
                    }
                    if showsLiveRow, case let .recording(since) = dictation.phase {
                        LiveRow(
                            since: since,
                            continuingTake: continuingTake,
                            settled: live?.settled ?? "",
                            tentative: live?.tentative ?? ""
                        )
                        .id("live")
                    }
                }
                .padding(.horizontal, 4)
                .padding(.bottom, 16)
            }
            .defaultScrollAnchor(.bottom)
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
            // A new text size lays the list out afresh at the newest take:
            // kept across the change, the lazy stack's old row heights left
            // it scrolled past its end, a blank page.
            .id(dynamicTypeSize)
            // The first heading stays legible at the top scroll limit.
            .contentMargins(.top, 8, for: .scrollContent)
        }
    }

    struct Day {
        let day: Date
        let takes: [Take]
    }

    nonisolated static func days(_ takes: [Take], calendar: Calendar = .current) -> [Day] {
        var groups: [Day] = []
        for take in takes {
            let day = calendar.startOfDay(for: take.recordedAt)
            if groups.last?.day == day {
                groups[groups.count - 1] = Day(day: day, takes: groups[groups.count - 1].takes + [take])
            } else {
                groups.append(Day(day: day, takes: [take]))
            }
        }
        return groups
    }

    /// Use the locale’s own capitalization for weekday and month names.
    nonisolated static func title(for day: Date, calendar: Calendar = .current, now: Date = .now) -> String {
        if calendar.isDateInToday(day) { return String(localized: "Today") }
        if calendar.isDateInYesterday(day) { return String(localized: "Yesterday") }
        let sameYear = calendar.isDate(day, equalTo: now, toGranularity: .year)
        return day.formatted(sameYear
            ? .dateTime.weekday(.wide).day().month(.wide)
            : .dateTime.day().month(.wide).year())
    }
}

/// The take being spoken, as the newest line of the history: the words that
/// are settled in ink, the ones still being heard in grey.
private struct LiveRow: View {
    let since: Date
    var continuingTake: Take?
    let settled: String
    let tentative: String

    private var caption: String {
        if let base = continuingTake {
            let time = base.recordedAt.formatted(date: .omitted, time: .shortened)
            return String(localized: "\(time) · continuing")
        }
        return since.formatted(date: .omitted, time: .shortened)
    }

    var body: some View {
        let existingPreview = continuingTake.map { TakeContinuation.existingTailPreview($0.text) } ?? ""
        let hasLive = !settled.isEmpty || !tentative.isEmpty
        VStack(alignment: .leading, spacing: 0) {
            Text(caption)
                .typeset(Bauspiel.Typography.meta)
                .foregroundStyle(Bauspiel.Palette.grey)
                .frame(minHeight: 28, alignment: .leading)
            if !existingPreview.isEmpty {
                Text(existingPreview)
                    .typeset(Bauspiel.Typography.wordsSmall)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .inItsOwnDirection(existingPreview)
                    .padding(.top, 4)
            }
            if hasLive {
                Text(LivePage.words(settled: settled, tentative: tentative))
                    .typeset(Bauspiel.Typography.wordsSmall)
                    .inItsOwnDirection(settled + tentative)
                    .privacySensitive()
                    .padding(.top, existingPreview.isEmpty ? 4 : 12)
            }
        }
        .padding(.top, 8)
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
    }
}

/// What a search found: each take around the first place the words are, the
/// found words on an ink block. Newest first, from the top, because the
/// keyboard has the bottom.
struct SearchResults: View {
    @Environment(TakeStore.self) private var store
    let query: String

    var body: some View {
        let hits = TakeSearch.hits(for: query, in: store.takes)
        if hits.isEmpty {
            // Scrolls, so at the largest text it never pushes the field
            // under the keyboard.
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text("No matching dictations")
                        .typeset(Bauspiel.Typography.title)
                        .foregroundStyle(Bauspiel.Palette.ink)
                    Text("Try fewer words or check your spelling.")
                        .typeset(Bauspiel.Typography.note)
                        .foregroundStyle(Bauspiel.Palette.grey)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 32)
            }
            .scrollDismissesKeyboard(.interactively)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(hits) { hit in
                        NavigationLink(value: hit.take.id) {
                            VStack(alignment: .leading, spacing: 0) {
                                Text(Self.caption(hit.take))
                                    .typeset(Bauspiel.Typography.meta)
                                    .foregroundStyle(Bauspiel.Palette.grey)
                                    .frame(minHeight: 28, alignment: .leading)
                                Self.marked(hit)
                                    .typeset(Bauspiel.Typography.wordsSmall)
                                    .foregroundStyle(Bauspiel.Palette.ink)
                                    .lineLimit(5)
                                    .textRenderer(FoundWordBlocks(ink: Bauspiel.Palette.ink))
                                    .inItsOwnDirection(hit.snippet)
                                    .privacySensitive()
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 8)
                            .padding(.horizontal, 16)
                            .padding(.bottom, 12)
                        }
                        .buttonStyle(RowStyle())
                        .accessibilityLabel(hit.snippet)
                    }
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 16)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    /// "monday · 9:41 · 12 s": a found take is not under its day's heading.
    static func caption(_ take: Take) -> String {
        let day = TakeList.title(for: Calendar.current.startOfDay(for: take.recordedAt))
        return [day, take.meta].dotted
    }

    /// The found words stay regular, so the line never reflows while you
    /// type; they stand on an ink block that `FoundWordBlocks` draws. The
    /// block's 2 pt of air either side is set as space in the line itself,
    /// on the character before a found word and on its last one, so the
    /// words around it, and the punctuation after it, stay clear of the ink.
    static func marked(_ hit: TakeSearch.Hit) -> Text {
        let snippet = hit.snippet
        let air = FoundWordBlocks.air
        var text = Text(verbatim: "")
        var cursor = snippet.startIndex
        func append(_ part: Text) { text = Text("\(text)\(part)") }
        func plain(_ range: Range<String.Index>) {
            guard !range.isEmpty else { return }
            let last = snippet.index(before: range.upperBound)
            append(Text(verbatim: String(snippet[range.lowerBound..<last])))
            append(Text(verbatim: String(snippet[last])).kerning(air))
        }
        for (index, match) in hit.matches.enumerated() where match.lowerBound >= cursor && !match.isEmpty {
            plain(cursor..<match.lowerBound)
            let last = snippet.index(before: match.upperBound)
            let found = FoundWord(index: index)
            append(Text(verbatim: String(snippet[match.lowerBound..<last]))
                .foregroundStyle(Bauspiel.Palette.onInk)
                .customAttribute(found))
            append(Text(verbatim: String(snippet[last]))
                .kerning(air)
                .foregroundStyle(Bauspiel.Palette.onInk)
                .customAttribute(found))
            cursor = match.upperBound
        }
        append(Text(verbatim: String(snippet[cursor...])))
        return text
    }
}

/// Marks the runs of one found word.
struct FoundWord: TextAttribute {
    let index: Int
}

/// Draws each found word on an ink block: the small radius, 2 pt of air
/// either side, and a word that breaks across lines gets a block on each.
struct FoundWordBlocks: TextRenderer {
    static let air: CGFloat = 2
    let ink: Color

    var displayPadding: EdgeInsets {
        EdgeInsets(top: 0, leading: Self.air, bottom: 0, trailing: Self.air)
    }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout {
            var blocks: [Int: CGRect] = [:]
            for run in line {
                guard let found = run[FoundWord.self] else { continue }
                let rect = run.typographicBounds.rect
                blocks[found.index] = blocks[found.index].map { $0.union(rect) } ?? rect
            }
            for rect in blocks.values {
                // The last character's advance already carries the trailing air.
                let block = CGRect(x: rect.minX - Self.air, y: rect.minY, width: rect.width + Self.air, height: rect.height)
                context.fill(
                    Path(roundedRect: block, cornerRadius: Bauspiel.Radius.small, style: .continuous),
                    with: .color(ink)
                )
            }
        }
        for line in layout {
            context.draw(line)
        }
    }
}

/// Before the first take: two words and one line, just above the block.
struct EmptyPage: View {
    var body: some View {
        VStack(spacing: 8) {
            Spacer(minLength: 0)
            BrandMarkGlyph(size: 36)
                .padding(.bottom, 12)
            Text("Tap and talk.")
                .typeset(Bauspiel.Typography.title)
                .foregroundStyle(Bauspiel.Palette.ink)
                .accessibilityAddTraits(.isHeader)
            Text("Tap the dot and talk. Tap it again when you are done.")
                .typeset(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.grey)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
    }
}

/// One take in the history: its facts on one line, then its words.
struct TakeRow: View {
    @Environment(Dictation.self) private var dictation
    @Environment(TakeStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The state's sign grows with the words beside it.
    @ScaledMetric(relativeTo: .footnote) private var sign: CGFloat = 16
    let take: Take
    /// Set on the take just kept.
    var kept: HomeView.Kept?
    var onContinueInline: () -> Void = {}
    var onContinueInDetail: () -> Void = {}
    var onShare: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // One line of facts; at the largest sizes the state takes a line
            // of its own rather than breaking the time in two.
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(spacing: 8))
            layout {
                Text(take.meta)
                    .typeset(Bauspiel.Typography.meta)
                    .foregroundStyle(Bauspiel.Palette.grey)
                if showsState {
                    HStack(spacing: 8) {
                        state
                        Spacer(minLength: 8)
                        if let kept, take.hasWords, take.voiceLockSuppressed != true {
                            HStack(spacing: 4) {
                                if dictation.canContinue(take) {
                                    ContinueBlock(action: onContinueInline)
                                        .padding(.vertical, -8)
                                }
                                CopyBlock(text: take.text, copiedAt: kept.copiedAt)
                                    .padding(.vertical, -8)
                            }
                        }
                    }
                }
            }
            .frame(minHeight: 28)
            content
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 8)
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
        .contentShape(.rect)
        .contextMenu {
            if take.hasWords {
                Button { dictation.copy(take) } label: {
                    Label { Text("Copy") } icon: { Tool.image("ic-copy") }
                }
            }
            if dictation.canContinue(take) {
                Button { onContinueInDetail() } label: {
                    Label { Text("Continue Recording") } icon: { Sign.record.image(size: 18).renderingMode(.original) }
                }
            }
            if take.hasWords || store.audioURL(for: take) != nil {
                Button { onShare() } label: {
                    Label { Text("Share") } icon: { Tool.image("ic-share") }
                }
            }
        }
    }

    /// A written take says nothing beside its facts, unless it was just kept
    /// or has a continuation segment writing or waiting for retry.
    private var showsState: Bool {
        if take.pendingContinuation != nil { return true }
        if case .written = take.state { return kept != nil }
        return true
    }

    /// What the take is doing, beside its facts.
    @ViewBuilder private var state: some View {
        if dictation.isWritingContinuation(of: take.id) {
            WritingStatus(title: WritingLine.label(for: dictation.progress[take.id]))
        } else if take.pendingContinuation != nil {
            SignView(sign: .needsYou, size: sign)
            stateWord("Added")
        } else {
            switch take.state {
            case .written where kept != nil:
                SignView(sign: .done, size: sign)
                    .transition(reduceMotion ? .opacity : .scale(scale: Bauspiel.Motion.doneScale).combined(with: .opacity))
                stateWord("Done")
            case .writing:
                WritingStatus(title: WritingLine.label(for: dictation.progress[take.id]))
            case .silent:
                stateWord("No speech detected", grey: true)
            case .failed:
                SignView(sign: .needsYou, size: sign)
                stateWord("Couldn’t write this dictation")
            case .written:
                EmptyView()
            }
        }
    }

    private func stateWord(_ word: LocalizedStringKey, grey: Bool = false) -> some View {
        stateWord(Text(word), grey: grey)
    }

    private func stateWord(_ word: Text, grey: Bool = false) -> some View {
        word
            .typeset(Bauspiel.Typography.smallLabel)
            .foregroundStyle(grey ? Bauspiel.Palette.grey : Bauspiel.Palette.ink)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var content: some View {
        switch take.state {
        case .written:
            if take.voiceLockSuppressed == true {
                Text("Another voice")
                    .typeset(Bauspiel.Typography.note)
                    .foregroundStyle(Bauspiel.Palette.grey)
            } else {
                Text(take.text)
                    .typeset(Bauspiel.Typography.wordsSmall)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .lineLimit(8)
                    .multilineTextAlignment(.leading)
                    .inItsOwnDirection(take.text)
                    .privacySensitive()
            }
        case .writing:
            // What the page showed when the take stopped, or arriving words
            // from a long file, in grey until the final words settle it.
            if let draft = dictation.drafts[take.id], !draft.isEmpty {
                Text(draft)
                    .typeset(Bauspiel.Typography.wordsSmall)
                    .foregroundStyle(Bauspiel.Palette.secondary)
                    .lineLimit(8)
                    .multilineTextAlignment(.leading)
                    .inItsOwnDirection(draft)
            }
        case .silent:
            EmptyView()
        case .failed:
            HStack(alignment: .center, spacing: 12) {
                Text("Audio saved, not written yet.")
                    .typeset(Bauspiel.Typography.note)
                    .foregroundStyle(Bauspiel.Palette.grey)
                Spacer(minLength: 0)
                Button("Try again") { Task { await dictation.write(take.id) } }
                    .buttonStyle(.soft)
            }
            .padding(.top, 4)
        }
    }
}

/// Continues recording onto the just-kept take: the record sign
/// inside a matching soft square beside Copy.
struct ContinueBlock: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            SignView(sign: .record, size: 16)
        }
        .buttonStyle(.iconBlock)
        .accessibilityLabel("Continue recording")
        .accessibilityHint("Records more audio onto the end of this take.")
    }
}

/// Copies a take's words; the done sign stands in the block for a
/// second after.
struct CopyBlock: View {
    let text: String
    var copiedAt: Date?
    @State private var copied = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            Clipboard.copy(text)
            show()
        } label: {
            ZStack {
                if copied {
                    SignView(sign: .done, size: 20)
                        .transition(reduceMotion ? .identity : .scale(scale: Bauspiel.Motion.doneScale))
                } else {
                    ToolImage(name: "il-copy")
                }
            }
            .animation(reduceMotion ? nil : Bauspiel.Motion.doneIn, value: copied)
        }
        .buttonStyle(.iconBlock)
        .accessibilityLabel(copied ? "Copied" : "Copy")
        .onAppear { if copiedAt != nil { show() } }
        .onChange(of: copiedAt) { _, at in if at != nil { show() } }
        .sensoryFeedback(.success, trigger: copied) { _, now in now }
    }

    private func show() {
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(Bauspiel.Motion.Seconds.copiedHold))
            copied = false
        }
    }
}

/// The writing state's word, and how far a long file has come.
enum WritingLine {
    static func label(for progress: Double?, locale: Locale = .autoupdatingCurrent) -> String {
        guard let progress, progress > 0 else { return String(localized: "Writing") }
        let percent = min(99, max(1, Int((progress * 100).rounded(.down))))
        let done = (Double(percent) / 100).formatted(.percent.locale(locale))
        return String(localized: "Writing · \(done)")
    }
}

private struct HistoryTabBarMinimizeModifier: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.tabBarMinimizeBehavior(.onScrollDown)
        } else {
            content
        }
    }
}
