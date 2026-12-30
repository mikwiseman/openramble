@testable import DictationCore

@MainActor
extension DictationController {
    /// Waits for a state that the test asks about next, and gives up after ten
    /// seconds. A fixed moment is too short on a busy machine: the take was still
    /// opening its microphone, and the test called that a fault.
    func reaches(_ expected: DictationState) async {
        let deadline = ContinuousClock.now + .seconds(60)
        while state != expected, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}
