import SwiftUI

/// Everything the page can do, in one group of Liquid Glass at the thumb.
///
/// The record button is in the middle, with a sculpted red mark in it: the one
/// red thing in the app. A smaller piece of glass sits on each side. At rest they
/// are Search and More; while a take records the same two pieces become Discard
/// and the running time, so nothing on the screen moves except what the pieces mean.
struct RecordControls: View {
    @Environment(Dictation.self) private var dictation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let glass: Namespace.ID
    let search: () -> Void
    let openFile: () -> Void
    let settings: () -> Void

    var body: some View {
        let recording = dictation.isRecording
        GlassEffectContainer(spacing: 22) {
            HStack(spacing: 22) {
                Button {
                    if recording { dictation.discard() } else { search() }
                } label: {
                    Image(systemName: recording ? "xmark" : "magnifyingglass")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(.secondary)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: Theme.sideSize, height: Theme.sideSize)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .glassEffectID("left", in: glass)
                .accessibilityLabel(recording ? "Discard" : "Search")
                .accessibilityHint(recording ? "Stops recording and throws this take away." : "Finds a take by its words.")

                Button {
                    Task { await dictation.toggle() }
                } label: {
                    RecordMark(recording: recording)
                        .frame(width: Theme.recordSize, height: Theme.recordSize)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .glassEffectID("record", in: glass)
                .disabled(dictation.phase == .starting)
                .accessibilityLabel(recording ? "Stop" : "Record")
                .accessibilityHint(recording ? "Stops recording and writes your words." : "Starts listening.")

                // One piece of glass, two meanings: the time while recording,
                // More at rest. The same id lets the glass carry over.
                if case let .recording(since) = dictation.phase {
                    Text(timerInterval: since...since.addingTimeInterval(24 * 3600), countsDown: false)
                        .font(.subheadline.weight(.medium).monospacedDigit())
                        // It lives inside a small circle; past this size
                        // the time is read from the Dynamic Island instead.
                        .dynamicTypeSize(...DynamicTypeSize.xLarge)
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .frame(width: Theme.sideSize, height: Theme.sideSize)
                        .glassEffect(.regular, in: .circle)
                        .glassEffectID("right", in: glass)
                        .accessibilityLabel("Recording time")
                } else {
                    Menu {
                        Button("Open Audio File", systemImage: "waveform", action: openFile)
                        Button("Settings", systemImage: "gearshape", action: settings)
                    } label: {
                        Label("More", systemImage: "ellipsis")
                            .labelStyle(.iconOnly)
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: Theme.sideSize, height: Theme.sideSize)
                            .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .glassEffectID("right", in: glass)
                }
            }
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.42, bounce: 0.22), value: recording)
    }
}

/// Red disc to record, rounded red square to stop: the one red mark in the app.
struct RecordMark: View {
    let recording: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
            .animation(reduceMotion ? nil : .spring(duration: 0.34, bounce: 0.28), value: recording)
    }
}

/// The field that replaces the controls while the person searches.
struct SearchBar: View {
    @Binding var query: String
    var focused: FocusState<Bool>.Binding
    let glass: Namespace.ID
    let close: () -> Void

    var body: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    TextField("Search your words", text: $query)
                        .focused(focused)
                        .submitLabel(.search)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    if !query.isEmpty {
                        Button {
                            query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.tertiary)
                                .frame(width: 32, height: Theme.sideSize)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear")
                    }
                }
                .padding(.leading, 18)
                .padding(.trailing, query.isEmpty ? 18 : 8)
                .frame(minHeight: Theme.sideSize)
                .glassEffect(.regular.interactive(), in: .capsule)
                .glassEffectID("left", in: glass)

                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: Theme.sideSize, height: Theme.sideSize)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .glassEffectID("right", in: glass)
                .accessibilityLabel("Close search")
            }
            .padding(.horizontal, 20)
        }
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

/// A short Liquid Glass pill above the controls: "Copied", or what went wrong.
struct NoticeView: View {
    @Environment(Dictation.self) private var dictation
    @Environment(TakeStore.self) private var store
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // A take that could not be saved outranks everything else there is to say.
        let notice = store.saveFailure.map(Dictation.Notice.message) ?? dictation.notice
        ZStack {
            if let notice {
                content(notice)
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 11)
                    .glassEffect(.regular, in: .capsule)
                    .transition(reduceMotion ? AnyTransition.opacity : AnyTransition(.blurReplace).combined(with: .offset(y: 8)))
                    .id(notice)
            }
        }
        .padding(.horizontal, Theme.margin)
        .animation(.smooth(duration: 0.32), value: notice)
    }

    @ViewBuilder private func content(_ notice: Dictation.Notice) -> some View {
        switch notice {
        case .copied:
            Label("Copied", systemImage: "checkmark")
                .foregroundStyle(Theme.success)
        case .microphoneDenied:
            HStack(spacing: 14) {
                Text("OpenRamble can’t hear you.")
                Button("Allow") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    dictation.dismissNotice()
                }
                .fontWeight(.semibold)
            }
        case let .message(text):
            Text(text)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
