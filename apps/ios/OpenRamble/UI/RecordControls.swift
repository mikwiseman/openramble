import DictationCore
import SwiftUI

/// One continuous touch target across idle, startup, listening and release.
/// UIKit reports touch-up outside and cancellation separately. A SwiftUI
/// button's highlight can also end when the finger merely moves out of bounds.
private struct CaptureTarget: UIViewRepresentable {
    let dictation: Dictation

    final class Control: UIControl {
        var dictation: Dictation?

        override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
            send(down: true)
            return true
        }

        override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
            send(down: false)
        }

        override func cancelTracking(with event: UIEvent?) {
            Task { [dictation] in await dictation?.cancelPress() }
        }

        private func send(down: Bool) {
            let instant = ContinuousClock.now
            Task { [dictation] in await dictation?.recordPress(down: down, at: instant) }
        }
    }

    func makeUIView(context: Context) -> Control { Control() }

    func updateUIView(_ control: Control, context: Context) {
        control.dictation = dictation
    }
}

struct RecordButton: View {
    @Environment(Dictation.self) private var dictation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var diameter: CGFloat = 88

    var body: some View {
        let active = dictation.phase != .idle
        let waiting = !active && dictation.heldTake.map { !dictation.canContinue($0) } == true
        ZStack {
            RecordDisc(active: active, diameter: diameter)
                .opacity(waiting || dictation.phase == .starting ? 0.22 : 1)
            if waiting || dictation.phase == .starting { ProgressView() }
        }
        .overlay { CaptureTarget(dictation: dictation).allowsHitTesting(!waiting) }
        .contentShape(.circle)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(active ? "Stop recording" : waiting ? "Writing" :
                            dictation.heldTake == nil ? "Dictate" : "Continue recording")
        .accessibilityHint(active ? "Stops listening and writes your words." :
                            "Hold to speak and let go, or press once to start and again to stop.")
        .accessibilityAction {
            guard !waiting else { return }
            Task {
                let instant = ContinuousClock.now
                await dictation.recordPress(down: true, at: instant)
                await dictation.recordPress(down: false, at: instant)
            }
        }
        .onDisappear { Task { await dictation.cancelPress() } }
    }
}

