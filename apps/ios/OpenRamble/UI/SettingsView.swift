import DictationCore
import OpenRambleKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings: the system's own list and switches, tinted ink, on the page
/// colour. Section heads are short labels; the version is the last line.
struct SettingsView: View {
    @AppStorage(RambleAppearance.key) private var appearance: RambleAppearance = .system
    var showsCloseButton = true
    @Environment(Dictation.self) private var dictation
    @Environment(TakeStore.self) private var store
    @Environment(ModelSetup.self) private var setup
    @Environment(DiarizationSetup.self) private var diarization
    @Environment(WordBook.self) private var words
    @Environment(\.dismiss) private var dismiss
    @State private var confirmsRemoval = false
    @State private var confirmsVoiceReset = false
    @State private var confirmsDeleteAll = false
    @State private var showsVoiceLockTeaching = false
    @State private var voiceLockTeachingFresh = false
    @State private var showsGuide = false
    @State private var importingContinuityPack = false
    @State private var pickingVaultFolder = false
    @State private var afterVaultFolder: VaultWish?
    @State private var statusMessage: String?
    @ScaledMetric(relativeTo: .body) private var iconSide: CGFloat = 22

    /// What was asked for before there was a vault folder to do it in.
    private enum VaultWish { case autoExport, exportAll }

    var body: some View {
        @Bindable var dictation = dictation
        NavigationStack {
            List {
                // Top card: Voice Lock
                Section {
                    Toggle(isOn: Binding(
                        get: { dictation.voiceLockEnabled },
                        set: { enabled in
                            if enabled && (!diarization.isReady || dictation.voiceLockProfileForActiveDevice?.isReady != true) {
                                voiceLockTeachingFresh = false
                                showsVoiceLockTeaching = true
                            } else {
                                dictation.voiceLockEnabled = enabled
                            }
                        }
                    )) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Voice Lock")
                                    .typeset(Bauspiel.Typography.label)
                                Text("Follows your voice and leaves out everyone else.")
                                    .typeset(Bauspiel.Typography.note)
                                    .foregroundStyle(Bauspiel.Palette.grey)
                            }
                        } icon: {
                            icon("ic-voice-lock")
                                .foregroundStyle(Bauspiel.Palette.ink)
                        }
                    }
                    .tint(Self.switchOn)

                    if !diarization.isReady {
                        if dictation.voiceLockEnabled { speakers }
                    } else {
                        LabeledContent {
                            Text(verbatim: dictation.activeMicrophoneDisplayName)
                                .typeset(Bauspiel.Typography.note)
                                .foregroundStyle(Bauspiel.Palette.grey)
                        } label: {
                            row(
                                verbatim: voiceLockStateHeadline,
                                tool: dictation.voiceLockProfileForActiveDevice?.isReady == true ? "il-check" : "il-microphone"
                            )
                        }

                        Button {
                            voiceLockTeachingFresh = dictation.voiceLockProfileForActiveDevice?.isReady == true
                            showsVoiceLockTeaching = true
                        } label: {
                            row(
                                dictation.voiceLockProfileForActiveDevice?.isReady == true ? "Teach again" : "Teach",
                                tool: "il-voice"
                            )
                        }
                    }

                    if dictation.voiceLockProfile != nil {
                        Button { confirmsVoiceReset = true } label: {
                            row("Delete voice profile", tool: "il-delete")
                        }
                        .confirmationDialog("Delete your voice profile?", isPresented: $confirmsVoiceReset, titleVisibility: .visible) {
                            Button("Delete", role: .destructive) {
                                dictation.resetVoiceLockProfile()
                            }
                        } message: {
                            Text("Voice Lock turns off until you teach Ramble again.")
                        }
                    }
                } footer: {
                    if let voiceLockFooter { noteText(Text(verbatim: voiceLockFooter)) }
                }

