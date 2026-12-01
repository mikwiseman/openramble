import SwiftUI

/// The Liquid Glass record control: one sculptural red mark in glass. While
/// recording it morphs into Stop as Discard and elapsed time emerge beside it.
struct RecordControls: View {
    @Environment(Dictation.self) private var dictation
    @Namespace private var glass

    var body: some View {
        GlassEffectContainer(spacing: 22) {
            HStack(spacing: 22) {
                if case .recording = dictation.phase {
                    Button {
                        dictation.discard()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 56, height: 56)
                            .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .glassEffectID("discard", in: glass)
                    .accessibilityLabel("Discard")
                    .accessibilityHint("Stops recording and throws this take away.")
                }

                Button {
                    Task { await dictation.toggle() }
                } label: {
                    RecordMark(recording: dictation.isRecording)
                        .frame(width: 84, height: 84)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .glassEffectID("record", in: glass)
                .disabled(dictation.phase == .starting)
                .accessibilityLabel(dictation.isRecording ? "Stop" : "Record")
                .accessibilityHint(dictation.isRecording ? "Stops recording and writes your words." : "Starts listening.")

                if case let .recording(since) = dictation.phase {
                    Text(timerInterval: since...since.addingTimeInterval(24 * 3600), countsDown: false)
                        .font(.subheadline.weight(.medium).monospacedDigit())
                        .dynamicTypeSize(...DynamicTypeSize.xLarge)
                        .minimumScaleFactor(0.6)
                        .foregroundStyle(.secondary)
                        .frame(width: 56, height: 56)
                        .glassEffect(.regular, in: .circle)
                        .glassEffectID("time", in: glass)
                        .accessibilityLabel("Recording time")
                }
            }
        }
        .animation(.spring(duration: 0.42, bounce: 0.22), value: dictation.isRecording)
    }
}

/// Red disc to record, rounded red square to stop: the one red mark in the app.
struct RecordMark: View {
    let recording: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: recording ? 8 : 16, style: .continuous)
            .fill(Theme.recording.gradient)
            .overlay {
                RoundedRectangle(cornerRadius: recording ? 8 : 16, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.28), Color.clear],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.75
                    )
            }
            .shadow(color: Theme.recording.opacity(0.28), radius: recording ? 8 : 6, y: 2)
            .frame(width: recording ? 26 : 32, height: recording ? 26 : 32)
            .animation(.spring(duration: 0.34, bounce: 0.28), value: recording)
    }
}

/// The voice while it speaks: organic edge-tapered bars matching macOS craft.
struct VoiceView: View {
    let levels: [Float]

    var body: some View {
        Canvas { context, size in
            let count = levels.count
            guard count > 0 else { return }
            let gap: CGFloat = 3.5
            let width = max(2, (size.width - gap * CGFloat(count - 1)) / CGFloat(count))
            for (index, level) in levels.enumerated() {
                let window = edgeWindow(index: index, count: count)
                let height = max(width, CGFloat(level) * size.height * window)
                let rect = CGRect(
                    x: CGFloat(index) * (width + gap),
                    y: (size.height - height) / 2,
                    width: width,
                    height: height
                )
                let age = Double(index + 1) / Double(count)
                let energy = level > 0.03 ? 1.0 : 0.65
                context.fill(
                    Path(roundedRect: rect, cornerRadius: width / 2),
                    with: .color(.primary.opacity((0.20 + 0.80 * age) * energy))
                )
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Listening")
    }

    private func edgeWindow(index: Int, count: Int) -> CGFloat {
        guard count >= 8 else { return 1 }
        let dist = min(index, count - 1 - index)
        switch dist {
        case 0: return 0.52
        case 1: return 0.74
        case 2: return 0.90
        default: return 1.0
        }
    }
}

/// A short Liquid Glass pill above the button: "Copied", or what went wrong.
struct NoticeView: View {
    @Environment(Dictation.self) private var dictation
    @Environment(\.openURL) private var openURL

    var body: some View {
        ZStack {
            if let notice = dictation.notice {
                content(notice)
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 11)
                    .glassEffect(.regular, in: .capsule)
                    .transition(.blurReplace.combined(with: .offset(y: 8)))
                    .id(notice)
            }
        }
        .padding(.horizontal, Theme.margin)
        .animation(.smooth(duration: 0.32), value: dictation.notice)
    }

    @ViewBuilder private func content(_ notice: Dictation.Notice) -> some View {
        switch notice {
        case .copied:
            Label("Copied", systemImage: "checkmark")
                .foregroundStyle(Theme.success)
        case .microphoneDenied:
            HStack(spacing: 14) {
                Text("OpenRamble can't hear you.")
                Button("Allow") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    dictation.dismissNotice()
                }
                .fontWeight(.semibold)
            }
        case let .message(text):
            Text(text)
                .multilineTextAlignment(.center)
        }
    }
}