struct RecordingDock: View {
    @Environment(Dictation.self) private var dictation
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    var search: (() -> Void)?
    var openFile: (() -> Void)?
    var openWalkMode: (() -> Void)?
    var body: some View {
        let active = dictation.phase != .idle
        let compact = verticalSizeClass == .compact
        VStack(spacing: 10) {
            NoticeView()
            if active && (dictation.isRecording || dictation.isPaused) {
                HStack(spacing: 10) {
                    Button {
                        dictation.togglePauseRecording()
                    } label: {
                        Label(
                            dictation.isPaused ? "Resume" : "Pause",
                            systemImage: dictation.isPaused ? "play.fill" : "pause.fill"
                        )
                        .typeset(Bauspiel.Typography.smallLabel)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 36)
                        .floatingGlassCapsule()
                    }
                    .buttonStyle(.plain)

                    Button {
                        _ = dictation.dropMomentFlag()
                    } label: {
                        Label {
                            Text(verbatim: MomentFlag.title(count: dictation.activeMomentFlags.count))
                        } icon: {
                            Image(systemName: "flag.fill")
                        }
                        .typeset(Bauspiel.Typography.smallLabel)
                        .foregroundStyle(Bauspiel.Brand.dot)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 36)
                        .floatingGlassCapsule()
                    }
                    .buttonStyle(.plain)
                    .sensoryFeedback(.impact(weight: .medium), trigger: dictation.flagDroppedCount)

                    if let openWalkMode {
                        Button(action: openWalkMode) {
                            Image(systemName: "figure.walk")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(Bauspiel.Palette.ink)
                                .frame(width: 36, height: 36)
                                .floatingGlassCapsule()
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Walk Mode")
                    }
                }
            }
            HStack(spacing: 12) {
                Group {
                    if active {
                        GlassCircle(tool: "il-delete", label: dictation.continuingID == nil ? "Discard" : "Discard New Part", action: dictation.discard)
                            .disabled(!dictation.isRecording && !dictation.isPaused)
                    } else if let search {
                        GlassCircle(tool: "il-search", label: "Search", action: search)
                    } else {
                        // The button stays in the middle.
                        Color.clear.frame(height: 1)
                    }
                }
                .frame(maxWidth: .infinity)
                RecordButton(diameter: compact ? 66 : 78)
                Group {
                    if active {
                        RunningTime()
                            .multilineTextAlignment(.center)
                    } else if dictation.heldTake != nil {
                        Button { dictation.endHoldSession() } label: {
                            Image(systemName: "checkmark").frame(width: 52, height: 52)
                        }
                        .buttonStyle(.plain)
                        .floatingGlassCapsule()
                        .accessibilityLabel("Done")
                    } else if let openFile {
                        GlassCircle(tool: "il-folder", label: "Add audio or video", action: openFile)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: 358)
            if !compact {
                Group {
                    if dictation.isPaused {
                        Text("Paused · tap Resume or Stop").typeset(Bauspiel.Typography.note)
                    } else if active && dictation.holding {
                        Text("Release to pause").typeset(Bauspiel.Typography.note)
                    } else if active {
                        Text("Tap to stop").typeset(Bauspiel.Typography.note)
                    } else if dictation.heldTake != nil {
                        Text("Continue recording").typeset(Bauspiel.Typography.labelCompact)
                    } else {
                        Text("Tap or hold to record").typeset(Bauspiel.Typography.note)
                    }
                }
                .foregroundStyle(Bauspiel.Palette.secondary)
                .multilineTextAlignment(.center)
                .frame(minHeight: 24)
                .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, compact ? 4 : 12)
        .frame(maxWidth: .infinity)

    }
}
/// The time a take has run, in the label face with its figures in columns.
struct RunningTime: View {
    @Environment(Dictation.self) private var dictation
    var tint: Color = Bauspiel.Palette.ink

    static let role = Bauspiel.Typography.Role(
        face: .label, size: 22, lineHeight: 28, tracking: 0, tabular: true, textStyle: .title2
    )

    static func interval(for dictation: Dictation) -> ClosedRange<Date>? {
        guard case let .recording(since) = dictation.phase else { return nil }
        // Dictation already offsets the start by the completed segments.
        return since...since.addingTimeInterval(24 * 3600)
    }

    var body: some View {
        if let interval = Self.interval(for: dictation) {
            Text(timerInterval: interval, countsDown: false)
                .typeset(Self.role)
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .accessibilityLabel("Recording time")
        } else if case let .paused(elapsed) = dictation.phase {
            Text(Duration.seconds(max(0, Int(elapsed.rounded(.down)))).formatted(.time(pattern: .minuteSecond)))
                .typeset(Self.role)
                .foregroundStyle(tint.opacity(0.65))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .accessibilityLabel("Recording time")
        }
    }
}

/// What there is to say above the controls: that the microphone is off,
/// that something was copied, or one sentence about what went wrong.
struct NoticeView: View {
    @Environment(Dictation.self) private var dictation
    @Environment(TakeStore.self) private var store
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var detail: Take.State? = nil

    static func visible(_ notice: Dictation.Notice?, on state: Take.State?) -> Dictation.Notice? {
        guard case let .message(message) = notice else { return notice }
        switch state {
        case let .failed(reason) where reason == message: return nil
        case .silent where message == String(localized: "No words were heard in this recording."): return nil
        default: return notice
        }
    }

    var body: some View {
        // A take that could not be saved outranks everything else there is to say.
        let notice = store.saveFailure.map(Dictation.Notice.message) ?? Self.visible(dictation.notice, on: detail)
        ZStack {
            if let notice {
                content(notice)
                    .transition(reduceMotion
                        ? .opacity
                        : .opacity.combined(with: .offset(y: Bauspiel.Motion.capsuleTravel)))
                    .id(notice)
            }
        }
        .padding(.horizontal, 24)
        .animation(Bauspiel.Motion.capsuleIn, value: notice)
    }

    @ViewBuilder private func content(_ notice: Dictation.Notice) -> some View {
        switch notice {
        case .copied:
            HStack(spacing: 8) {
                SignView(sign: .done, size: 16)
                Text("Copied")
                    .typeset(Bauspiel.Typography.labelCompact)
                    .foregroundStyle(Bauspiel.Palette.ink)
            }
            .padding(.horizontal, 16)
            .frame(minHeight: Bauspiel.Size.capsuleHeight)
            .background(Bauspiel.Palette.soft, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
            .accessibilityElement(children: .combine)
        case .microphoneDenied:
            // Shown only after the system has asked and been told no, so the
            // one way back is Settings.
            VStack(spacing: 12) {
                // The sign and its sentence are read once, as the sentence.
                VStack(spacing: 12) {
                    SignView(sign: .needsYou, size: 32)
                    Text("The microphone is off for Ramble.")
                        .typeset(Bauspiel.Typography.body)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .multilineTextAlignment(.center)
                }
                .accessibilityElement(children: .combine)
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    dictation.dismissNotice()
                }
                .buttonStyle(.ink)
                .padding(.top, 4)
            }
            .fixedSize(horizontal: false, vertical: true)
        case .discardUndo:
            HStack(spacing: 12) {
                Text("Discarded")
                    .typeset(Bauspiel.Typography.labelCompact)
                    .foregroundStyle(Bauspiel.Palette.ink)
                Button("Undo") {
                    dictation.undoDiscard()
                }
                .buttonStyle(.quiet)
            }
            .padding(.leading, 16)
            .padding(.trailing, 8)
            .frame(minHeight: Bauspiel.Size.capsuleHeight)
            .background(Bauspiel.Palette.soft, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
        case .stillRecording:
            HStack(spacing: 12) {
                Text("Still recording?")
                    .typeset(Bauspiel.Typography.labelCompact)
                    .foregroundStyle(Bauspiel.Palette.ink)
                Button("Keep going") {
                    dictation.keepRecording()
                }
                .buttonStyle(.quiet)
                Button("Stop") {
                    Task { await dictation.finish() }
                }
                .buttonStyle(.quiet)
            }
            .padding(.leading, 16)
            .padding(.trailing, 8)
            .frame(minHeight: Bauspiel.Size.capsuleHeight)
            .background(Bauspiel.Palette.soft, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
        case let .quietStop(id):
            HStack(spacing: 12) {
                Text("Recording stopped after a quiet stretch")
                    .typeset(Bauspiel.Typography.labelCompact)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Continue") {
                    Task { await dictation.continueAfterQuietStop(id) }
                }
                .buttonStyle(.quiet)
                .accessibilityHint("Records more audio onto the end of this dictation.")
            }
            .padding(.leading, 16)
            .padding(.trailing, 8)
            .padding(.vertical, 6)
            .frame(minHeight: Bauspiel.Size.capsuleHeight)
            .background(Bauspiel.Palette.soft, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
        case let .message(text):
            Text(text)
                .typeset(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.ink)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .frame(minHeight: Bauspiel.Size.capsuleHeight)
                .background(Bauspiel.Palette.soft, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
        }
    }
}
