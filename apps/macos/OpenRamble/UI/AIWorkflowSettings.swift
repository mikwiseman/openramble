import AppKit
import DictationCore
import SwiftUI

/// Zero-terminal setup for connecting OpenRamble to Antigravity, Claude, and
/// Codex.
struct AIWorkflowSettings: View {
    @State private var snapshot: AIWorkflowBridge.BridgeSnapshot
    @State private var isWorking = false
    @State private var promptCopied = false
    @State private var errorMessage: String?
    private let refreshOnAppear: Bool

    init(
        snapshot: AIWorkflowBridge.BridgeSnapshot = AIWorkflowBridge.inspect(),
        refreshOnAppear: Bool = true
    ) {
        _snapshot = State(initialValue: snapshot)
        self.refreshOnAppear = refreshOnAppear
    }

    var body: some View {
        BlockSection(
            L10n.tr("AI apps"),
            footer: L10n.tr("Connecting adds a plugin on this Mac. Your AI app can then search your dictations and recordings, learn your names, and publish the recordings you choose. Ramble itself still sends nothing.")
                + "\n" + L10n.tr("For example: “Make a page from my latest recording and give me a private link.”")
        ) {
            SetupRow(
                glyph: snapshot.isConnected ? .pasted : .silent,
                title: snapshot.isConnected
                    ? snapshot.connectedApps.map(\.displayName).joined(separator: ", ")
                    : L10n.tr("Connect Antigravity, Claude, and Codex"),
                detail: snapshot.isConnected
                    ? L10n.tr("Connected")
                    : L10n.tr("Installs the Ramble plugin and command-line tool in one click, with no terminal commands."),
                symbol: "sparkles",
                action: {
                    Button {
                        connectAll()
                    } label: {
                        if isWorking {
                            WritingSign()
                        } else {
                            LabelText(snapshot.isConnected ? L10n.tr("Reconnect") : L10n.tr("Connect"))
                        }
                    }
                    // An optional link-up, never the screen's one main action.
                    .buttonStyle(SoftButtonStyle())
                    .disabled(isWorking)
                    // At work the button is only three dots.
                    .accessibilityLabel(snapshot.isConnected ? L10n.tr("Reconnect") : L10n.tr("Connect"))
                },
                below: { EmptyView() }
            )

            // What a connected app can do for the dictionary, and the words to ask it with.
            if snapshot.isConnected {
                BlockDivider(inset: BlockDivider.words)
                BlockRow(
                    title: L10n.tr("Personalize automatically with AI"),
                    detail: L10n.tr("Copy a prompt to paste into your AI app so it personalizes your Mac and iPhone dictionary."),
                    symbol: "wand.and.stars"
                ) {
                    copyPromptButton
                }
            }

            // Turned on by an earlier version, it keeps publishing after every
            // recording, so it stays in sight until it is off.
            if snapshot.autoPublishEnabled {
                BlockDivider(inset: BlockDivider.words)
                BlockRow(title: L10n.tr("Auto-publish finished recordings"), symbol: "paperplane") {
                    Button(L10n.tr("Turn off"), action: turnOffAutoPublish)
                        .buttonStyle(SoftButtonStyle())
                        .disabled(isWorking)
                        .accessibilityLabel(
                            "\(L10n.tr("Turn off")): \(L10n.tr("Auto-publish finished recordings"))"
                        )
                }
            }

            if let errorMessage {
                BlockDivider(inset: BlockDivider.words)
                ProblemRow(errorMessage)
            }
        }
        .onAppear {
            if refreshOnAppear {
                snapshot = AIWorkflowBridge.inspect()
            }
        }
        .onChange(of: errorMessage) { _, problem in
            if let problem { AccessibilityNotification.Announcement(problem).post() }
        }
    }

    private var copyPromptButton: some View {
        Button {
            if (try? HostOnlyPasteboard().copyHostOnly(AIWorkflowBridge.personalizePrompt)) != nil {
                promptCopied = true
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    promptCopied = false
                }
            }
        } label: {
            ToolLabel(
                promptCopied ? L10n.tr("Prompt copied") : L10n.tr("Copy prompt"),
                symbol: "doc.on.doc",
                done: promptCopied
            )
        }
        .buttonStyle(SoftButtonStyle())
    }

    private func connectAll() {
        isWorking = true
        errorMessage = nil
        Task.detached(priority: .userInitiated) {
            do {
                let updated = try AIWorkflowBridge.connectAll()
                await MainActor.run {
                    snapshot = updated
                    isWorking = false
                }
            } catch {
                await MainActor.run {
                    isWorking = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func turnOffAutoPublish() {
        isWorking = true
        errorMessage = nil
        Task.detached(priority: .userInitiated) {
            do {
                let updated = try AIWorkflowBridge.turnOffAutoPublish()
                await MainActor.run {
                    snapshot = updated
                    isWorking = false
                }
            } catch {
                await MainActor.run {
                    snapshot = AIWorkflowBridge.inspect()
                    isWorking = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}

/// Compact one-click AI connection bar embedded inside the onboarding Feature Guide
/// so non-technical users can connect Antigravity, Claude, and Codex right during setup.
struct AIQuickConnectRow: View {
    @State private var snapshot: AIWorkflowBridge.BridgeSnapshot
    @State private var isWorking = false
    @State private var promptCopied = false
    @State private var errorMessage: String?
    private let refreshOnAppear: Bool

    init(
        snapshot: AIWorkflowBridge.BridgeSnapshot = AIWorkflowBridge.inspect(),
        refreshOnAppear: Bool = true
    ) {
        _snapshot = State(initialValue: snapshot)
        self.refreshOnAppear = refreshOnAppear
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            WordFlowLayout(horizontalSpacing: 10, verticalSpacing: 8) {
                if snapshot.isConnected {
                    ToolLabel(snapshot.connectedApps.map(\.displayName).joined(separator: ", "), done: true)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .frame(minHeight: Bauspiel.Size.target)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(
                            L10n.tr("Connected") + ": " + snapshot.connectedApps.map(\.displayName).joined(separator: ", ")
                        )
                    Button {
                        if (try? HostOnlyPasteboard().copyHostOnly(AIWorkflowBridge.personalizePrompt)) != nil {
                            promptCopied = true
                            Task {
                                try? await Task.sleep(for: .seconds(2))
                                promptCopied = false
                            }
                        }
                    } label: {
                        ToolLabel(
                            promptCopied ? L10n.tr("Prompt copied") : L10n.tr("Copy prompt"),
                            symbol: "doc.on.doc",
                            done: promptCopied
                        )
                    }
                    .buttonStyle(SoftButtonStyle())
                } else {
                    Button(action: connect) {
                        if isWorking {
                            WritingSign()
                        } else {
                            LabelText(L10n.tr("Connect"))
                        }
                    }
                    .buttonStyle(InkButtonStyle())
                    .disabled(isWorking)
                    .accessibilityLabel(L10n.tr("Connect"))
                }
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.small)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, 4)
        .onAppear {
            if refreshOnAppear {
                snapshot = AIWorkflowBridge.inspect()
            }
        }
        .onChange(of: errorMessage) { _, problem in
            if let problem { AccessibilityNotification.Announcement(problem).post() }
        }
    }

    private func connect() {
        isWorking = true
        errorMessage = nil
        Task.detached(priority: .userInitiated) {
            do {
                let updated = try AIWorkflowBridge.connectAll()
                await MainActor.run {
                    snapshot = updated
                    isWorking = false
                }
            } catch {
                await MainActor.run {
                    isWorking = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}
