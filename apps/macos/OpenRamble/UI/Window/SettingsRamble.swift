import AppKit
import DictationCore
import SwiftUI
import UniformTypeIdentifiers

// The rows about the app itself.

// MARK: - How it looks and where it is

struct AppearanceRow: View {
    @AppStorage(RambleAppearance.key) private var appearance: RambleAppearance = .system

    var body: some View {
        SettingRow(title: Setting.appearance.title) {
            ChoiceWord(
                name: Setting.appearance.title, options: RambleAppearance.allCases, choice: $appearance
            ) { Self.word($0) }
        }
        .onChange(of: appearance) { _, choice in choice.apply() }
    }

    private static func word(_ choice: RambleAppearance) -> String {
        switch choice {
        case .system: L10n.mac("Like the Mac")
        case .light: L10n.mac("Light")
        case .dark: L10n.mac("Dark")
        }
    }
}

struct LanguageRow: View {
    var body: some View {
        SettingRow(title: Setting.language.title) {
            ChangeWord(value: L10n.shared.language.title, name: Setting.language.title) {
                // The languages of this Mac are first.
                LanguagePicker().pickerStyle(.inline).labelsHidden()
            }
        }
    }
}

struct PresenceRow: View {
    var state: AppState

    var body: some View {
        SettingRow(title: Setting.presence.title) {
            ChoiceWord(
                name: Setting.presence.title, options: [.both, .menuBar, .dock], choice: state.binding(\.presence)
            ) { (place: AppPresence) in place.title }
        }
    }
}

struct LoginRow: View {
    var state: AppState
    @State private var problem: String?

    var body: some View {
        let isOn = state.launchAtLogin
        SwitchRow(title: Setting.login.title, hint: problem, isOn: Binding(
            get: { state.launchAtLogin },
            set: { wanted in
                state.launchAtLogin = wanted
                // macOS can refuse. The switch goes back, and the app has said
                // why.
                problem = state.launchAtLogin == wanted ? nil : state.lastNotice?.message
            }
        ))
        .saysAloud(problem)
        .onChange(of: isOn) { _, isOn in if isOn { problem = nil } }
    }
}

// MARK: - Other programs

struct AIAppsRow: View {
    @Environment(\.homeFolder) private var home
    @State private var snapshot: AIWorkflowBridge.BridgeSnapshot?
    @State private var isWorking = false
    @State private var asksToConnect = false
    @State private var isPromptCopied = false
    @State private var problem: String?

    var body: some View {
        SettingRow(title: Setting.aiApps.title, hint: problem ?? hint) {
            if isWorking {
                WritingSign().accessibilityLabel(L10n.tr("Working"))
            } else if let snapshot {
                control(snapshot)
            }
        }
        .saysAloud(problem)
        .task { await look() }
        .confirmationDialog(
            L10n.mac("Connect your AI apps?"), isPresented: $asksToConnect, titleVisibility: .visible
        ) {
            Button(L10n.tr("Connect")) { run { try AIWorkflowBridge.connectAll(homeDirectory: $0) } }
            Button(L10n.tr("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.tr("Connecting adds a plugin on this Mac. Your AI app can then search your dictations and recordings, learn your names, and publish the recordings you choose. Ramble itself still sends nothing."))
        }
    }

    @ViewBuilder
    private func control(_ snapshot: AIWorkflowBridge.BridgeSnapshot) -> some View {
        // Turned on by an earlier version, it publishes after every recording,
        // so it stays in sight until it is off.
        if snapshot.autoPublishEnabled {
            Button(L10n.tr("Turn off")) { run { try AIWorkflowBridge.turnOffAutoPublish(homeDirectory: $0) } }
                .buttonStyle(.pill)
                .accessibilityLabel(L10n.mac("Turn off publishing after every recording"))
        }
        if snapshot.isConnected {
            ChangeWord(
                value: isPromptCopied ? L10n.tr("Prompt copied") : L10n.tr("Connected"), name: Setting.aiApps.title
            ) {
                Button(L10n.mac("Copy a prompt that fills my dictionary"), action: copyPrompt)
                Button(L10n.tr("Reconnect")) { run { try AIWorkflowBridge.connectAll(homeDirectory: $0) } }
            }
        } else {
            Button(L10n.tr("Connect")) { asksToConnect = true }.buttonStyle(.pill)
        }
    }

    private var hint: String {
        guard let snapshot, snapshot.isConnected || snapshot.autoPublishEnabled else {
            // Three names, the same in every language.
            return "Claude, Codex, Antigravity"
        }
        let names = snapshot.connectedApps.map(\.displayName).joined(separator: ", ")
        guard snapshot.autoPublishEnabled else { return names }
        let publishes = L10n.mac("Every finished recording is published by itself")
        return names.isEmpty ? publishes : "\(names)\n\(publishes)"
    }

    private func copyPrompt() {
        guard (try? HostOnlyPasteboard().copyHostOnly(AIWorkflowBridge.personalizePrompt)) != nil else { return }
        isPromptCopied = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            isPromptCopied = false
        }
    }

    /// It reads the settings of other programs from the disk, away from the
    /// window.
    private func look() async {
        let home = home
        snapshot = await Task.detached(priority: .userInitiated) { AIWorkflowBridge.inspect(homeDirectory: home) }.value
    }

    private func run(_ work: @escaping @Sendable (URL) throws -> AIWorkflowBridge.BridgeSnapshot) {
        let home = home
        isWorking = true
        problem = nil
        Task {
            do {
                snapshot = try await Task.detached(priority: .userInitiated) { try work(home) }.value
            } catch {
                problem = error.localizedDescription
                await look()
            }
            isWorking = false
        }
    }
}

struct CommandLineRow: View {
    @Environment(\.homeFolder) private var home
    @State private var link: URL?
    @State private var problem: String?
    @State private var showsHowTo = false
    @State private var asksToRemove = false

