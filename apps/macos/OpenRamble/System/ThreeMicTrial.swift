#if arch(arm64) && RAMBLE_THREE_MIC_TRIAL
import DictationCore
import Foundation
import Observation
import os

/// One launch only. The menu observes the choice on the main actor, while a
/// new capture can read the same choice from its queue without an actor hop.
@MainActor
@Observable
final class ThreeMicTrial {
    private nonisolated let picked = OSAllocatedUnfairLock<Bool?>(initialState: nil)
    private(set) var choice: Bool?

    nonisolated func enabled(in defaults: UserDefaults) -> Bool {
        picked.withLock { $0 } ?? ThreeMicSettings.isEnabled(in: defaults)
    }

    func set(_ yes: Bool, idle: Bool, ready: Bool) {
        guard idle, !yes || ready else { return }
        picked.withLock { $0 = yes }
        choice = yes
    }
}
#endif
