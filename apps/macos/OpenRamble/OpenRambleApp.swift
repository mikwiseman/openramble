import AppKit
import CoreSpotlight
import DictationCore
import SwiftUI

/// Termination hook.
///
/// SwiftUI's `App` has no "about to quit" callback, and the engine must be
/// released before the process exits — the inference runtime tears its Metal
/// device down from a static destructor, and doing that with a model still
/// loaded aborts instead of exiting.
private final class TerminationObserver: NSObject, NSApplicationDelegate {
    weak var state: AppState?

    /// Quitting mid-recording is the one place a dialog is right: it is the
    /// only irreversible act in the feature. The recording is filed before
    /// AppKit gets its reply.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let state, state.isRecordingInProgress else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = L10n.tr("Stop recording and quit?")
        alert.informativeText = L10n.tr("Everything recorded so far will be kept.")
        alert.addButton(withTitle: L10n.tr("Stop and Quit"))
        alert.addButton(withTitle: L10n.tr("Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        state.stopRecordingBeforeTermination()
        return .terminateLater
    }

    func application(_ sender: NSApplication, open urls: [URL]) {
        state?.receiveOpenedFiles(urls)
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
        if userActivity.activityType == DictionarySyncLink.handoffActivityType,
           let bundle = userActivity.userInfo?["bundle"] as? Data {
            state?.receiveHandoffDictionary(bundle)
            return true
        }
        if userActivity.activityType == CSSearchableItemActionType,
           let identifier = userActivity.userInfo?[CSSearchableItemActivityIdentifier] as? String {
            return state?.openSpotlightItem(uniqueIdentifier: identifier) ?? false
        }
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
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
    @NSApplicationDelegateAdaptor(TerminationObserver.self) private var termination
    @AppStorage("onboardingCompleted") private var onboardingCompleted = false
    @Environment(\.openWindow) private var openWindow

    init() {
        // Before anything is drawn: the first window already speaks the Mac's
        // language, without asking on the Welcome screen.
        L10n.shared.followTheMacUntilChosen()
    }

    var body: some Scene {
        // The adaptor creates the delegate before any scene exists, so it
        // cannot be handed the state at construction.
        let _ = { termination.state = state }()

        // The application lives in the menu bar: dictation does not have its own
        // window, it works on top of where the user is now.
        // Shown unless the person moved the app to the Dock alone. There is no
        // choice that hides both — see `AppPresence`.
        MenuBarExtra(isInserted: .constant(state.presence.showsMenuBarIcon)) {
            MenuContent(
                state: state,
                showOnboarding: { onboardingCompleted = false }
            )
            .environment(\.locale, L10n.shared.language.locale)
            // The menu is the one piece of this app that exists from launch —
            // every window here is opened later, or never.
            .task {
                AppState.applyDockPresence(state.presence)
                // Closing the settings window must not take away a Dock icon
                // the person asked to keep.
                WindowFronting.onWindowsClosed = { [weak state = state] in
                    (state?.presence.showsDockIcon ?? false) ? .regular : .accessory
                }
            }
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
            .task {
                // The first launch must show the setup itself. Without this
                // the application silently goes to the menu bar: there is no
                // icon in the dock, there is no window, and the person who
                // just dragged the app out of the image sees nothing at all —
                // neither permissions nor the model, without which dictation
                // does not work.
                guard !onboardingCompleted else { return }
                openWindow(id: "onboarding")
                WindowFronting.raiseOpenedWindow(id: "onboarding")
            }
            .onChange(of: state.isSystemAudioIntroPresented) { _, presented in
                // The intro sheet lives on the Recordings window. The label
                // is the one view that exists while the menu is closed, so a
                // global shortcut that needs the sheet can open it from here.
                guard presented else { return }
                openWindow(id: RecordingsWindow.windowID)
                WindowFronting.raiseOpenedWindow(id: RecordingsWindow.windowID)
            }
            .onChange(of: state.isScreenRecordingSetupPresented) { _, presented in
                // The same for the screen recording choices, which the
                // Record Screen shortcut opens from any app.
                guard presented else { return }
                openWindow(id: RecordingsWindow.windowID)
                WindowFronting.raiseOpenedWindow(id: RecordingsWindow.windowID)
            }
            .onChange(of: state.pendingOpenedFiles) { _, files in
                // Audio or video opened from Finder ("Open With") opens the Library.
                guard !files.isEmpty else { return }
                openWindow(id: RecordingsWindow.windowID)
                WindowFronting.raiseOpenedWindow(id: RecordingsWindow.windowID)
            }
            .onChange(of: state.pendingSpotlightItemID) { _, id in
                guard id != nil else { return }
                openWindow(id: RecordingsWindow.windowID)
                WindowFronting.raiseOpenedWindow(id: RecordingsWindow.windowID)
            }
            .onChange(of: state.isVoiceUpgradeOfferPresented, initial: true) { _, presented in
                guard presented else { return }
                openWindow(id: VoiceUpgradeView.windowID)
                WindowFronting.raiseOpenedWindow(id: VoiceUpgradeView.windowID)
            }
        }

        // The content here is unconditional. While it was hiding behind
        // `if !onboardingCompleted`, macOS kept the scene itself: after
        // setup the "Window" menu had a "Welcome" item that opened a 0x0
        // frame without content. Now the same item honestly shows setup
        // again, exactly like "Finish Setting Up…" in the menu bar.
        Window(L10n.tr("Welcome"), id: "onboarding") {
            OnboardingView(state: state) { onboardingCompleted = true }
                .environment(\.locale, L10n.shared.language.locale)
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
        Window(L10n.tr("History"), id: RecordingsWindow.windowID) {
            RecordingsWindow(state: state)
                .environment(\.locale, L10n.shared.language.locale)
        }
        .defaultSize(width: 1080, height: 720)
        .windowResizability(.contentMinSize)

        Window(L10n.tr("Settings"), id: Self.settingsWindowID) {
            SettingsView(state: state)
                .environment(\.locale, L10n.shared.language.locale)
        }
        .windowResizability(.contentSize)
        .defaultSize(width: 780, height: 580)

        Window(L10n.tr("Feature Guide"), id: FeatureGuideWindowView.windowID) {
            FeatureGuideWindowView(state: state)
                .environment(\.locale, L10n.shared.language.locale)
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)

        Window(L10n.tr("OpenRamble Voice"), id: VoiceUpgradeView.windowID) {
            VoiceUpgradeView(state: state)
                .environment(\.locale, L10n.shared.language.locale)
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button(L10n.tr("Settings…")) {
                    openWindow(id: Self.settingsWindowID)
                    WindowFronting.raiseOpenedWindow(id: Self.settingsWindowID)
                }
                .keyboardShortcut(",", modifiers: .command)
                Button(L10n.tr("History")) {
                    openWindow(id: RecordingsWindow.windowID)
                    WindowFronting.raiseOpenedWindow(id: RecordingsWindow.windowID)
                }
            }
            CommandGroup(replacing: .help) {
                Button(L10n.tr("OpenRamble Feature Guide")) {
                    openWindow(id: FeatureGuideWindowView.windowID)
                    WindowFronting.raiseOpenedWindow(id: FeatureGuideWindowView.windowID)
                }
                Button(L10n.tr("Restart Onboarding…")) {
                    state.startOnboardingReplay()
                    openWindow(id: "onboarding")
                    WindowFronting.raiseOpenedWindow(id: "onboarding")
                }
            }
        }
    }
}
