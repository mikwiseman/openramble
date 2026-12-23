import AppKit
import Combine
import CoreSpotlight
import DictationCore
import SwiftUI

/// AppKit lifecycle, Dock presence, reopen handling, and termination hook.
///
/// Kept on the app delegate rather than on `MenuBarExtra`'s views so everything
/// works identically in all three `AppPresence` modes — including `.dock`,
/// where `MenuBarExtra` is not inserted at all.
@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var state: AppState?
    private var openWindow: (@MainActor (String) -> Void)?
    private var didFinishLaunching = false
    private var hasStarted = false
    private var pendingLaunchURLs: [URL] = []
    private var cancellables: Set<AnyCancellable> = []

    func configure(
        state: AppState,
        openWindow: @escaping @MainActor (String) -> Void
    ) {
        self.state = state
        self.openWindow = openWindow
        if didFinishLaunching, !hasStarted {
            // Avoid mutating SwiftUI scene state synchronously during `App.body`.
            DispatchQueue.main.async { [weak self] in
                self?.startIfReady()
            }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let saved = UserDefaults.standard.string(forKey: RambleAppearance.key) ?? ""
        (RambleAppearance(rawValue: saved) ?? .system).apply()
        didFinishLaunching = true
        startIfReady()
    }

    private func startIfReady() {
        guard didFinishLaunching, !hasStarted, let state else { return }
        hasStarted = true

        WindowFronting.idlePresence = { [weak state] in
            state?.presence ?? SettingsDefaults.presence
        }
        WindowFronting.syncActivationPolicy(presence: state.presence)

        if !pendingLaunchURLs.isEmpty {
            let urls = pendingLaunchURLs
            pendingLaunchURLs = []
            state.receiveOpenedFiles(urls)
        }

        // Observe window-opening triggers from the delegate rather than from
        // `MenuBarLabel` so global shortcuts, Finder "Open With", Spotlight,
        // and the voice upgrade sheet work even when the menu bar icon is off.
        // Asked again while it is open, a window comes to the front again: it
        // may lie under others, and the key would seem to do nothing.
        state.$isSystemAudioIntroPresented
            .filter { $0 }
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.openAndRaise(SystemAudioIntroSheet.windowID)
                }
            }
            .store(in: &cancellables)

        state.$isScreenRecordingSetupPresented
            .filter { $0 }
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.openAndRaise(ScreenRecordingSetup.windowID)
                }
            }
            .store(in: &cancellables)

        state.$pendingOpenedFiles
            .filter { !$0.isEmpty }
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.openAndRaise(RecordingsWindow.windowID)
                }
            }
            .store(in: &cancellables)

        state.$pendingSpotlightItemID
            .removeDuplicates()
            .compactMap { $0 }
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.openAndRaise(RecordingsWindow.windowID)
                }
            }
            .store(in: &cancellables)

        state.$isVoiceUpgradeOfferPresented
            .removeDuplicates()
            .filter { $0 }
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.openAndRaise(VoiceUpgradeView.windowID)
                }
            }
            .store(in: &cancellables)

        // The first launch must show setup itself so a person who just dragged
        // the app out of the disk image immediately sees permissions and the
        // speech model download.
        if !UserDefaults.standard.bool(forKey: AppState.onboardingCompletedKey) {
            Task { @MainActor [weak self] in
                self?.openAndRaise("onboarding")
            }
        }
    }

    private func openAndRaise(_ id: String) {
        openWindow?(id)
        WindowFronting.raiseOpenedWindow(id: id)
    }

    /// Reopening OpenRamble via its icon (Dock, Applications, Spotlight, or
    /// Launchpad) must always show the person the app: resume unfinished setup,
    /// surface an existing or minimized window, or open History.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        let onboardingCompleted = UserDefaults.standard.bool(forKey: AppState.onboardingCompletedKey)
        switch WindowRaiser.reopenAction(
            onboardingCompleted: onboardingCompleted,
            windows: sender.windows
        ) {
        case .openOnboarding:
            openAndRaise("onboarding")
        case .raiseExisting:
            WindowFronting.raiseExistingWindows()
        case .openHistory:
            openAndRaise(RecordingsWindow.windowID)
        }
        return false
    }

    /// Right-clicking the Dock icon offers direct access to History, Settings,
    /// and recording controls — essential when the user runs in Dock-only mode.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        guard let state else { return nil }
        let menu = NSMenu()
        for row in DockMenuPolicy.items(recordingState: state.meetingState) {
            switch row {
            case .openHistory:
                menu.addItem(makeDockItem(title: L10n.mac("History"), action: #selector(dockOpenHistory)))
            case .openSettings:
                menu.addItem(makeDockItem(title: L10n.tr("Settings…"), action: #selector(dockOpenSettings)))
            case .separator:
                menu.addItem(.separator())
            case .startRecording:
                menu.addItem(makeDockItem(title: L10n.tr("Start recording"), action: #selector(dockStartRecording)))
            case .startScreenRecording:
                menu.addItem(makeDockItem(title: L10n.tr("Record screen…"), action: #selector(dockStartScreenRecording)))
            case .pauseRecording:
                menu.addItem(makeDockItem(title: L10n.tr("Pause recording"), action: #selector(dockPauseRecording)))
            case .resumeRecording:
                menu.addItem(makeDockItem(title: L10n.tr("Resume recording"), action: #selector(dockResumeRecording)))
            case .stopRecording:
                menu.addItem(makeDockItem(title: L10n.tr("Stop recording"), action: #selector(dockStopRecording)))
            case let .recordingStatus(title):
                let status = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                status.isEnabled = false
                menu.addItem(status)
            }
        }
        return menu
    }

    private func makeDockItem(title: String, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func dockOpenHistory() {
        openAndRaise(RecordingsWindow.windowID)
    }

    @objc private func dockOpenSettings() {
        openAndRaise(OpenRambleApp.settingsWindowID)
    }

    @objc private func dockStartRecording() {
        state?.startRecording()
    }

    @objc private func dockStartScreenRecording() {
        openAndRaise(RecordingsWindow.windowID)
        state?.prepareScreenRecording()
    }

    @objc private func dockPauseRecording() {
        state?.pauseRecording()
    }

    @objc private func dockResumeRecording() {
        state?.resumeRecording()
    }

    @objc private func dockStopRecording() {
        state?.stopRecording()
    }

    /// Quitting mid-recording is the one place a dialog is right: it is the
    /// only irreversible act in the feature. The recording is filed before
    /// AppKit gets its reply.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let state, state.isRecordingInProgress else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = L10n.tr("Stop recording and quit?")
        alert.informativeText = L10n.tr("Everything recorded so far will be kept.")
        alert.addButton(withTitle: L10n.tr("Stop and quit"))
        alert.addButton(withTitle: L10n.tr("Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        state.stopRecordingBeforeTermination()
        return .terminateLater
    }

    func application(_ sender: NSApplication, open urls: [URL]) {
        if let state {
            state.receiveOpenedFiles(urls)
        } else {
            pendingLaunchURLs.append(contentsOf: urls)
        }
    }

    func application(
        _ application: NSApplication,
        continue userActivity: NSUserActivity,
        restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void
    ) -> Bool {
        if userActivity.activityType == "is.waiwai.dictation.take",
           let text = userActivity.userInfo?["text"] as? String {
            state?.receiveHandoffTake(text)
            return true
        }
        if userActivity.activityType == CSSearchableItemActionType,
           let identifier = userActivity.userInfo?[CSSearchableItemActivityIdentifier] as? String {
            return state?.openSpotlightItem(uniqueIdentifier: identifier) ?? false
        }
        return false
    }

    /// Release the recognition engine before the process exits — the inference
    /// runtime tears its Metal device down from a static destructor, and doing
    /// that with a model still loaded aborts instead of exiting.
    func applicationWillTerminate(_ notification: Notification) {
        state?.devices?.tell(.stop)
        state?.forgetWhatStaysUntilQuit()
        state?.diagnostics.record(.appTerminating)
        state?.diagnostics.flush()
        state?.releaseEngineBeforeTermination()
        state?.diagnostics.record(.appTerminationReady)
        state?.diagnostics.flush()
    }
}

@main
struct OpenRambleApp: App {
    static let settingsWindowID = "settings"

    @StateObject private var state = AppState()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @AppStorage("onboardingCompleted") private var onboardingCompleted = false
    @Environment(\.openWindow) private var openWindow

    init() {
        // Before anything is drawn: the first window already speaks the Mac's
        // language, without asking on the Welcome screen.
        L10n.shared.followTheMacUntilChosen()
        // Before AppKit starts: it decides once which way window frames run.
        InterfaceDirection.applyAtLaunch(language: L10n.shared.language)
        // Guard against macOS 27 SwiftUI AccessibilityNode.accessibilityLabel()
        // infinite recursion before any window or accessibility client attaches.
        AccessibilityLabelRecursionGuard.install()
    }

    var body: some Scene {
        // The adaptor creates the delegate before any scene exists, so it
        // cannot be handed the state or `openWindow` at construction.
        let _ = delegate.configure(
            state: state,
            openWindow: { id in openWindow(id: id) }
        )

        // Shown unless the person moved the app to the Dock alone. There is no
        // choice that hides both — see `AppPresence`.
        MenuBarExtra(isInserted: .constant(state.presence.showsMenuBarIcon)) {
            MenuContent(
                state: state,
                showOnboarding: { onboardingCompleted = false }
            )
            .followingInterfaceLanguage()
        } label: {
            // The brand mark is permanent. A small dot over its corner carries
            // the temporary states: red while recording, blue while working on
            // speech, orange when something waits for the person.
            MenuBarLabel(
                state: state.dictationState,
                isDictationReady: state.isDictationReady,
                wordsAreWaiting: state.waitingWords != nil,
                setupNeedsAttention: MenuBarStatus.setupNeedsUserAction(
                    accessibilityState: state.accessibilityState,
                    microphoneGranted: state.microphoneGranted,
                    modelState: state.modelState
                ),
                isRecordingMeeting: state.meetingState == .recording,
                recordingIsDegraded: state.liveCaptureHealth.marksRecordingDegraded,
                microphoneMissing: state.liveMicrophoneHealth.marksRecordingDegraded
            )
        }

        // The content here is unconditional. While it was hiding behind
        // `if !onboardingCompleted`, macOS kept the scene itself: after
        // setup the "Window" menu had a "Welcome" item that opened a 0x0
        // frame without content. Now the same item honestly shows setup
        // again, exactly like "Finish Setting Up…" in the menu bar.
        Window(L10n.tr("Welcome"), id: "onboarding") {
            OnboardingView(state: state) { onboardingCompleted = true }
                .followingInterfaceLanguage()
        }
        .windowResizability(.contentSize)
        // No title bar strip: the first-run wizard has neither a document nor
        // a name worth showing — only content.
        .windowStyle(.hiddenTitleBar)

        // A plain window rather than the `Settings` scene.
        //
        // The Settings scene brings its own chrome, and on macOS 26 that chrome
        // fights a `NavigationSplitView`: the sidebar renders as an inset panel
        // whose border passes directly under the close button, and the content
        // scrolls up behind a title bar that reserved no room for it. Both are
        // visible in a screenshot and neither is anything the view itself asks
        // for. A `Window` gets the ordinary titlebar every other Mac app has,
        // which is all the sidebar ever needed.
        // History. A `Window` for the same reason Settings is one, sized
        // for content that is unbounded: a person decides how much of a
        // transcript to look at, not the window.
        Window(L10n.mac("History"), id: RecordingsWindow.windowID) {
            RecordingsWindow(state: state)
                .followingInterfaceLanguage()
        }
        .defaultSize(width: 1080, height: 720)
        .windowResizability(.contentMinSize)

        Window(L10n.tr("Settings"), id: Self.settingsWindowID) {
            SettingsView(state: state)
                .followingInterfaceLanguage()
        }
        .windowResizability(.contentSize)
        .defaultSize(width: 780, height: 580)

        Window(L10n.tr("Feature Guide"), id: FeatureGuideWindowView.windowID) {
            FeatureGuideWindowView(state: state)
                .followingInterfaceLanguage()
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)

        Window(L10n.tr("Speech model"), id: VoiceUpgradeView.windowID) {
            VoiceUpgradeView(state: state)
                .followingInterfaceLanguage()
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)

        Window(L10n.tr("Record screen"), id: ScreenRecordingSetup.windowID) {
            ScreenRecordingSetup(state: state)
                .followingInterfaceLanguage()
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)

        Window(L10n.tr("Ready to record"), id: SystemAudioIntroSheet.windowID) {
            SystemAudioIntroSheet(state: state)
                .followingInterfaceLanguage()
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .commands {
            AppCommands(state: state) {
                openWindow(id: RecordingsWindow.windowID)
                WindowFronting.raiseOpenedWindow(id: RecordingsWindow.windowID)
            }
            CommandGroup(replacing: .appSettings) {
                Button(L10n.tr("Settings…")) {
                    openWindow(id: Self.settingsWindowID)
                    WindowFronting.raiseOpenedWindow(id: Self.settingsWindowID)
                }
                .keyboardShortcut(",", modifiers: .command)
                Button(L10n.mac("History")) {
                    openWindow(id: RecordingsWindow.windowID)
                    WindowFronting.raiseOpenedWindow(id: RecordingsWindow.windowID)
                }
            }
            CommandGroup(replacing: .help) {
                Button(L10n.tr("How Ramble works")) {
                    openWindow(id: FeatureGuideWindowView.windowID)
                    WindowFronting.raiseOpenedWindow(id: FeatureGuideWindowView.windowID)
                }
                Button(L10n.tr("Show Welcome again…")) {
                    state.startOnboardingReplay()
                    openWindow(id: "onboarding")
                    WindowFronting.raiseOpenedWindow(id: "onboarding")
                }
            }
        }
    }
}
