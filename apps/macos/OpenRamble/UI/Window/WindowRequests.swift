import Combine
import Foundation

/// What is asked of the one window. Whatever used to open a window of its own
/// names its place here.
enum WindowRequest: Equatable {
    /// The window comes forward with the page it has. Closed, it opens on Home.
    case asItIs
    case page(WindowPage)
    case settings(SettingsGroup)
    case setting(Setting)
    /// The Record button, which asks something before it starts.
    case recordButton
}

extension WindowRequest {
    /// Where to see what dictation is waiting for: an answer of the person's,
    /// or else the speech model.
    static func setup(microphoneGranted: Bool, accessibilityGranted: Bool) -> WindowRequest {
        microphoneGranted && accessibilityGranted ? .setting(.speechModel) : .setting(.permissions)
    }

    /// Where the pages of the old Settings window are now.
    init(_ pane: SettingsView.Pane) {
        switch pane {
        case .general: self = .settings(.dictation)
        case .voiceLock: self = .setting(.voice)
        case .dictionary: self = .page(.dictionary)
        case .shortcuts: self = .settings(.shortcuts)
        case .integrations: self = .setting(.aiApps)
        case .privacy: self = .settings(.privacy)
        case .about: self = .setting(.version)
        }
    }
}

extension WindowModel {
    func carryOut(_ request: WindowRequest) {
        switch request {
        case .asItIs: break
        case let .page(page): go(to: page)
        case let .settings(group): openSettings(group)
        case let .setting(setting): openSettings(setting.group, at: setting)
        // A page without the button would leave the question unseen.
        case .recordButton: if !page.hasRecordButton { leave() }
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
        let waiting = [screenRequest, recordRequest, upgradeRequest, welcomeRequest, settingsRequest]
        return requests.prepend(waiting.compactMap { $0 }).eraseToAnyPublisher()
    }

    var screenRequest: WindowRequest? { isScreenRecordingSetupPresented ? .page(.recordScreen) : nil }
    var recordRequest: WindowRequest? { isSystemAudioIntroPresented ? .recordButton : nil }
    var upgradeRequest: WindowRequest? { isVoiceUpgradeOfferPresented ? .page(.home) : nil }
    var welcomeRequest: WindowRequest? { onboardingLaunchRequest == nil ? nil : .page(.welcome) }
    var settingsRequest: WindowRequest? { requestedSettingsPane.map { WindowRequest($0) } }

    func ask(_ request: WindowRequest?) {
        if let request { requests.send(request) }
    }
}