    var body: some View {
        SettingRow(title: Setting.commandLine.title, hint: problem) {
            if link == nil {
                Button(L10n.tr("Install"), action: install).buttonStyle(.pill)
            } else {
                ChangeWord(value: L10n.mac("Installed"), name: Setting.commandLine.title) {
                    Button(L10n.mac("How to use it…")) { showsHowTo = true }
                    Button(L10n.tr("Reinstall"), action: install)
                    Divider()
                    Button(L10n.mac("Remove…"), role: .destructive) { asksToRemove = true }
                }
            }
        }
        .saysAloud(problem)
        .onAppear { link = CommandLineToolInstaller.installedLink(homeDirectory: home) }
        .confirmationDialog(
            L10n.mac("Remove the command line tool?"), isPresented: $asksToRemove, titleVisibility: .visible
        ) {
            Button(L10n.tr("Remove"), role: .destructive, action: remove)
            Button(L10n.tr("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.mac("Terminals and AI apps that call openramble will not find it anymore."))
        }
        .sheet(isPresented: $showsHowTo) {
            SettingsSheet(title: Setting.commandLine.title) { CommandLineHowTo(link: link) }
        }
    }

    private func install() {
        attempt { _ = try CommandLineToolInstaller.install(homeDirectory: home) }
    }

    private func remove() {
        attempt { try CommandLineToolInstaller.remove(homeDirectory: home) }
    }

    private func attempt(_ work: () throws -> Void) {
        do {
            try work()
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
        link = CommandLineToolInstaller.installedLink(homeDirectory: home)
    }
}

private struct CommandLineHowTo: View {
    let link: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let link { note(L10n.tr("Installed at %@", link.path)) }
            TerminalWords("""
            openramble last --json
            openramble search "release notes"
            openramble listen
            openramble audio.m4a
            """)
            note(L10n.tr("The command and the plugin’s MCP server (openramble-mcp) run only on this Mac and open no network ports."))
            note(L10n.tr("If your terminal says 'command not found', add this line to your shell startup file, such as ~/.zshrc, then open a new terminal:"))
            TerminalWords("export PATH=\"$HOME/.local/bin:$PATH\"")
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .written(WindowType.small, Bauspiel.Palette.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Speech models

struct SpeechModelRow: View {
    var state: AppState
    @State private var asksToDelete = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ModelRow(
                title: Setting.speechModel.title,
                status: status,
                idle: L10n.mac("25 languages"),
                deleteTitle: L10n.tr("Delete speech model…"),
                install: state.installModel,
                cancel: state.cancelModelInstall,
                delete: { asksToDelete = true },
                openKeyboard: {}
            )
            // A newer model comes while this one keeps writing.
            if let upgrade = state.upgradeState {
                ModelRow(
                    title: L10n.mac("Newer speech model"),
                    status: ModelStatus.upgrade(
                        state: upgrade,
                        downloadMegabytes: state.remainingDownloadMegabytes,
                        modelName: state.availableUpgradeName
                    ),
                    idle: nil,
                    deleteTitle: "",
                    install: state.installModel,
                    cancel: state.cancelModelInstall,
                    delete: {},
                    openKeyboard: {}
                )
            }
            if let lessons = state.lessons {
                LearnMyVoiceRow(state: state, lessons: lessons)
            } else if let detail = PersonalModelRow.detail(for: state.personalModel) {
                // This Mac cannot learn by itself, and holds a version that did.
                SwitchRow(title: L10n.mac("Your voice"), hint: detail, isOn: PersonalModelRow.isOn(state))
                    .disabled(state.personalModel.directory == nil)
            }
        }
        .task { await state.refreshModelState() }
        .confirmationDialog(
            L10n.tr("Delete the speech model?"), isPresented: $asksToDelete, titleVisibility: .visible
        ) {
            Button(L10n.tr("Delete"), role: .destructive) { state.deleteModel() }
            Button(L10n.tr("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.tr(
                "Dictation and speaker identification stop working until you download the %@ MB model again.",
                String(state.fullModelDownloadMegabytes)
            ))
        }
    }

    private var status: ModelStatus {
        ModelStatus.make(
            state: state.modelState,
            preparation: state.enginePreparation,
            place: .settings,
            downloadMegabytes: state.remainingDownloadMegabytes,
            isEngineReady: state.isEngineReady,
            isPreparingEngine: state.isPreparingEngine,
            hasMirror: state.modelHasMirror,
            modelName: state.activeModelName.isEmpty ? state.availableUpgradeName : state.activeModelName
        )
    }
}

/// One switch for the lessons and for what was learned. Off is the normal model.
private struct LearnMyVoiceRow: View {
    var state: AppState
    let lessons: LessonCenter
    @State private var asksToDelete = false

    var body: some View {
        let title = L10n.mac("Learn my voice")
        let plan = LearnMyVoicePlan(.init(state, lessons))
        SettingRow(title: title, hint: plan.hint) {
            if let progress = plan.progress {
                RowProgress(name: title, fraction: progress, label: nil)
            }
            if let press = plan.press {
                Button(press.title) { act(press) }.buttonStyle(.pill)
            }
            if lessons.bytes > 0 {
                MoreMenu(kind: .quiet) {
                    Button(L10n.mac("Delete what it learned…"), role: .destructive) { asksToDelete = true }
                }
            }
            Toggle(title, isOn: Binding(get: { state.usesPersonalModel }, set: { state.learnVoice($0) }))
                .toggleStyle(BlockSwitchStyle())
                .accessibilityHint(plan.hint)
        }
        .disabled(lessons.isDeleting)
        .saysAloud(plan.isProblem ? plan.hint : nil)
        .task { await lessons.refresh() }
        .confirmationDialog(
            L10n.mac("Delete what Ramble learned?"), isPresented: $asksToDelete, titleVisibility: .visible
        ) {
            Button(L10n.tr("Delete"), role: .destructive) { state.deleteWhatWasLearned() }
            Button(L10n.tr("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.mac(
                "Ramble writes with the normal model again. What it learned and the download for it go, which frees up to %@. Your dictations stay.",
                lessons.bytes.formatted(.byteCount(style: .file).locale(L10n.shared.language.locale))
            ))
        }
    }

    private func act(_ press: LearnMyVoicePlan.Press) {
        switch press {
        case .download, .tryAgain, .downloadAgain: lessons.fetch()
        case .cancelDownload: lessons.cancelFetch()
        case .learnNow: lessons.learnNow()
        case .stop: lessons.stop()
        }
    }
}

struct HebrewRow: View {
    var state: AppState
    @State private var asksToRemove = false

    var body: some View {
        if state.isHebrewModelAvailable {
            ModelRow(
                title: Setting.hebrew.title,
                status: status,
                // How Hebrew is chosen, which nobody would guess.
                idle: status.detail,
                deleteTitle: L10n.mac("Remove Hebrew…"),
                install: state.installHebrewModel,
                cancel: state.cancelHebrewModelInstall,
                delete: { asksToRemove = true },
                openKeyboard: state.openKeyboardSettings
            )
            .confirmationDialog(
                L10n.tr("Remove Hebrew?"), isPresented: $asksToRemove, titleVisibility: .visible
            ) {
                Button(L10n.tr("Remove"), role: .destructive) { state.deleteHebrewModel() }
                Button(L10n.tr("Cancel"), role: .cancel) {}
            } message: {
                Text(L10n.tr(
                    "Dictation in other languages keeps working. Getting Hebrew back is another %@ MB over the network.",
                    String(state.hebrewModelMegabytes)
                ))
            }
        } else {
            SettingRow(title: Setting.hebrew.title) { RowFact(L10n.tr("Unavailable on this Mac")) }
        }
    }

    private var status: ModelStatus {
        ModelStatus.hebrew(
            state: state.hebrewModelState,
            place: .settings,
            downloadMegabytes: state.hebrewModelMegabytes,
            hasKeyboard: state.hasHebrewKeyboard
        )
    }
}

/// A speech model as a row, in every state it can be in.
private struct ModelRow: View {
    let title: String
    let status: ModelStatus
    let idle: String?
    let deleteTitle: String
    let install: () -> Void
    let cancel: () -> Void
    let delete: () -> Void
    let openKeyboard: () -> Void

    var body: some View {
        let plan = ModelRowPlan(status, idle: idle)
        SettingRow(title: title, hint: plan.hint) {
            if let progress = plan.progress {
                RowProgress(name: status.title, fraction: progress, label: plan.progressLabel)
            }
            ForEach(plan.pills, id: \.self) { action in
                Button(status.title(for: action)) { act(action) }
                    .buttonStyle(.pill)
                    .help(status.hint(for: action))
                    .accessibilityHint(status.hint(for: action))
            }
            if plan.showsReady {
                ready(plan)
            } else if plan.canDelete {
                MoreMenu(kind: .quiet) { deleteButton }
            }
        }
        // Said when it changes, not each time Settings opens.
        .onChange(of: status.announcement) { _, words in
            SystemAccessibilityAnnouncer().announce(words, urgent: status.tone == .failure)
        }
    }

    @ViewBuilder
    private func ready(_ plan: ModelRowPlan) -> some View {
        if plan.canDelete {
            ChangeWord(value: L10n.mac("Ready"), name: title) {
                // Which model it is.
                Text(status.title)
                Divider()
                deleteButton
            }
        } else {
            RowFact(L10n.mac("Ready"))
        }
    }

    private var deleteButton: some View {
        Button(deleteTitle, role: .destructive, action: delete)
    }

    private func act(_ action: ModelStatus.Action) {
        switch action {
        case .install, .upgrade, .retry, .repair: install()
        case .cancel: cancel()
        case .delete: delete()
        case .keyboardSettings: openKeyboard()
        }
    }
}

// MARK: - The version and what is wrong with it

struct UpdatesRow: View {
    @ObservedObject var updater: SparkleUpdater

    var body: some View {
        SwitchRow(title: Setting.updates.title, hint: hint, isOn: $updater.automaticChecksEnabled)
            .disabled(updater.startupFailure != nil)
            .help(L10n.tr("Checks once a day. The check sends the app version and your IP address, nothing else. Turn it off to stop all scheduled network use."))
    }

    private var hint: String {
        if let failure = updater.startupFailure { return L10n.tr("Updates are not working. %@", failure) }
        return L10n.mac("You choose when to install")
    }
}

struct VersionRow: View {
    @ObservedObject var updater: SparkleUpdater
    @State private var isCopied = false
    @State private var isHovered = false

    var body: some View {
        SettingRow(title: Setting.version.title) {
            Button(action: copy) {
                Text(isCopied ? L10n.tr("Version copied") : number)
                    .written(WindowType.text, isHovered ? Bauspiel.Palette.ink : Bauspiel.Palette.secondary)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }
            .help(L10n.tr("Copy version"))
            .accessibilityLabel(sentence)
            .accessibilityHint(L10n.tr("Copy version"))
            Button(L10n.tr("Check now"), action: updater.checkForUpdates)
                .buttonStyle(.pill)
                .disabled(!updater.canCheckForUpdates)
        }
    }

    private static func value(_ key: String) -> String {
        Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "?"
    }

    private var number: String { "\(Self.value("CFBundleShortVersionString")) (\(Self.value("CFBundleVersion")))" }

    private var sentence: String {
        L10n.tr("Version %@ (%@)", Self.value("CFBundleShortVersionString"), Self.value("CFBundleVersion"))
    }

    private func copy() {
        guard (try? HostOnlyPasteboard().copyHostOnly(sentence)) != nil else { return }
        isCopied = true
        AccessibilityNotification.Announcement(L10n.tr("Version copied")).post()
        Task {
            try? await Task.sleep(for: .milliseconds(1500))
            isCopied = false
        }
    }
}

struct ReportRow: View {
    var state: AppState
    @State private var isSaving = false
    @State private var isSaved = false
    @State private var problem: String?

    var body: some View {
        SettingRow(
            title: Setting.report.title,
            hint: problem ?? L10n.mac("Never your words. It goes nowhere until you send it")
        ) {
            if isSaved { RowFact(L10n.tr("Saved")) }
            Button(isSaving ? L10n.tr("Saving report") : L10n.mac("Save a report"), action: save)
                .buttonStyle(.pill)
                .disabled(isSaving)
            MoreMenu(kind: .quiet) {
                Button(L10n.tr("Show support folder"), action: state.revealSupportFolder)
            }
        }
        .saysAloud(problem)
    }

    private func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = "OpenRamble-Error-Report.zip"
        panel.canCreateDirectories = true
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            isSaving = true
            isSaved = false
            Task { @MainActor in
                defer { isSaving = false }
                do {
                    let journal = state.diagnostics
                    try await Task.detached(priority: .utility) {
                        try ErrorReport.save(to: url, journal: journal)
                    }.value
                    isSaved = true
                    problem = nil
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } catch {
                    problem = [
                        L10n.tr("Couldn’t save the report"),
                        L10n.tr("Try another location with available disk space."),
                    ].joined(separator: "\n")
                }
            }
        }
    }
}

struct HowItWorksRow: View {
    var body: some View {
        SettingRow(title: Setting.howItWorks.title) {
            Button(L10n.mac("Show me")) { NSWorkspace.shared.open(RambleLinks.guide) }.buttonStyle(.pill)
        }
    }
}

// MARK: - Made with

struct CreditsRow: View {
    private enum Sheet: String, Identifiable {
        case credits, licences
        var id: String { rawValue }
    }

