import ActivityKit
import Foundation
import OpenRambleKit
import WidgetKit

/// The take on the Lock Screen and in the Dynamic Island: listening with a
/// running time and a Stop button, paused with a time that stands still, then
/// writing, then "written and copied" for a few seconds before it leaves.
///
/// Only the activity's id is kept: `Activity` is not `Sendable`, so each
/// change finds it again where it is applied.
@MainActor
final class LiveActivityController {
    typealias State = DictationActivityAttributes.ContentState
    private var activityID: String?
    private var startedAt = Date.now
    /// The last thing said, whether or not this iPhone shows it.
    private(set) var state: State?
    /// Changes go out one after another: a quick pause and continue must not
    /// arrive the other way round.
    private var sending: Task<Void, Never>?

    func listening(since start: Date) {
        startedAt = start
        let state = State(stage: .listening, startedAt: start, copied: false)
        self.state = state
        if activityID != nil {
            update(state)
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        activityID = try? Activity.request(
            attributes: DictationActivityAttributes(),
            content: ActivityContent(state: state, staleDate: nil)
        ).id
        Self.reloadControl()
    }

    func paused(duration: TimeInterval) {
        update(State(stage: .paused, startedAt: startedAt, duration: duration, copied: false))
    }

    func writing(duration: TimeInterval) {
        update(State(stage: .writing, startedAt: startedAt, duration: duration, copied: false))
    }

    func written(wordCount: Int, copied: Bool, duration: TimeInterval) {
        end(State(stage: .written, startedAt: startedAt, duration: duration, wordCount: wordCount, copied: copied),
            after: 4)
    }

    func failed(duration: TimeInterval) {
        end(State(stage: .failed, startedAt: startedAt, duration: duration, copied: false), after: 6)
    }

    /// The take was discarded: nothing to say.
    func cancel() {
        state = nil
        send(last: true) { await $0.end(nil, dismissalPolicy: .immediate) }
    }

    private func update(_ state: State) {
        self.state = state
        send { await $0.update(ActivityContent(state: state, staleDate: nil)) }
    }

    private func end(_ state: State, after seconds: TimeInterval) {
        self.state = state
        send(last: true) {
            await $0.end(
                ActivityContent(state: state, staleDate: nil),
                dismissalPolicy: .after(.now.addingTimeInterval(seconds))
            )
        }
    }

    private func send(
        last: Bool = false,
        _ change: @escaping @Sendable (Activity<DictationActivityAttributes>) async -> Void
    ) {
        guard let id = activityID else { return }
        if last { activityID = nil }
        let earlier = sending
        sending = Task.detached {
            await earlier?.value
            if let activity = Self.find(id) { await change(activity) }
            Self.reloadControl()
        }
    }

    /// The control in Control Center reads its state from the activity.
    private nonisolated static func reloadControl() {
        ControlCenter.shared.reloadControls(ofKind: "is.waiwai.dictation.dictate")
    }

    private nonisolated static func find(_ id: String) -> Activity<DictationActivityAttributes>? {
        Activity<DictationActivityAttributes>.activities.first { $0.id == id }
    }
}
