import OpenRambleKit
import SwiftUI
import UIKit

/// Minimal, tactile, 100% local voice dictation keyboard for iPhone.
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
        host.view.backgroundColor = .clear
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
            insert(pending, announce: "Inserted your dictation")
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
            state.statusBanner = "Enable Allow Full Access in Settings → Keyboards"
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
        case recent = "Recent"
        case snippets = "Snippets"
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

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 12) {
            topStrip
                .frame(height: 36)

            Spacer(minLength: 2)

            if let banner = state.statusBanner {
                Text(banner)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 12)
            } else if !state.hasFullAccess {
                Text("Allow Full Access in Settings → Keyboards to insert local dictations.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
            }

            Button(action: onDictate) {
                HStack(spacing: 10) {
                    Image(systemName: "mic.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Color(red: 1, green: 0.231, blue: 0.188))
                    Text("Speak with OpenRamble")
                        .font(.system(size: 16, weight: .semibold))
                }
                .padding(.horizontal, 26)
                .frame(height: 54)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .capsule)
            .accessibilityLabel("Speak with OpenRamble")

            Spacer(minLength: 2)

            utilityRow
        }
        .padding(.horizontal, 10)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private var topStrip: some View {
        HStack(spacing: 8) {
            if !state.snippets.isEmpty {
                Button {
                    state.stripMode = state.stripMode == .recent ? .snippets : .recent
                } label: {
                    Image(systemName: state.stripMode == .recent ? "text.quote" : "clock")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 32, height: 32)
                        .background(pillFill, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(state.stripMode == .recent ? "Show voice snippets" : "Show recent takes")
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if state.stripMode == .recent {
                        if state.recentTakes.isEmpty {
                            Text("Recent dictations appear here for one-tap paste")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                                .padding(.horizontal, 6)
                        } else {
                            ForEach(state.recentTakes) { take in
                                Button {
                                    onInsert(take.text)
                                } label: {
                                    Text(preview(take.text))
                                        .font(.system(.footnote, design: .serif))
                                        .lineLimit(1)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .background(pillFill, in: Capsule(style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    } else {
                        ForEach(state.snippets) { snippet in
                            Button {
                                onInsert(snippet.expansion)
                            } label: {
                                Text(snippet.trigger)
                                    .font(.footnote.weight(.medium))
                                    .lineLimit(1)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(pillFill, in: Capsule(style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 2)
            }
        }
    }

    private var utilityRow: some View {
        HStack(spacing: 8) {
            if state.showsGlobe {
                keyButton(systemImage: "globe", label: "Next keyboard", width: 46, action: onNextKeyboard)
            }
            if state.lastInsertedCount > 0 {
                Button(action: onUndo) {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 12)
                        .frame(height: 42)
                        .background(keyFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            Button(action: onSpace) {
                Text("space")
                    .font(.subheadline)
                    .frame(maxWidth: .infinity)
                    .frame(height: 42)
                    .background(keyFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)

            keyButton(systemImage: "return", label: "Return", width: 54, action: onReturn)

            Button(action: onBackspaceTap) {
                Image(systemName: "delete.left")
                    .font(.system(size: 16, weight: .medium))
                    .frame(width: 48, height: 42)
                    .background(keyFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
            .onLongPressGesture(minimumDuration: 0.35, pressing: { pressing in
                onBackspacePressChanged(pressing)
            }, perform: {})
            .accessibilityLabel("Delete")
        }
    }

    private func keyButton(systemImage: String, label: String, width: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 16, weight: .medium))
                .frame(width: width, height: 42)
                .background(keyFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var pillFill: Color {
        colorScheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.065)
    }

    private var keyFill: Color {
        colorScheme == .dark ? Color.white.opacity(0.14) : Color.white.opacity(0.88)
    }

    private func preview(_ text: String) -> String {
        let single = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard single.count > 34 else { return single }
        return String(single.prefix(33)) + "…"
    }
}
