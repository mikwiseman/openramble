import OpenRambleKit
import SwiftUI
import UIKit

/// The dictation keyboard: the red record block and the word "speak", recent
/// takes and snippets above, soft keys below, on the page colour.
///
/// Opens the main OpenRamble app to run the full on-device Parakeet engine
/// (iOS limits keyboard extensions to ~50 MB RAM) and automatically inserts the
/// finished text at the cursor when the user returns. Also provides one-tap
/// insertion of recent takes and voice snippets without leaving the active app.
@MainActor
@objc(KeyboardViewController)
final class KeyboardViewController: UIInputViewController {
    private let state = KeyboardState()
    private var hostingController: UIHostingController<KeyboardBarView>?
    private var backspaceTimer: Timer?

    override func viewDidLoad() {
        super.viewDidLoad()

        let rootView = KeyboardBarView(
            state: state,
            onDictate: { [weak self] in self?.openMainAppForDictation() },
            onInsert: { [weak self] text in self?.insert(text) },
            onUndo: { [weak self] in self?.undoLastInsertion() },
            onSpace: { [weak self] in self?.textDocumentProxy.insertText(" ") },
            onReturn: { [weak self] in self?.textDocumentProxy.insertText("\n") },
            onBackspaceTap: { [weak self] in self?.textDocumentProxy.deleteBackward() },
            onBackspacePressChanged: { [weak self] pressing in self?.setBackspaceRepeating(pressing) },
            onNextKeyboard: { [weak self] in self?.advanceToNextInputMode() }
        )

        let host = UIHostingController(rootView: rootView)
        host.view.backgroundColor = Bauspiel.UIPalette.page
        host.view.translatesAutoresizingMaskIntoConstraints = false

        addChild(host)
        view.addSubview(host.view)
        host.didMove(toParent: self)

        let heightConstraint = host.view.heightAnchor.constraint(equalToConstant: 214)
        heightConstraint.priority = .defaultHigh

        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            heightConstraint,
        ])
        hostingController = host
        refreshBridgeState()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshBridgeState()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        setBackspaceRepeating(false)
    }

    override func textDidChange(_ textInput: (any UITextInput)?) {
        super.textDidChange(textInput)
        state.showsGlobe = needsInputModeSwitchKey
    }

    private func refreshBridgeState() {
        state.showsGlobe = needsInputModeSwitchKey
        state.hasFullAccess = hasFullAccess
        guard hasFullAccess else { return }
        let snapshot = KeyboardBridge.loadSnapshot()
        state.recentTakes = snapshot.recentTakes
        state.snippets = snapshot.snippets
        state.isModelReady = snapshot.isModelReady
        if let pending = KeyboardBridge.consumePendingInsertion() {
            insert(pending, announce: "Your words are in.")
        }
    }

    private func insert(_ text: String, announce: String? = nil) {
        guard !text.isEmpty else { return }
        let prefix: String
        if let before = textDocumentProxy.documentContextBeforeInput,
           let last = before.last,
           !last.isWhitespace,
           !text.hasPrefix(" "),
           !text.hasPrefix("\n") {
            prefix = " "
        } else {
            prefix = ""
        }
        let payload = prefix + text
        textDocumentProxy.insertText(payload)
        state.lastInsertedCount = payload.count
        if let announce {
            state.statusBanner = announce
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2.2))
                if self?.state.statusBanner == announce {
                    self?.state.statusBanner = nil
                }
            }
        }
    }

    private func undoLastInsertion() {
        let count = state.lastInsertedCount
        guard count > 0 else { return }
        for _ in 0..<count {
            textDocumentProxy.deleteBackward()
        }
        state.lastInsertedCount = 0
        state.statusBanner = nil
    }

    private func setBackspaceRepeating(_ pressing: Bool) {
        backspaceTimer?.invalidate()
        backspaceTimer = nil
        guard pressing else { return }
        backspaceTimer = Timer.scheduledTimer(withTimeInterval: 0.085, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.textDocumentProxy.deleteBackward()
            }
        }
    }

    private func openMainAppForDictation() {
        guard hasFullAccess else {
            state.statusBanner = "Turn on Allow Full Access in Settings, Keyboards."
            return
        }
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication {
                application.open(KeyboardBridge.keyboardDictateURL, options: [:], completionHandler: nil)
                return
            }
            responder = current.next
        }
    }
}

@MainActor
@Observable
private final class KeyboardState {
    enum StripMode: String, CaseIterable {
        case recent
        case snippets
    }

    var stripMode: StripMode = .recent
    var recentTakes: [KeyboardBridge.RecentTake] = []
    var snippets: [KeyboardBridge.Snippet] = []
    var isModelReady = false
    var hasFullAccess = false
    var showsGlobe = true
    var lastInsertedCount = 0
    var statusBanner: String?
}

