import SwiftUI

/// Everything the page can do, at the thumb: the red record block in the
/// middle, search and more in the system's glass beside it. While a take
/// records the block is the stop block, the cross on the left throws the take
/// away, and the running time stands on the right.
struct RecordControls: View {
    @Environment(Dictation.self) private var dictation
    let search: () -> Void
    let openFile: () -> Void
    let guide: () -> Void
    let settings: () -> Void

    var body: some View {
        if dictation.isRecording {
            listening
        } else {
            ready
        }
    }

    private var ready: some View {
        // While the microphone is off, the block alone: pressing it is the fix.
        let alone = dictation.notice == .microphoneDenied
        return HStack(alignment: .top, spacing: 16) {
            GlassCircle(tool: "ic-search", label: "Search", action: search)
                .accessibilityHint("Finds a take by its words.")
                .padding(.top, (Bauspiel.Size.record - 52) / 2)
                .opacity(alone ? 0 : 1)
                .disabled(alone)
            record
            Menu {
                Button(action: openFile) { Label { Text("Open Audio File") } icon: { Image("ic-file") } }
                Button(action: guide) { Label { Text("How It Works") } icon: { Image("ic-info") } }
                Button(action: settings) { Label { Text("Settings") } icon: { Image("ic-settings") } }
            } label: {
                Image("ic-more")
                    .resizable()
                    .frame(width: Bauspiel.Size.icon, height: Bauspiel.Size.icon)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .frame(width: 52, height: 52)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .accessibilityLabel("More")
            .padding(.top, (Bauspiel.Size.record - 52) / 2)
            .opacity(alone ? 0 : 1)
            .disabled(alone)
        }
    }

    /// Three equal thirds: the cross at the leading edge, stop in the middle,
    /// the time centred in the last third.
    private var listening: some View {
        HStack(alignment: .top, spacing: 0) {
            GlassCircle(tool: "ic-close", diameter: Bauspiel.Size.target, label: "Discard", action: dictation.discard)
                .accessibilityHint("Stops listening and throws this take away.")
                .padding(.top, (Bauspiel.Size.record - Bauspiel.Size.target) / 2)
                .frame(maxWidth: .infinity, alignment: .leading)
            record
            RunningTime()
                .frame(height: Bauspiel.Size.record)
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 16)
    }

    private var record: some View {
        RecordBlock(recording: dictation.isRecording) {
            Task { await dictation.toggle() }
        }
    }
}

/// The time a take has run, in the label face with its figures in columns.
struct RunningTime: View {
    @Environment(Dictation.self) private var dictation

    static let role = Bauspiel.Typography.Role(
        face: .label, size: 22, lineHeight: 28, tracking: 0, tabular: true, textStyle: .title2
    )

    var body: some View {
        if case let .recording(since) = dictation.phase {
            Text(timerInterval: since...since.addingTimeInterval(24 * 3600), countsDown: false)
                .typeset(Self.role)
                .foregroundStyle(Bauspiel.Palette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .accessibilityLabel("Recording time")
        }
    }
}

/// The field that stands in for the controls while the person searches.
struct SearchBar: View {
    @Binding var query: String
    var focused: FocusState<Bool>.Binding
    let close: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            FieldBlock(focused: focused.wrappedValue) {
                Image("ic-search")
                    .resizable()
                    .frame(width: Bauspiel.Size.icon, height: Bauspiel.Size.icon)
                    .foregroundStyle(Bauspiel.Palette.grey)
                    .accessibilityHidden(true)
                TextField(text: $query) {
                    Text("search what you said").foregroundStyle(Bauspiel.Palette.grey)
                }
                .focused(focused)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .tint(Bauspiel.Palette.ink)
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image("ic-close-16")
                            .foregroundStyle(Bauspiel.Palette.grey)
                            .frame(width: 32, height: Bauspiel.Size.control)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear")
                }
            }
            GlassCircle(tool: "ic-close", label: "Close search", action: close)
        }
        .padding(.horizontal, 20)
    }
}

/// What there is to say above the controls: that the microphone is off,
/// that something was copied, or one sentence about what went wrong.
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
                Text("copied")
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
                SignView(sign: .needsYou, size: 32)
                Text("the microphone is off for OpenRamble.")
                    .typeset(Bauspiel.Typography.note)
                    .foregroundStyle(Bauspiel.Palette.grey)
                    .multilineTextAlignment(.center)
                Button("open settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    dictation.dismissNotice()
                }
                .buttonStyle(.ink)
                .padding(.top, 4)
            }
            .fixedSize(horizontal: false, vertical: true)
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
