import SwiftUI

/// Everything the page can do, in one group of Liquid Glass at the thumb.
///
/// The record button is in the middle, with a red mark in it: the one red
/// thing in the app. A smaller piece of glass sits on each side. At rest they
/// are Search and More; while a take records the same two pieces become
/// Discard and the running time, so nothing on the screen moves except what
/// the pieces mean.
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
                        .font(.subheadline.monospacedDigit())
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
        .animation(reduceMotion ? nil : .spring(duration: 0.45, bounce: 0.25), value: recording)
    }
}

/// Red dot to record, red square to stop: the one red thing in the app.
struct RecordMark: View {
    let recording: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        RoundedRectangle(cornerRadius: recording ? 7 : 15, style: .continuous)
            .fill(Theme.recording)
            .frame(width: recording ? 24 : 30, height: recording ? 24 : 30)
            .animation(reduceMotion ? nil : .spring(duration: 0.35, bounce: 0.3), value: recording)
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

/// The voice while it speaks: thin bars, newest on the right, older ones fading.
struct VoiceView: View {
    let levels: [Float]

    var body: some View {
        Canvas { context, size in
            let count = levels.count
            guard count > 0 else { return }
            let gap: CGFloat = 3
            let width = max(1, (size.width - gap * CGFloat(count - 1)) / CGFloat(count))
            for (index, level) in levels.enumerated() {
                let height = max(width, CGFloat(level) * size.height)
                let rect = CGRect(
                    x: CGFloat(index) * (width + gap),
                    y: (size.height - height) / 2,
                    width: width,
                    height: height
                )
                let age = Double(index + 1) / Double(count)
                context.fill(
                    Path(roundedRect: rect, cornerRadius: width / 2),
                    with: .color(.primary.opacity(0.18 + 0.82 * age))
                )
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Listening")
    }
}

/// A short word above the controls: "Copied", or what went wrong.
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
                    .font(.subheadline)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .glassEffect(.regular, in: .rect(cornerRadius: 22))
                    .transition(reduceMotion ? AnyTransition.opacity : AnyTransition(.blurReplace).combined(with: .offset(y: 8)))
                    .id(notice)
            }
        }
        .padding(.horizontal, Theme.margin)
        .animation(.smooth(duration: 0.35), value: notice)
    }

    @ViewBuilder private func content(_ notice: Dictation.Notice) -> some View {
        switch notice {
        case .copied:
            Label("Copied", systemImage: "checkmark")
        case .microphoneDenied:
            HStack(spacing: 14) {
                Text("OpenRamble can’t hear you.")
                Button("Allow") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    dictation.dismissNotice()
                }
                .fontWeight(.medium)
            }
        case let .message(text):
            Text(text)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
