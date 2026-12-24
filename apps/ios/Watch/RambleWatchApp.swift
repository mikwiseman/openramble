import SwiftUI
import WatchKit

/// Ramble on the watch. It records; the iPhone writes the words and keeps
/// them, and the words come back here to be read.
@main
struct RambleWatchApp: App {
    @WKApplicationDelegateAdaptor private var system: WatchSystem
    @Environment(\.scenePhase) private var scene

    var body: some Scene {
        WindowGroup {
            WatchPage(dictation: system.dictation)
                // The complication opens this address: a tap on the watch face
                // is a tap on the red button.
                .onOpenURL { _ in Task { await system.dictation.start() } }
        }
        .onChange(of: scene) { _, now in if now == .active { system.dictation.sendWaiting() } }
    }
}

/// The iPhone answers also while nobody looks at the watch.
@MainActor
final class WatchSystem: NSObject, WKApplicationDelegate {
    let dictation = WatchDictation()

    func handle(_ backgroundTasks: Set<WKRefreshBackgroundTask>) {
        for task in backgroundTasks {
            guard task is WKWatchConnectivityRefreshBackgroundTask else {
                task.setTaskCompletedWithSnapshot(false)
                continue
            }
            Task {
                await dictation.finishBackgroundWork()
                task.setTaskCompletedWithSnapshot(false)
            }
        }
    }
}

/// One page: what is happening, the field, and one button.
struct WatchPage: View {
    let dictation: WatchDictation

    var body: some View {
        Group {
            if case let .words(text) = dictation.stage {
                // The words have the whole page, and the button comes after
                // them: over them it hid what they say.
                ScrollView {
                    Text(text)
                        .font(.custom("Onest-Regular", size: 17, relativeTo: .body))
                        .foregroundStyle(WatchPalette.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)
                    button.padding(.top, 12)
                }
            } else {
                // With the largest text a message may need the whole page. It
                // is never cut: the reeds make room, and the page scrolls.
                ViewThatFits(in: .vertical) {
                    VStack(spacing: 4) {
                        WatchStatus(dictation: dictation).fixedSize(horizontal: false, vertical: true)
                        WatchReeds(phase: phase, level: dictation.loudness)
                            .frame(minHeight: 20, idealHeight: 20, maxHeight: .infinity)
                        button
                    }
                    ScrollView {
                        WatchStatus(dictation: dictation)
                        button.padding(.top, 8)
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .containerBackground(.black, for: .navigation)
        // Said aloud when a dictation has come to something, never while the
        // microphone is open.
        .onChange(of: dictation.stage) { _, stage in
            switch stage {
            case .ready, .listening: break
            case .words: AccessibilityNotification.ScreenChanged().post()
            default:
                let headline = String(localized: WatchStatus(dictation: dictation).headline)
                AccessibilityNotification.Announcement(headline).post()
            }
        }
    }

    private var phase: ReedField.Phase {
        switch dictation.stage {
        case .listening: .listening
        case .waiting where dictation.isPhoneNear, .kept(writing: true): .writing
        // The reeds stand and wait. The sun comes up with the microphone.
        default: .paused
        }
    }

    private var button: some View {
        Button { Task { await dictation.toggle() } } label: {
            WatchRecordDisc(active: dictation.isListening)
                .frame(maxWidth: .infinity)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // Two fingers together: a hand that holds something can dictate, too.
        .handGestureShortcut(.primaryAction)
        .accessibilityLabel(dictation.isListening ? "Stop" : "Dictate")
    }
}

/// The state in words, and the time while the microphone is open.
private struct WatchStatus: View {
    let dictation: WatchDictation

    var body: some View {
        VStack(spacing: 0) {
            Text(headline)
                .font(.custom("Onest-Medium", size: 17, relativeTo: .headline))
                .foregroundStyle(WatchPalette.ink)
            if case let .listening(since) = dictation.stage {
                Text(timerInterval: since ... since.addingTimeInterval(24 * 3600), countsDown: false)
                    .font(.body.monospacedDigit())
                    .foregroundStyle(WatchPalette.caption)
            } else if let note {
                Text(note)
                    .font(.custom("Onest-Regular", size: 13, relativeTo: .footnote))
                    .foregroundStyle(WatchPalette.caption)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    fileprivate var headline: LocalizedStringResource {
        switch dictation.stage {
        case .ready: "Dictate"
        case .listening: "Listening"
        case .waiting: dictation.isPhoneNear ? "Sending to iPhone" : "Saved"
        case .kept(writing: true): "Writing"
        case .kept(writing: false): "Saved on iPhone"
        case .noWords: "No words were heard in this recording."
        case .notYourVoice: "Your voice wasn’t heard"
        case .notAllowed: "The microphone is off for Ramble."
        case .didNotStart: "The microphone did not start."
        case .words: ""
        }
    }

    private var note: LocalizedStringKey? {
        switch dictation.stage {
        case .waiting where !dictation.isPhoneNear: "Goes to iPhone when it’s near."
        case .notAllowed: "In Settings, turn on Microphone."
        case .ready where dictation.waiting > 0: "Waiting for iPhone: \(dictation.waiting)"
        default: nil
        }
    }
}

/// The record button of the iPhone at the size of a watch.
struct WatchRecordDisc: View {
    let active: Bool
    private let side = 52.0
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let core = side * (active ? 0.40 : 0.77)
        RoundedRectangle(cornerRadius: core * (active ? 0.24 : 0.5), style: .continuous)
            .fill(WatchPalette.dot.gradient)
            .frame(width: core, height: core)
            .animation(still ? nil : .spring(duration: 0.24, bounce: 0.1), value: active)
            .frame(width: side, height: side)
            .background(Circle().fill(WatchPalette.raised))
            .overlay(Circle().strokeBorder(WatchPalette.caption.opacity(0.38), lineWidth: 1))
    }
}
