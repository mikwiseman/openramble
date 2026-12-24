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
        DictateWidget()
    }
}

private typealias Stage = DictationActivityAttributes.ContentState.Stage

/// The take that is recorded now, for the control and the widget, and how
/// long to believe it.
///
/// A card the app no longer keeps up to date belongs to an app that was
/// closed: there is nothing to stop, so it does not count.
private func runningTake() -> ActivityContent<DictationActivityAttributes.ContentState>? {
    Activity<DictationActivityAttributes>.activities.lazy
        .filter { $0.activityState == .active }
        .map(\.content).first(where: \.state.stage.isRunning)
}

/// Control Center toggle bound to the dictation that is currently running.
private struct DictateControlProvider: ControlValueProvider {
    var previewValue: Stage? { nil }

    func currentValue() async throws -> Stage? { runningTake()?.state.stage }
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

/// One button on the Home Screen and beside the map in the car: tap, speak,
/// tap. It needs no look at the phone, so it is the whole of Ramble in CarPlay.
struct DictateWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: DictationActivityAttributes.widgetKind, provider: DictateTimeline()) { entry in
            DictateTile(take: entry.take)
                .containerBackground(Bauspiel.Palette.sheet, for: .widget)
        }
        .configurationDisplayName("Dictate")
        .description("Start or stop dictation on this device.")
        // CarPlay shows the small size only.
        .supportedFamilies([.systemSmall])
    }
}

private struct DictateTimeline: TimelineProvider {
    struct Entry: TimelineEntry {
        let date: Date
        let take: DictationActivityAttributes.ContentState?
    }

    func placeholder(in _: Context) -> Entry { Entry(date: .now, take: nil) }

    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(Entry(date: .now, take: context.isPreview ? nil : runningTake()?.state))
    }

    /// The app draws the tile again whenever a recording begins, waits or
    /// ends, and twice a minute in between. Once it no longer does, it was
    /// closed in the middle, and the tile offers to start by itself.
    func getTimeline(in _: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        let take = runningTake()
        var entries = [Entry(date: .now, take: take?.state)]
        if let end = take?.staleDate { entries.append(Entry(date: end, take: nil)) }
        completion(Timeline(entries: entries, policy: .never))
    }
}

/// The whole tile is one button with the sign the app's own record button
/// carries: a red disc to start, a square to stop.
private struct DictateTile: View {
    let take: DictationActivityAttributes.ContentState?
    /// As large as the smallest tile holds above a line of text: in the car it
    /// is found and pressed at arm's length.
    private static let side: CGFloat = 76

    var body: some View {
        if take == nil {
            Button(intent: DictateIntent()) { face }.buttonStyle(.plain)
        } else {
            Button(intent: StopDictationIntent()) { face }.buttonStyle(.plain)
                .accessibilityLabel("Stop")
        }
    }

