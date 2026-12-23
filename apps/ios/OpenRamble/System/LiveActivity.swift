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
    nonisolated static let patience = DictationActivityAttributes.patience
    /// Every card this run of the app put up. Any other one was left by a run
    /// that was closed before it could take its card down.
    private static var started: Set<String> = []

    private(set) var activityID: String?
    private var startedAt = Date.now
    /// When the card was last told anything.
    private var toldAt = Date.distantPast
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
            content: Self.content(state)
        ).id
        toldAt = .now
        if let activityID { Self.started.insert(activityID) }
        Self.redraw()
    }

    /// The app is still here and still at it: the card and the tile stay
    /// believed. Asked as often as the caller likes, told every half minute.
    func stillGoing() {
        guard let state, state.stage.needsTheApp,
              Date.now.timeIntervalSince(toldAt) >= Self.patience / 4 else { return }
        update(state)
    }

    /// Takes down every card an earlier run of the app left up. It says the
    /// app listens, its clock goes on, and its Stop has nothing to stop.
    static func endLeftBehind() async {
        let up = await Task.detached { Activity<DictationActivityAttributes>.activities.map(\.id) }.value
        // Compared after the answer: a card that went up meanwhile is ours.
        await end(up.filter { !started.contains($0) }).value
    }

    /// The app is being closed: its cards go with it. Waits, since nothing
    /// that is still under way outlives this call.
    static func endAllBeforeClosing() {
        let done = DispatchSemaphore(value: 0)
        let ending = end(Activity<DictationActivityAttributes>.activities.map(\.id))
        Task.detached {
            await ending.value
            done.signal()
        }
        _ = done.wait(timeout: .now() + 2)
    }

    private static func end(_ ids: [String]) -> Task<Void, Never> {
        Task.detached {
            guard !ids.isEmpty else { return }
            for id in ids { await find(id)?.end(nil, dismissalPolicy: .immediate) }
            redraw()
        }
    }

    func paused(duration: TimeInterval) {
        update(State(stage: .paused, startedAt: startedAt, duration: duration, copied: false))
    }

    func writing(duration: TimeInterval) {
        update(State(stage: .writing, startedAt: startedAt, duration: duration, copied: false))
    }

    func written(wordCount: Int, copied: Bool, duration: TimeInterval) {
        end(State(stage: wordCount == 0 ? .silent : .written, startedAt: startedAt, duration: duration, wordCount: wordCount, copied: copied),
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
        toldAt = .now
        send { await $0.update(Self.content(state)) }
    }

    /// Only what needs the app to go on being true can go out of date.
    private nonisolated static func content(_ state: State) -> ActivityContent<State> {
        ActivityContent(state: state, staleDate: state.stage.needsTheApp ? .now.addingTimeInterval(patience) : nil)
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
            Self.redraw()
        }
    }

    /// The control in Control Center and the tile on the Home Screen and in
    /// the car read their state from the activity. Redrawing costs nothing
    /// while the app is on the screen or its audio session is open.
    private nonisolated static func redraw() {
        ControlCenter.shared.reloadControls(ofKind: "is.waiwai.dictation.dictate")
        WidgetCenter.shared.reloadTimelines(ofKind: DictationActivityAttributes.widgetKind)
    }

    private nonisolated static func find(_ id: String) -> Activity<DictationActivityAttributes>? {
        Activity<DictationActivityAttributes>.activities.first { $0.id == id }
    }
}