                // Dictation
                Section {
                    Toggle(isOn: $dictation.copiesEachTake) {
                        row("Copy each dictation", tool: "il-copy")
                    }
                    .tint(Self.switchOn)

                    Toggle(isOn: $dictation.showWordsWhileTalking) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Show words while I talk")
                                Text("This dictation’s words, as you say them.")
                                    .typeset(Bauspiel.Typography.note)
                                    .foregroundStyle(Bauspiel.Palette.grey)
                            }
                        } icon: {
                            icon("il-words")
                                .foregroundStyle(Bauspiel.Palette.ink)
                        }
                    }
                    .tint(Self.switchOn)

                    NavigationLink {
                        WordsView()
                    } label: {
                        LabeledContent {
                            let count = Set(words.entries.map(\.written)).count + words.snippets.count
                            Group {
                                if count == 0 {
                                    Text("None yet")
                                } else {
                                    Text(count, format: .number)
                                }
                            }
                            .monospacedDigit()
                        } label: {
                            row("Dictionary", tool: "il-words")
                        }
                    }

                    Button { Self.openSettings() } label: {
                        leaving(row("Ramble keyboard", tool: "il-key"))
                    }

                    Toggle(isOn: $dictation.showRecentDictationsOnKeyboard) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Show recent dictations on the keyboard")
                            Text("Anyone who sees your keyboard sees them.")
                                .typeset(Bauspiel.Typography.note)
                                .foregroundStyle(Bauspiel.Palette.grey)
                        }
                    }
                    .tint(Self.switchOn)

                    Toggle(isOn: $dictation.preferBuiltInMicOverAirPods) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Prefer the \(DeviceName.current) microphone over AirPods")
                            Text("Music in AirPods keeps its full sound.")
                                .typeset(Bauspiel.Typography.note)
                                .foregroundStyle(Bauspiel.Palette.grey)
                        }
                    }
                    .tint(Self.switchOn)

                    Toggle(isOn: $dictation.duckBackgroundAudio) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Lower other audio")
                            Text("Music and podcasts get quieter, then come back.")
                                .typeset(Bauspiel.Typography.note)
                                .foregroundStyle(Bauspiel.Palette.grey)
                        }
                    }
                    .tint(Self.switchOn)

                    Toggle(isOn: $dictation.whisperModeEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Whisper Mode")
                            Text("For when you have to speak very quietly.")
                                .typeset(Bauspiel.Typography.note)
                                .foregroundStyle(Bauspiel.Palette.grey)
                        }
                    }
                    .tint(Self.switchOn)
                } header: {
                    header("Dictation")
                } footer: {
                    note("Copies it when it is ready. The clipboard stays on this \(DeviceName.current).")
                }

                // Numbers, counted on this device
                Section {
                    BauspielStatsSectionCard(
                        snapshot: dictation.statsSnapshot,
                        onShare: {
                            if let pngURL = BauspielStatsCardRenderer.stageSharePNG(snapshot: dictation.statsSnapshot) {
                                ShareSheetPresenter.present(items: [pngURL])
                            }
                        },
                        onReset: {
                            dictation.resetStats()
                        }
                    )
                } header: {
                    header("Your numbers")
                } footer: {
                    note("Only numbers are kept here, never your words. Time saved is an estimate, with typing at 53 words a minute.")
                }

                // Packs for the Mac, and Markdown files in a folder
                Section {
                    Button {
                        let url = ContinuityPackService.defaultExportURL()
                        do {
                            _ = try ContinuityPackService.exportPack(
                                to: url,
                                store: store,
                                words: words,
                                voiceLockProfile: dictation.voiceLockProfile
                            )
                            ShareSheetPresenter.present(items: [url])
                        } catch {
                            statusMessage = error.localizedDescription
                        }
                    } label: {
                        row("Export a Ramble pack", tool: "il-export")
                    }

                    Button {
                        importingContinuityPack = true
                    } label: {
                        row("Import a Ramble pack", tool: "il-download")
                    }

                    Toggle(isOn: Binding(
                        get: { dictation.markdownVaultAutoExportEnabled && dictation.markdownVaultFolderName != nil },
                        set: { enabled in
                            if enabled && !dictation.hasMarkdownVaultFolder {
                                pickVaultFolder(for: .autoExport)
                            } else {
                                dictation.markdownVaultAutoExportEnabled = enabled
                            }
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Save each dictation to a folder")
                            Text("As a Markdown file. Not in Ghost Mode.")
                                .typeset(Bauspiel.Typography.note)
                                .foregroundStyle(Bauspiel.Palette.grey)
                        }
                    }
                    .tint(Self.switchOn)

                    Button {
                        pickVaultFolder()
                    } label: {
                        LabeledContent {
                            if let folder = dictation.markdownVaultFolderName {
                                Text(verbatim: folder)
                                    .foregroundStyle(Bauspiel.Palette.grey)
                            }
                        } label: {
                            row("Folder", tool: "il-folder")
                        }
                    }

                    Picker(selection: $dictation.markdownVaultLayout) {
                        Text("One file per dictation").tag(MarkdownVaultLayout.oneFilePerTake)
                        Text("One file per day").tag(MarkdownVaultLayout.dailyVoiceLog)
                    } label: {
                        row("Files", tool: "il-file")
                    }

                    Toggle(isOn: $dictation.markdownVaultUseObsidianWikilinks) {
                        Text("Links for Obsidian")
                    }
                    .tint(Self.switchOn)

                    Button {
                        if dictation.hasMarkdownVaultFolder {
                            exportToVault()
                        } else {
                            pickVaultFolder(for: .exportAll)
                        }
                    } label: {
                        row("Export all dictations now", tool: "il-share")
                    }
                    .disabled(store.takes.isEmpty || dictation.ghostModeEnabled)

                    if let statusMessage {
                        Text(statusMessage)
                            .typeset(Bauspiel.Typography.note)
                            .foregroundStyle(Bauspiel.Palette.grey)
                    }
                } header: {
                    header("Export and import")
                } footer: {
                    note("A pack holds your dictations, your words and your Voice Lock profile. Send it to your Mac with AirDrop or Files.")
                }

                // Privacy
                Section {
                    Toggle(isOn: $dictation.coverHistoryText) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Cover text in History")
                                Text("Text stays covered until you ask for it.")
                                    .typeset(Bauspiel.Typography.note)
                                    .foregroundStyle(Bauspiel.Palette.grey)
                            }
                        } icon: {
                            icon("il-eye-off")
                                .foregroundStyle(Bauspiel.Palette.ink)
                        }
                    }
                    .tint(Self.switchOn)

                    Picker(selection: $dictation.keepDictations) {
                        ForEach(Dictation.KeepDictations.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    } label: {
                        row("Keep dictations", tool: "il-history")
                    }

                    Toggle(isOn: $dictation.spotlightIndexingEnabled) {
                        row("Show dictations in Spotlight", tool: "il-search")
                    }
                    .tint(Self.switchOn)

                    Button(role: .destructive) { confirmsDeleteAll = true } label: {
                        row("Delete all dictations…", tool: "il-delete")
                    }
                    .disabled(store.takes.isEmpty)
                    .confirmationDialog("Delete all dictations?", isPresented: $confirmsDeleteAll, titleVisibility: .visible) {
                        Button("Delete all", role: .destructive) {
                            dictation.deleteAllTakes()
                        }
                    } message: {
                        Text("This cannot be undone.")
                    }
                } header: {
                    header("Privacy")
                } footer: {
                    note("Your dictations, audio, words, and models are kept out of iCloud Backup and are removed when you delete them or uninstall the app.")
                }

                // Speech model
                Section {
                    LabeledContent {
                        Text("\(Self.modelVersion(from: setup.modelName)) · \(DownloadPace.size(setup.byteCount))")
                            .monospacedDigit()
                    } label: {
                        row("Speech model", tool: "il-voice")
                    }
                    .accessibilityElement(children: .combine)
                    if setup.upgradeAvailable {
                        speechUpgrade
                    }
                    Button { confirmsRemoval = true } label: {
                        row("Delete speech model…", tool: "il-delete")
                    }
                    // On the row, so the question appears beside it.
                    .confirmationDialog("Delete the speech model?", isPresented: $confirmsRemoval, titleVisibility: .visible) {
                        Button("Delete", role: .destructive) {
                            Task {
                                await setup.remove()
                                dismiss()
                            }
                        }
                    } message: {
                        Text("Your dictations stay. To write new ones, the speech model is downloaded again.")
                    }
                } header: {
                    header("Speech model")
                } footer: {
                    note("Runs on this \(DeviceName.current). No connection needed.")
                }

                Section {
                    Picker(selection: $appearance) {
                        Text("System").tag(RambleAppearance.system)
                        Text("Light").tag(RambleAppearance.light)
                        Text("Dark").tag(RambleAppearance.dark)
                    } label: {
                        Label("Appearance", systemImage: "circle.lefthalf.filled")
                    }

                    Button { Self.openSettings() } label: {
                        leaving(LabeledContent {
                            Text(verbatim: Self.languageName)
                        } label: {
                            row("App language", tool: "il-globe")
                        })
                    }

                    Button { showsGuide = true } label: {
                        row("How Ramble works", tool: "il-info")
                    }

                    Link(destination: URL(string: "https://github.com/mikwiseman/openramble#privacy")!) {
                        leaving(Text("Privacy Policy"))
                    }
                    Link(destination: URL(string: "https://github.com/mikwiseman/openramble")!) {
                        leaving(Text("Source on GitHub"))
                    }
                } header: {
                    header("About")
                } footer: {
                    Text(verbatim: "Ramble \(Self.version)")
                        .typeset(Bauspiel.Typography.meta)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 12)
                }
            }
            .listRowSeparatorTint(Bauspiel.Palette.divider)
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background { NeutralSurface() }
            // The same air above every section head, after a note or not.
            .listSectionSpacing(24)
            .preferredColorScheme(appearance.scheme)
            .foregroundStyle(Bauspiel.Palette.ink)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text("Settings")
                        .typeset(Bauspiel.Typography.label)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .accessibilityAddTraits(.isHeader)
                }
                if showsCloseButton {
                    ToolbarItem(placement: .confirmationAction) {
                        Button { dismiss() } label: { Label("Done", image: "ic-check") }
                    }
                }
            }
            .sheet(isPresented: $showsGuide) {
                IOSFeatureGuideSheet()
            }
            .sheet(isPresented: $showsVoiceLockTeaching) {
                VoiceLockTeachingView(
                    fresh: voiceLockTeachingFresh,
                    onSkip: { showsVoiceLockTeaching = false },
                    onCompleted: { showsVoiceLockTeaching = false }
                )
            }
            .fileImporter(isPresented: $importingContinuityPack, allowedContentTypes: [.data, .item]) { result in
                switch result {
                case let .success(url):
                    do {
                        let report = try ContinuityPackService.importPack(
                            from: url,
                            into: store,
                            words: words,
                            onVoiceLockProfile: { dictation.importVoiceLockProfile($0) }
                        )
                        statusMessage = report.summary
                    } catch {
                        statusMessage = error.localizedDescription
                    }
                case let .failure(error):
                    statusMessage = error.localizedDescription
                }
            }
            // On a view of its own, so the two importers cannot get in each other’s way.
            .background {
                Color.clear.fileImporter(
                    isPresented: $pickingVaultFolder, allowedContentTypes: [.folder], onCompletion: vaultFolderPicked
                )
            }
        }
        .tint(Bauspiel.Palette.ink)
        .presentationSizing(.form)
        .presentationDetents([.large])
    }

    /// Asks for the vault folder, and then does what needed one.
    private func pickVaultFolder(for wish: VaultWish? = nil) {
        afterVaultFolder = wish
        pickingVaultFolder = true
    }

    private func vaultFolderPicked(_ result: Result<URL, any Error>) {
        do {
            let url = try result.get()
            let movedAll = try dictation.setMarkdownVaultFolder(url)
            statusMessage = nil
            switch afterVaultFolder {
            case .autoExport: dictation.markdownVaultAutoExportEnabled = true
            case .exportAll: exportToVault()
            case nil: break
            }
            if !movedAll {
                statusMessage = String(localized: "Some older copies could not be moved to this folder. They are still in Ramble.")
            }
        } catch {
            statusMessage = error.localizedDescription
        }
        afterVaultFolder = nil
    }

    private func exportToVault() {
        statusMessage = String(localized: "Dictations exported: \(dictation.exportAllTakesToMarkdownVault())")
    }

    /// Optional upgrade to the shipping speech model while an earlier verified
    /// model keeps offline dictation working.
    @ViewBuilder private var speechUpgrade: some View {
        switch setup.upgradePhase {
        case .ready, .checking, .removing:
            EmptyView()
        case .verifying:
            HStack(spacing: 8) {
                SignView(sign: .writing, size: 16)
                Text("Getting ready")
                    .typeset(Bauspiel.Typography.smallLabel)
            }
            .accessibilityElement(children: .combine)
        case let .downloading(received, total):
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    ProgressBlocks(fraction: total > 0 ? Double(received) / Double(total) : 0)
                    Spacer(minLength: 0)
                    Button("Cancel") { setup.cancel() }
                        .buttonStyle(.quiet)
                }
                Text(verbatim: DownloadPace.sizes(received: received, total: total))
                    .typeset(Bauspiel.Typography.meta)
                    .foregroundStyle(Bauspiel.Palette.grey)
            }
        case .absent, .failed:
            VStack(alignment: .leading, spacing: 8) {
                Button { setup.download() } label: {
                    LabeledContent {
                        Text("\(Self.modelVersion(from: setup.currentModelName)) · \(DownloadPace.size(setup.currentByteCount))")
                            .monospacedDigit()
                    } label: {
                        row("Download", tool: "il-download")
                    }
                }
                .accessibilityLabel("Download, \(DownloadPace.size(setup.currentByteCount))")
                if case let .failed(reason, _) = setup.upgradePhase {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        SignView(sign: .needsYou, size: 16)
                        noteText(Text(verbatim: reason))
                    }
                    Button("Try again") { setup.download() }
                        .buttonStyle(.quiet)
                }
            }
        }
    }

    /// Companion speaker model download when Voice Lock is turned on before it is installed.
    @ViewBuilder private var speakers: some View {
        switch diarization.phase {
        case .ready:
            EmptyView()
        case .checking, .verifying, .removing:
            HStack(spacing: 8) {
                SignView(sign: .writing, size: 16)
                Text("Getting Voice Lock ready…")
                    .typeset(Bauspiel.Typography.smallLabel)
            }
            .accessibilityElement(children: .combine)
        case let .downloading(received, total):
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    ProgressBlocks(fraction: total > 0 ? Double(received) / Double(total) : 0)
                    Spacer(minLength: 0)
                    Button("Cancel") { diarization.cancel() }
                        .buttonStyle(.quiet)
                }
                Text(total > 0 ? DownloadPace.sizes(received: received, total: total) : String(localized: "Getting Voice Lock ready…"))
                    .typeset(Bauspiel.Typography.meta)
                    .foregroundStyle(Bauspiel.Palette.grey)
            }
        case .absent, .failed:
            VStack(alignment: .leading, spacing: 8) {
                Button { diarization.download() } label: {
                    LabeledContent {
                        Text(DownloadPace.size(diarization.byteCount))
                            .monospacedDigit()
                    } label: {
                        row("Download", tool: "il-download")
                    }
                }
                .accessibilityLabel("Download, \(DownloadPace.size(diarization.byteCount))")
                if case let .failed(reason) = diarization.phase {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        SignView(sign: .needsYou, size: 16)
                        noteText(Text(reason))
                    }
                }
            }
        }
    }

    private var voiceLockStateHeadline: String {
        if dictation.isVoiceLockActiveForCurrentMicrophone {
            return String(localized: "Following your voice")
        }
        if dictation.voiceLockProfileForActiveDevice?.isReady == true {
            return String(localized: "Microphone")
        }
        if dictation.voiceLockProfileForActiveDevice == nil, !dictation.voiceLockProfiles.isEmpty {
            return String(localized: "Teach Ramble your voice.")
        }
        if dictation.voiceLockEnabled {
            let learned = Int(min(
                VoiceLockGate.defaultRequiredEnrolledSeconds,
                dictation.voiceLockProfileForActiveDevice?.enrolledSeconds ?? 0
            ).rounded(.down))
            return String(localized: "Learning your voice: \(learned) of 12 seconds.")
        }
        return String(localized: "Teach Ramble your voice.")
    }

    private var voiceLockFooter: String? {
        if case .downloading = diarization.phase { return String(localized: "Getting Voice Lock ready…") }
        if diarization.isReady, dictation.voiceLockProfileForActiveDevice == nil, !dictation.voiceLockProfiles.isEmpty {
            return String(localized: "Teach each microphone you use. Ramble tells you when it has not heard you on one yet.")
        }
        return nil
    }

    private static func modelVersion(from name: String) -> String {
        if let range = name.range(of: #"v\d+"#, options: .regularExpression) {
            return String(name[range])
        }
        return "v4"
    }

    private func row(_ title: LocalizedStringKey, tool: String) -> some View {
        row(Text(title), tool: tool)
    }

    private func row(verbatim title: String, tool: String) -> some View {
        row(Text(verbatim: title), tool: tool)
    }

    private func row(_ title: Text, tool: String) -> some View {
        Label {
            title
        } icon: {
            icon(tool)
                .foregroundStyle(Bauspiel.Palette.ink)
        }
    }

    /// A tool beside a row's name, sized with the text, so at the largest
    /// text no row's tool is left small.
    private func icon(_ tool: String) -> some View {
        Image(tool)
            .resizable()
            .scaledToFit()
            .frame(width: iconSide, height: iconSide)
    }

    /// A row that leaves the app: the forward arrow, grey like the system's
    /// own chevron, at the row's trailing edge at every text size.
    /// (Bauspiel's open chevron opens a pop-up, not a place.)
    private func leaving(_ label: some View) -> some View {
        HStack(spacing: 8) {
            label
            Spacer(minLength: 0)
            Image("ic-forward-16")
                .flipsForRightToLeftLayoutDirection(true)
                .foregroundStyle(Bauspiel.Palette.grey)
                .accessibilityHidden(true)
        }
    }

    private func header(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .typeset(Bauspiel.Typography.smallLabel)
            .foregroundStyle(Bauspiel.Palette.grey)
            .textCase(nil)
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        noteText(Text(text))
    }

    private func noteText(_ text: Text) -> some View {
        text
            .typeset(Bauspiel.Typography.note)
            .foregroundStyle(Bauspiel.Palette.grey)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// A switch that is on is ink. The system's knob stays white, and in dark
    /// mode ink is nearly white too, so there the knob stands on grey.
    private static let switchOn = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? Bauspiel.UIPalette.grey.resolvedColor(with: traits)
            : Bauspiel.UIPalette.ink.resolvedColor(with: traits)
    })

    /// Settings, at this app's own page: its Language, and the keyboards.
    private static func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

    /// The language the app speaks now, in its own name: "Русский".
    static var languageName: String {
        AppLanguage.preferred(by: Bundle.main.preferredLocalizations).title
    }

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }
}
