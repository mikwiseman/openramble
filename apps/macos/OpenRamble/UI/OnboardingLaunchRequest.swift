import Foundation

/// One-shot navigation request for the Welcome page (for example when replaying
/// it from Settings or resuming setup from the menu bar).
public struct OnboardingLaunchRequest: Equatable, Sendable {
    public let id: UUID
    let isReplay: Bool

    init(id: UUID = UUID(), isReplay: Bool) {
        self.id = id
        self.isReplay = isReplay
    }

    static func replay() -> OnboardingLaunchRequest { OnboardingLaunchRequest(isReplay: true) }
    static func setup() -> OnboardingLaunchRequest { OnboardingLaunchRequest(isReplay: false) }
}
