import SwiftUI

/// Everything the page can do, at the thumb: the record control in the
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
            beside(alone) {
                GlassCircle(tool: "il-search", label: "Search", action: search)
                    .accessibilityHint("Finds a dictation by its words.")
            }
            record
            beside(alone) {
                MoreMenu(items: [
                    .init(title: String(localized: "Add audio or video"), image: "il-folder", action: openFile),
                    .init(title: String(localized: "How Ramble works"), image: "il-info", action: guide),
                    .init(title: String(localized: "Settings"), image: "il-settings", action: settings),
                ])
            }
        }
    }

    /// A control beside the block or, while the block stands alone, only its
    /// place: gone for touch and for VoiceOver, and the block does not move.
    private func beside(_ alone: Bool, @ViewBuilder _ control: () -> some View) -> some View {
        Group {
            if alone {
                Color.clear
            } else {
                control()
            }
        }
        .frame(width: 52, height: 52)
        .padding(.top, (Bauspiel.Size.record - 52) / 2)
    }

    /// Three equal thirds: the cross at the leading edge, stop in the middle,
    /// the time centred in the last third.
    private var listening: some View {
        ListeningControls(
            discardHint: dictation.continuingID == nil
                ? "Stops listening and throws this dictation away."
                : "Stops listening and keeps your earlier recording untouched."
        )
    }

    private var record: some View {
        RecordBlock(recording: dictation.isRecording) {
            Task { await dictation.toggle() }
        }
    }
}

/// The active recording deck: discard on the left, stop control in the
/// middle, and tabular running time on the right. Shared by the home page and
/// a take being continued.
struct ListeningControls: View {
    @Environment(Dictation.self) private var dictation
    var discardHint: LocalizedStringKey = "Stops listening and throws this dictation away."

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            GlassCircle(tool: "il-delete", diameter: Bauspiel.Size.target, label: "Discard", action: dictation.discard)
                .accessibilityHint(discardHint)
                .padding(.top, (Bauspiel.Size.record - Bauspiel.Size.target) / 2)
                .frame(maxWidth: .infinity, alignment: .leading)
            RecordBlock(recording: dictation.isRecording) {
                Task { await dictation.toggle() }
            }
            RunningTime()
                .frame(height: Bauspiel.Size.record)
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 16)
    }
}

/// More, beside the record block: the system's own glass button holding the
/// system's own menu. A SwiftUI `Menu` with a drawn label reaches VoiceOver
/// twice, as the menu and as an unnamed button inside it; this is one
/// button, named once.
struct MoreMenu: UIViewRepresentable {
    struct Item {
        let title: String
        let image: String
        let action: () -> Void
    }

    let items: [Item]

    func makeUIView(context: Context) -> UIButton {
        var configuration = UIButton.Configuration.glass()
        // At the tool size, as `ToolImage` draws it.
        let side = Bauspiel.Size.icon
        configuration.image = UIImage(named: "ic-more").map { drawing in
            UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
                drawing.draw(in: CGRect(x: 0, y: 0, width: side, height: side))
            }
            .withRenderingMode(.alwaysTemplate)
        }
        configuration.cornerStyle = .capsule
        configuration.contentInsets = .zero
        let button = UIButton(configuration: configuration)
        button.showsMenuAsPrimaryAction = true
        button.accessibilityLabel = String(localized: "More")
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        button.configuration?.baseForegroundColor = Bauspiel.UIPalette.ink
        button.menu = UIMenu(children: items.map { item in
            UIAction(title: item.title, image: UIImage(named: item.image)) { _ in item.action() }
        })
        button.isEnabled = context.environment.isEnabled
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIButton, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 52, height: proposal.height ?? 52)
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
                ToolImage(name: "ic-search")
                    .foregroundStyle(Bauspiel.Palette.grey)
                    .accessibilityHidden(true)
                TextField(text: $query) {
                    Text("Search dictations").foregroundStyle(Bauspiel.Palette.grey)
                }
                .accessibilityLabel("Search")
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
                            .frame(width: Bauspiel.Size.target, height: Bauspiel.Size.target)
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
