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
    private var window: WindowModel?
    private var openWindow: (@MainActor () -> Void)?
    private var didFinishLaunching = false
    private var hasStarted = false
    private var pendingLaunchURLs: [URL] = []
    private var cancellables: Set<AnyCancellable> = []

    func configure(
        state: AppState,
        window: WindowModel,
        openWindow: @escaping @MainActor () -> Void
    ) {
        self.state = state
        self.window = window
        self.openWindow = openWindow
        if didFinishLaunching, !hasStarted {
            // Avoid mutating SwiftUI scene state synchronously during `App.body`.
            DispatchQueue.main.async { [weak self] in
                self?.startIfReady()
            }
        }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        // One window has no tabs, and no rows about tabs in its menus.
        NSWindow.allowsAutomaticWindowTabbing = false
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

        // Watched here rather than in a view, so global shortcuts and the offer
        // of a new model work while the window is closed and the menu bar icon
        // is off.
        state.windowRequests()
            .sink { [weak self] request in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if self.state?.requestedPlace != nil { self.state?.requestedPlace = nil }
                    self.show(request)
                }
            }
            .store(in: &cancellables)

        // The first launch must show setup itself so a person who just dragged
        // the app out of the disk image immediately sees permissions and the
        // speech model download.
        if !state.isPastTheFirstRun() {
            Task { @MainActor [weak self] in
                self?.show(.page(.welcome))
            }
        }
        showWhatArrived()
    }

    /// Everything that is asked of the window goes through here: the page
    /// first, so the window opens on it, and then the window.
    func show(_ request: WindowRequest) {
        let visit = WindowFronting.visit(to: RambleWindow.windowID)
        let effective = request.resolved(
            isPastFirstRun: state?.isPastTheFirstRun() ?? true,
            wasClosed: visit?.wasClosed == true
        )
        window?.carryOut(effective, from: visit)
        openWindow?()
        WindowFronting.raiseOpenedWindow(id: RambleWindow.windowID)
    }

    /// Files opened with Ramble and a find in Spotlight wait in `AppState`
    /// until the window takes them.
    private func showWhatArrived() {
        guard hasStarted, let state else { return }
        guard !state.pendingOpenedFiles.isEmpty || state.pendingSpotlightItemID != nil else { return }
        Task { @MainActor [weak self] in
            self?.show(.asItIs)
        }
    }

    /// Reopening OpenRamble via its icon (Dock, Applications, Spotlight, or
    /// Launchpad) must always show the person the app: the window that is open
    /// or minimized, or a new one, on Welcome until the first run is finished.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        switch WindowRaiser.reopenAction(
            onboardingCompleted: state?.isPastTheFirstRun() ?? true,
            windows: sender.windows
        ) {
        case .raiseExisting:
            WindowFronting.raiseExistingWindows()
        case .openWelcome:
            show(.page(.welcome))
        case .openRamble:
            show(.asItIs)
        }
        return false
    }

    /// With one window SwiftUI would take its closing for the end of the app.
    /// Dictation goes on without it, in the menu bar, in the Dock, or in both.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Right-clicking the Dock icon offers the window and the recording
    /// controls — essential when the user runs in Dock-only mode.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        guard let state else { return nil }
        let menu = NSMenu()
        for row in DockMenuPolicy.items(recordingState: state.meetingState) {
            switch row {
            case .openRamble:
                menu.addItem(makeDockItem(title: L10n.mac("Open Ramble"), action: #selector(dockOpenRamble)))
            case .separator:
                menu.addItem(.separator())
            case .startRecording:
                menu.addItem(makeDockItem(title: L10n.tr("Record"), action: #selector(dockStartRecording)))
            case .startScreenRecording:
                menu.addItem(makeDockItem(title: L10n.mac("Record the screen…"), action: #selector(dockStartScreenRecording)))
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

    @objc private func dockOpenRamble() {
        show(.asItIs)
    }

    @objc private func dockStartRecording() {
        state?.startRecording()
    }

    @objc private func dockStartScreenRecording() {
        state?.prepareScreenRecording()
        show(.page(.recordScreen))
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
        guard let state else { return .terminateNow }
        return state.prepareForTermination(confirmStop: confirmRecordingStop) {
            sender.reply(toApplicationShouldTerminate: $0)
        }
    }

    private func confirmRecordingStop() -> Bool {
        let alert = NSAlert()
        alert.messageText = L10n.tr("Stop recording and quit?")
        alert.informativeText = L10n.tr("Everything recorded so far will be kept.")
        alert.addButton(withTitle: L10n.tr("Stop and quit"))
        alert.addButton(withTitle: L10n.tr("Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    func application(_ sender: NSApplication, open urls: [URL]) {
        if let state {
            state.receiveOpenedFiles(urls)
            showWhatArrived()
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
            guard state?.openSpotlightItem(uniqueIdentifier: identifier) == true else { return false }
            showWhatArrived()
            return true
        }
        return false
    }

    /// Release the recognition engine before the process exits — the inference
    /// runtime tears its Metal device down from a static destructor, and doing
    /// that with a model still loaded aborts instead of exiting.
    func applicationWillTerminate(_ notification: Notification) {
        state?.stopLipCameraForTermination()
        state?.devices?.tell(.stop)
        state?.mediaPlaybackController.setEnabled(false)
        state?.quieterSoundController.appQuits()
        state?.lessons?.quit()
        state?.everydayLips?.quit()
        state?.forgetWhatStaysUntilQuit()
        state?.diagnostics.record(.appTerminating)
        state?.diagnostics.flush()
        state?.releaseEngineBeforeTermination()
        state?.diagnostics.record(.appTerminationReady)
        state?.diagnostics.flush()
    }
}

/// Makes the app's state when the first scene asks for it: after `init` has
/// chosen the language, and once in the life of the process. The scenes watch
/// this and not the state, so a dictation does not lay the whole app out again.
@MainActor
private final class RunningApp: ObservableObject {
    let state = AppState()
    @Published private(set) var showsMenuBarIcon = true

    init() { followPresence() }

    private func followPresence() {
        let shows = withObservationTracking {
            state.presence.showsMenuBarIcon
        } onChange: { [weak self] in
            // It is told before the value changes.
            Task { @MainActor in self?.followPresence() }
        }
        if shows != showsMenuBarIcon { showsMenuBarIcon = shows }
    }
}

@main
struct OpenRambleApp: App {
    @StateObject private var app = RunningApp()
    @State private var window = WindowModel()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.openWindow) private var openWindow

    init() {
        // Before anything is drawn: the first window already speaks the Mac's
        // language, without asking on the Welcome screen.
        L10n.shared.followTheMacUntilChosen()
        // Before AppKit starts: it decides once which way window frames run.
        InterfaceDirection.applyAtLaunch(language: L10n.shared.language)
        // Before the state is made, which takes the keys, the models and the
        // recordings. Builds of a developer may stand side by side.
        #if !DEBUG
        OneCopy.makeSure()
        #endif
        // Guard against macOS 27 SwiftUI AccessibilityNode.accessibilityLabel()
        // infinite recursion before any window or accessibility client attaches.
        AccessibilityLabelRecursionGuard.install()
    }

    var body: some Scene {
        let state = app.state
        // The adaptor creates the delegate before any scene exists, so it
        // cannot be handed the state or `openWindow` at construction.
        let _ = delegate.configure(
            state: state,
            window: window,
            openWindow: { openWindow(id: RambleWindow.windowID) }
        )

        // Shown unless the person moved the app to the Dock alone. There is no
        // choice that hides both — see `AppPresence`.
        MenuBarExtra(isInserted: .constant(app.showsMenuBarIcon)) {
            MenuContent(state: state) { delegate.show($0) }
                .followingInterfaceLanguage()
        } label: {
            MenuBarMark(state: state)
        }

        // The one window. A `Window` and not a `WindowGroup`: there is never a
        // second one, and opening it again brings back the one there is. What
        // had a window of its own is a page in it, see `WindowRequest`.
        Window("Ramble", id: RambleWindow.windowID) {
            RambleWindow(state: state, window: window)
        }
        .defaultSize(width: 1180, height: 760)
        .windowResizability(.contentMinSize)
        // The sheet reaches to the top edge. The strip above it has no name and
        // no ground, only the window's buttons and the one that hides the list.
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            AppCommands(state: state) { delegate.show($0) }
        }
    }
}

/// The brand mark is permanent. A small dot over its corner carries the
/// temporary states: red while recording, blue while working on speech, orange
/// when something waits for the person.
private struct MenuBarMark: View {
    var state: AppState

    var body: some View {
        MenuBarLabel(
            state: state.menuBarState,
            isPaused: state.isRamblePaused,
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
}