    private var face: some View {
        VStack(spacing: 10) {
            RecordFace(recording: take != nil, side: Self.side)
                .frame(width: Self.side, height: Self.side)
                .widgetAccentable()
            Group {
                if let take, take.stage == .listening {
                    Elapsed(state: take)
                        .font(.title3.weight(.semibold).monospacedDigit())
                        .multilineTextAlignment(.center)
                } else {
                    Text(take == nil ? "Dictate" : "Paused").typeset(Bauspiel.Typography.heading)
                }
            }
            .foregroundStyle(Bauspiel.Palette.ink)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(.rect)
    }
}

/// The take while it is recorded and written. The island says only three
/// things, each with its sign: listening and paused, with the time, and writing.
struct DictationLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DictationActivityAttributes.self) { context in
            TakeCard(state: context.state.seen(isStale: context.isStale))
        } dynamicIsland: { context in
            let state = context.state.seen(isStale: context.isStale)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    StageSign(stage: state.stage, size: 20)
                        .foregroundStyle(.white)
                        .environment(\.colorScheme, .dark)
                        // The word itself stands beside it.
                        .accessibilityHidden(true)
                        .frame(height: Bauspiel.Size.target)
                        .padding(.leading, 8)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Elapsed(state: state)
                        .font(.body.monospacedDigit())
                        .multilineTextAlignment(.trailing)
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
                        .multilineTextAlignment(.trailing)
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
        // The dashboard of a car and the Smart Stack of a watch.
        .supplementalActivityFamilies([.small])
    }

    /// A state is a short label: lowercase, no ellipsis.
    static func headline(_ state: DictationActivityAttributes.ContentState) -> String {
        switch state.stage {
        case .listening: String(localized: "Listening")
        case .paused: String(localized: "Paused")
        case .writing: String(localized: "Writing")
        case .written: String(localized: "Done")
        case .silent: String(localized: "No speech detected")
        case .failed: String(localized: "Couldn’t write this dictation")
        case .interrupted: String(localized: "Interrupted dictation")
        }
    }

    /// The small facts under the headline: the length, the words, copied.
    static func facts(_ state: DictationActivityAttributes.ContentState) -> String? {
        switch state.stage {
        case .listening, .paused, .writing, .silent:
            return nil
        case .written:
            var parts: [String] = []
            if let words = state.wordCount { parts.append(String(localized: "\(words) words")) }
            if state.copied { parts.append(String(localized: "Copied")) }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        case .failed:
            return String(localized: "Open Ramble to try again.")
        case .interrupted:
            return String(localized: "Open Ramble to finish it.")
        }
    }
}

private struct TakeCard: View {
    let state: DictationActivityAttributes.ContentState
    @Environment(\.activityFamily) private var family

    var body: some View {
        if family == .small { SmallTake(state: state) } else { LockScreenTake(state: state) }
    }
}

/// In the car: the sign, the state and the time, read in one glance. Nothing
/// to push, since CarPlay passes no touch on to a Live Activity, and no word
/// that asks the driver to take the phone.
private struct SmallTake: View {
    let state: DictationActivityAttributes.ContentState

    var body: some View {
        let timed = state.stage.needsTheApp || state.stage == .written
        HStack(spacing: 12) {
            StageSign(stage: state.stage, size: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                // A state is one word and stays whole. What went wrong is a
                // sentence and has the lines of the time as well.
                Text(DictationLiveActivity.headline(state))
                    .font(.headline)
                    .lineLimit(timed ? 1 : 3)
                    .minimumScaleFactor(0.7)
                if timed {
                    Elapsed(state: state)
                        .font(.title.monospacedDigit().weight(.semibold))
                        .multilineTextAlignment(.leading)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(Bauspiel.Palette.ink)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .activityBackgroundTint(Bauspiel.Palette.sheet)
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
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(DictationLiveActivity.headline(state))
                    .font(.headline)
                    .foregroundStyle(resolved(Bauspiel.UIPalette.ink))
                if let facts = DictationLiveActivity.facts(state) {
                    Text(facts)
                        .typeset(Bauspiel.Typography.meta)
                        .foregroundStyle(resolved(Bauspiel.UIPalette.secondary))
                }
            }
            Spacer(minLength: 8)
            Elapsed(state: state)
                .font(.body.monospacedDigit())
                .multilineTextAlignment(.trailing)
                .foregroundStyle(resolved(Bauspiel.UIPalette.ink))
            if state.stage.isRunning {
                StopBlock()
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .activityBackgroundTint(resolved(Bauspiel.UIPalette.sheet))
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
            case .silent, .failed, .interrupted: SignView(sign: .needsYou, size: size)
            }
        }
        // One width for every sign, so the words stay put when the state changes.
        .frame(width: size)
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
/// needed), the take's length while paused and afterwards. A counted time
/// takes all the room there is, so each place says where its digits stand.
private struct Elapsed: View {
    let state: DictationActivityAttributes.ContentState

    var body: some View {
        if state.stage == .listening {
            Text(timerInterval: state.startedAt...state.startedAt.addingTimeInterval(24 * 3600), countsDown: false)
        } else if let duration = state.duration {
            Text(Duration.seconds(duration).formatted(.time(pattern: .minuteSecond)))
        }
    }
}