    @State private var sheet: Sheet?

    var body: some View {
        SettingRow(title: Setting.credits.title) {
            ChangeWord(value: L10n.mac("Credits"), name: Setting.credits.title) {
                Button(L10n.mac("Models and libraries…")) { sheet = .credits }
                Button(L10n.mac("All licenses…")) { sheet = .licences }
                Divider()
                Button(L10n.mac("Source code on GitHub")) { NSWorkspace.shared.open(RambleLinks.source) }
            }
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .credits: SettingsSheet(title: Setting.credits.title) { Credits() }
            case .licences: SettingsSheet(title: L10n.tr("Licenses"), width: 640) { Licences() }
            }
        }
    }
}

private struct Credits: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            line(L10n.tr("Speech recognition runs on Ramble’s own local engine (Metal on Apple silicon, CPU on Intel). Sparkle is licensed under MIT."))
            line(L10n.tr("OpenRamble Voice v5, fine-tuned from Parakeet Ultra © Moondream and Parakeet TDT 0.6B v3 © NVIDIA, licensed under CC BY-SA 4.0."))
            line(L10n.tr("The optional Hebrew model is Parakeet TDT 0.6B v3 Hebrew © Yakov Kolani, licensed under CC BY 4.0, trained on ivrit.ai audio. GGUF conversion by vladkens."))
            line(L10n.tr("Speaker identification uses pyannote segmentation (MIT) and WeSpeaker ResNet34 (CC BY 4.0), CoreML conversions by FluidInference."))
            line(L10n.mac("The optional teacher for “Learn my voice” is TheWhisper large-v3-turbo © TheStage AI, licensed under CC BY 4.0, made from Whisper © OpenAI (MIT). MLX conversion by EnConvo."))
            line(L10n.mac("The typeface is Onest, under the SIL Open Font License."))
        }
        .textSelection(.enabled)
    }

    private func line(_ text: String) -> some View {
        Text(text)
            .written(WindowType.row, Bauspiel.Palette.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The licence files that are inside the app, as they are.
private struct Licences: View {
    private struct Part: Identifiable {
        let id: Int
        let text: String
    }

    @State private var parts: [Part] = []

    var body: some View {
        ScrollView {
            // Hundreds of lines: only those in sight are drawn.
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(parts) { part in
                    Text(verbatim: part.text)
                        .written(WindowType.small, Bauspiel.Palette.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(16)
        }
        .frame(height: 420)
        .background(Bauspiel.Palette.well, in: .rect(cornerRadius: WindowSize.rowRadius, style: .continuous))
        .environment(\.layoutDirection, .leftToRight)
        .task {
            let files = [("LICENSE", ""), ("NOTICE", ""), ("THIRD_PARTY_LICENSES", "md"), ("Onest-OFL", "txt")]
            let texts = files.compactMap { name, kind -> String? in
                guard let path = Bundle.main.path(forResource: name, ofType: kind.isEmpty ? nil : kind),
                      let data = FileManager.default.contents(atPath: path) else { return nil }
                return String(decoding: data, as: UTF8.self)
            }
            parts = texts.flatMap(LicenceText.parts).enumerated().map { Part(id: $0.offset, text: $0.element) }
        }
    }
}
