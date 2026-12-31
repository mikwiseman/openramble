import Combine
import Foundation

/// What is asked of the one window. Whatever used to open a window of its own
/// names its place here.
enum WindowRequest: Equatable {
    /// The window comes forward with the page it has. Closed, it opens on Home.
    case asItIs
    /// Open the command sheet with its microphone off.
    case voiceControl
    /// Open the versioned What's New sheet with live local demos.
    case whatsNew
    /// One moment of the walk around Ramble, to try it, and back again.
    case tryIt(AroundScene)
    /// Home, with what "Read my lips" says before it goes on.
    case askAboutLips
    case page(WindowPage)
    case settings(SettingsGroup)
    case setting(Setting)
    /// The Record button, which asks something before it starts.
    case recordButton
    /// Show the list, or hide it.
    case turnTheList
}

extension WindowRequest {
    /// Where to see what dictation is waiting for: an answer of the person's,
    /// or else the speech model.
    static func setup(microphoneGranted: Bool, accessibilityGranted: Bool) -> WindowRequest {
        microphoneGranted && accessibilityGranted ? .setting(.speechModel) : .setting(.permissions)
    }

    /// Opening the window "as it is" after it was closed mid-first-run returns
    /// to Welcome instead of empty Home, matching Dock reopen.
    func resolved(isPastFirstRun: Bool, wasClosed: Bool) -> WindowRequest {
        if self == .asItIs, wasClosed, !isPastFirstRun {
            return .page(.welcome)
        }
        return self
    }
}

extension WindowModel {
    func gameVoiceLockChanged(_ enabled: Bool) {
        if !enabled { leave() }
    }

    /// Whoever comes to Ramble is shown around. Asked for once more, the page
    /// stays where it is: "Finish setup…" opens the list by its own request.
    private func walkAround() {
        guard page != .welcome else { return }
        let resumed = consumeSuspendedWelcome()
        go(to: .welcome)
        if let resumed {
            around = resumed.around
            welcomeStage = resumed.stage
        } else {
            welcomeStage = .around
        }
    }

    /// `visit` says how things stood when it was asked for out of another app,
    /// or with the window closed.
    func carryOut(_ request: WindowRequest, from visit: WindowVisit? = nil) {
        switch request {
        case .asItIs, .recordButton, .voiceControl, .whatsNew, .turnTheList: break
        case .page, .settings, .setting, .tryIt, .askAboutLips: putListAway()
        }
        switch request {
        case .asItIs: break
        case .voiceControl: isVoiceControlPresented = true
        case .whatsNew: isWhatsNewPresented = true
        case let .tryIt(scene):
            go(to: .welcome)
            around = AroundWalk(trying: scene)
            welcomeStage = .around
        case .askAboutLips:
            go(to: .home)
            asksAboutLips = true
        case .page(.recordScreen): askForTheScreen(from: visit)
        case .page(.welcome): walkAround()
        case .page(.settings): openSettings(.dictation)
        case let .page(page): go(to: page)
        case let .settings(group): openSettings(group)
        case let .setting(setting): openSettings(setting.group, at: setting)
        // A page without the button or its own sheet would leave the question unseen.
        case .recordButton: if !page.showsRecordQuestion { leave() }
        // Whoever asks for it out of a closed window wants the window.
        case .turnTheList: if visit == nil { turnTheList() }
        }
    }
}

extension AppState {
    /// What the app asks for by itself: keys pressed in another app, a start
    /// that failed, a new speech model. A click in a menu, a file and a find in
    /// Spotlight do not wait for this: they open the window directly.
    ///
    /// First what waits already, then each value as it is set. A value that is
    /// set again asks again, so the second press of the same keys is answered
    /// too.
    func windowRequests() -> AnyPublisher<WindowRequest, Never> {
        let waiting = [screenRequest, recordRequest, upgradeRequest, welcomeRequest, requestedPlace]
        return requests.prepend(waiting.compactMap { $0 }).eraseToAnyPublisher()
    }

    var screenRequest: WindowRequest? { isScreenRecordingSetupPresented ? .page(.recordScreen) : nil }
    var recordRequest: WindowRequest? { isSystemAudioIntroPresented ? .recordButton : nil }
    var upgradeRequest: WindowRequest? { isVoiceUpgradeOfferPresented ? .page(.home) : nil }
    var welcomeRequest: WindowRequest? { onboardingLaunchRequest == nil ? nil : .page(.welcome) }

    func ask(_ request: WindowRequest?) {
        if let request { requests.send(request) }
    }
}
