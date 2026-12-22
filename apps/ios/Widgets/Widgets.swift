import ActivityKit
import AppIntents
import OpenRambleKit
import SwiftUI
import WidgetKit

@main
struct OpenRambleWidgets: WidgetBundle {
    var body: some Widget {
        DictationLiveActivity()
        DictateControl()
    }
}

private typealias Stage = DictationActivityAttributes.ContentState.Stage

/// Control Center toggle bound to the dictation that is currently running.
private struct DictateControlProvider: ControlValueProvider {
    var previewValue: Stage? { nil }

    func currentValue() async throws -> Stage? {
        // A card the app no longer keeps up to date belongs to an app that was
        // closed: there is nothing to stop, so the control is off.
        Activity<DictationActivityAttributes>.activities.lazy
            .filter { $0.activityState == .active }
            .map(\.content.state.stage).first(where: \.isRunning)
    }
}

struct DictateControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(
            kind: "is.waiwai.dictation.dictate",
            provider: DictateControlProvider()
        ) { stage in
            ControlWidgetToggle(
                "Dictate",
                isOn: stage != nil,
                action: ToggleDictationIntent()
            ) { running in
                Label(
                    !running ? "Dictate" : stage == .paused ? "Paused" : "Listening",
                    systemImage: running ? "stop.circle.fill" : "record.circle"
                )
            }
            .tint(Bauspiel.Brand.dot)
        }
        .displayName("Dictate")
        .description("Start or stop dictation on this device.")
    }
}

/// The take while it is recorded and written. The island says only three
/// things, each with its sign: listening and paused, with the time, and writing.
struct DictationLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DictationActivityAttributes.self) { context in
            LockScreenTake(state: context.state.seen(isStale: context.isStale))
        } dynamicIsland: { context in
            let state = context.state.seen(isStale: context.isStale)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    StageSign(stage: state.stage, size: 20)
                        .foregroundStyle(.white)
                        .environment(\.colorScheme, .dark)
                        .frame(height: Bauspiel.Size.target)
                        .padding(.leading, 8)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Elapsed(state: state)
                        .font(.body.monospacedDigit())
                        .foregroundStyle(.white)
                        .frame(height: Bauspiel.Size.target)
                        .padding(.trailing, 8)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack(spacing: 12) {
                        Text(Self.headline(state))
                            .font(.headline)
                            .foregroundStyle(.white)
                        Spacer(minLength: 0)
                        if state.stage.isRunning {
                            StopBlock()
                                .environment(\.colorScheme, .dark)
                        }
                    }
                    .padding(.horizontal, 8)
                }
            } compactLeading: {
                CompactSign(stage: state.stage)
                    .environment(\.colorScheme, .dark)
            } compactTrailing: {
                if state.stage.isRunning {
                    Elapsed(state: state)
                        .font(.body.monospacedDigit())
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        .frame(maxWidth: 52)
                }
            } minimal: {
                CompactSign(stage: state.stage)
                    .environment(\.colorScheme, .dark)
            }
        }
    }

    /// A state is a short label: lowercase, no ellipsis.
    static func headline(_ state: DictationActivityAttributes.ContentState) -> String {
        switch state.stage {
        case .listening: String(localized: "Listening")
        case .paused: String(localized: "Paused")
        case .writing: String(localized: "Writing")
        case .written: String(localized: "Done")
        case .failed: String(localized: "Couldn’t write this dictation")
        case .interrupted: String(localized: "Interrupted dictation")
        }
    }

    /// The small facts under the headline: the length, the words, copied.
    static func facts(_ state: DictationActivityAttributes.ContentState) -> String? {
        switch state.stage {
        case .listening, .paused, .writing, .interrupted:
            return nil
        case .written:
            var parts: [String] = []
            if let words = state.wordCount { parts.append(String(localized: "\(words) words")) }
            if state.copied { parts.append(String(localized: "Copied")) }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        case .failed:
            return String(localized: "Open Ramble to try again.")
        }
    }
}

/// On the Lock Screen: the sign, the state, the time, and the stop block
/// while listening or paused, on the page colour.
///
/// The system resolves the card's background on its own and hands the words
/// a scheme of its choosing, so a light page could carry dark-scheme ink:
/// white words on a white card. Every colour here is resolved in the one
/// scheme the view is given, so the card and its words always agree.
private struct LockScreenTake: View {
    let state: DictationActivityAttributes.ContentState
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 12) {
            StageSign(stage: state.stage, size: 20)
                .foregroundStyle(resolved(Bauspiel.UIPalette.ink))
            VStack(alignment: .leading, spacing: 2) {
                Text(DictationLiveActivity.headline(state))
                    .font(.headline)
                    .foregroundStyle(resolved(Bauspiel.UIPalette.ink))
                if let facts = DictationLiveActivity.facts(state) {
                    Text(facts)
                        .typeset(Bauspiel.Typography.meta)
                        .foregroundStyle(resolved(Bauspiel.UIPalette.grey))
                }
            }
            Spacer(minLength: 8)
            Elapsed(state: state)
                .font(.body.monospacedDigit())
                .foregroundStyle(resolved(Bauspiel.UIPalette.ink))
            if state.stage.isRunning {
                StopBlock()
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .activityBackgroundTint(resolved(Bauspiel.UIPalette.card))
        .activitySystemActionForegroundColor(resolved(Bauspiel.UIPalette.ink))
    }

    private func resolved(_ color: UIColor) -> Color {
        Color(uiColor: color.resolvedColor(with: UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)))
    }
}

/// The stop block: the one thing on the card you push.
private struct StopBlock: View {
    var body: some View {
        Button(intent: StopDictationIntent()) {
            RecordFace(recording: true, side: Bauspiel.Size.target)
                .frame(width: Bauspiel.Size.target, height: Bauspiel.Size.target)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Stop")
    }
}

/// The take's sign at full size: listening, paused, writing, kept, or needs you.
private struct StageSign: View {
    let stage: DictationActivityAttributes.ContentState.Stage
    let size: CGFloat

    var body: some View {
        Group {
            switch stage {
            case .listening: SignView(sign: .listening, size: size)
            case .paused:
                // The pause of the button that paused it, in the app.
                Image(systemName: "pause.fill").resizable().scaledToFit().frame(height: size)
            case .writing: SignView(sign: .writing, size: size)
            case .written: SignView(sign: .done, size: size)
            case .failed, .interrupted: SignView(sign: .needsYou, size: size)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(DictationLiveActivity.headline(.init(stage: stage, startedAt: .now, copied: false)))
    }
}

/// The compact island: the listening sign, the pause or the writing dots, and
/// nothing else. A finished take leaves the island at once, so its sign is a fallback.
private struct CompactSign: View {
    let stage: DictationActivityAttributes.ContentState.Stage

    var body: some View {
        StageSign(stage: stage, size: 16)
            .foregroundStyle(.white)
            .padding(.leading, 2)
    }
}

/// The running time while listening (the system counts it, no updates
/// needed), the take's length while paused and afterwards.
private struct Elapsed: View {
    let state: DictationActivityAttributes.ContentState

    var body: some View {
        if state.stage == .listening {
            Text(timerInterval: state.startedAt...state.startedAt.addingTimeInterval(24 * 3600), countsDown: false)
                .multilineTextAlignment(.trailing)
        } else if let duration = state.duration {
            Text(Duration.seconds(duration).formatted(.time(pattern: .minuteSecond)))
        }
    }
}