private struct KeyboardBarView: View {
    @Bindable var state: KeyboardState
    let onDictate: () -> Void
    let onInsert: (String) -> Void
    let onUndo: () -> Void
    let onSpace: () -> Void
    let onReturn: () -> Void
    let onBackspaceTap: () -> Void
    let onBackspacePressChanged: (Bool) -> Void
    let onNextKeyboard: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            topStrip
                .frame(height: Bauspiel.Size.target)

            HStack(spacing: 16) {
                RecordBlock(recording: false, action: onDictate)
                    .accessibilityLabel("Speak with OpenRamble")
                    .accessibilityHint("Opens OpenRamble to listen, then brings your words back here.")
                Group {
                    if let banner = state.statusBanner {
                        Text(banner)
                            .typeset(Bauspiel.Typography.note)
                            .foregroundStyle(Bauspiel.Palette.ink)
                    } else if !state.hasFullAccess {
                        Text("Allow Full Access in Settings, Keyboards, to bring your words back here.")
                            .typeset(Bauspiel.Typography.note)
                            .foregroundStyle(Bauspiel.Palette.grey)
                    } else {
                        Text("speak")
                            .typeset(Bauspiel.Typography.heading)
                            .foregroundStyle(Bauspiel.Palette.ink)
                            .accessibilityHidden(true)
                    }
                }
                .lineLimit(3)
                .frame(maxWidth: 200, alignment: .leading)
            }
            .frame(maxWidth: .infinity)

            utilityRow
        }
        .padding(.horizontal, 8)
        .padding(.top, 4)
        .padding(.bottom, 4)
        .background(Bauspiel.Palette.page)
    }

    @ViewBuilder
    private var topStrip: some View {
        HStack(spacing: 4) {
            if !state.snippets.isEmpty {
                Button {
                    state.stripMode = state.stripMode == .recent ? .snippets : .recent
                } label: {
                    Image(state.stripMode == .recent ? "ic-snippets" : "ic-history")
                        .resizable()
                        .frame(width: Bauspiel.Size.icon, height: Bauspiel.Size.icon)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .frame(width: Bauspiel.Size.iconBlock, height: Bauspiel.Size.iconBlock)
                        .background(Bauspiel.Palette.soft, in: block)
                        .frame(width: Bauspiel.Size.target, height: Bauspiel.Size.target)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(state.stripMode == .recent ? "Show voice snippets" : "Show recent takes")
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    if state.stripMode == .recent {
                        if state.recentTakes.isEmpty {
                            Text("Your recent takes appear here, one press to insert.")
                                .typeset(Bauspiel.Typography.note)
                                .foregroundStyle(Bauspiel.Palette.grey)
                                .padding(.horizontal, 8)
                        } else {
                            ForEach(state.recentTakes) { take in
                                chip(preview(take.text)) { onInsert(take.text) }
                            }
                        }
                    } else {
                        ForEach(state.snippets) { snippet in
                            chip(snippet.trigger) { onInsert(snippet.expansion) }
                        }
                    }
                }
                .padding(.horizontal, 2)
            }
        }
    }

    private func chip(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .typeset(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.ink)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(height: Bauspiel.Size.iconBlock)
                .background(Bauspiel.Palette.soft, in: block)
                .frame(height: Bauspiel.Size.target)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private var utilityRow: some View {
        HStack(spacing: 6) {
            if state.showsGlobe {
                key(width: 46, label: "Next keyboard", action: onNextKeyboard) {
                    Image(systemName: "globe")
                }
            }
            if state.lastInsertedCount > 0 {
                key(label: "Undo", action: onUndo) {
                    Text("undo")
                        .typeset(Bauspiel.Typography.labelCompact)
                        .padding(.horizontal, 12)
                }
            }
            key(width: nil, label: "Space", action: onSpace) {
                Text("space")
                    .typeset(Bauspiel.Typography.labelCompact)
                    .frame(maxWidth: .infinity)
            }
            key(width: 54, label: "Return", action: onReturn) {
                Image(systemName: "return")
            }
            Button(action: onBackspaceTap) {
                keyFace(width: 48) { Image(systemName: "delete.left") }
            }
            .buttonStyle(.plain)
            .onLongPressGesture(minimumDuration: 0.35, pressing: { pressing in
                onBackspacePressChanged(pressing)
            }, perform: {})
            .accessibilityLabel("Delete")
        }
    }

    private func key(
        width: CGFloat? = nil, label: String, action: @escaping () -> Void,
        @ViewBuilder content: () -> some View
    ) -> some View {
        Button(action: action) {
            keyFace(width: width, content: content)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// A soft key: no glass, no shadow, the word in ink.
    private func keyFace(width: CGFloat?, @ViewBuilder content: () -> some View) -> some View {
        content()
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(Bauspiel.Palette.ink)
            .frame(width: width)
            .frame(maxWidth: width == nil ? .infinity : nil)
            .frame(height: Bauspiel.Size.control)
            .background(Bauspiel.Palette.soft, in: block)
            .contentShape(block)
    }

    private var block: RoundedRectangle {
        RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous)
    }

    private func preview(_ text: String) -> String {
        let single = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard single.count > 34 else { return single }
        return String(single.prefix(33)) + "…"
    }
}
