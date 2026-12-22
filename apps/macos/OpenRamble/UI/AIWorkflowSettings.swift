import AppKit
import DictationCore
import SwiftUI

/// Zero-terminal setup for connecting OpenRamble to Antigravity, Claude, and
/// Codex.
struct AIWorkflowSettings: View {
    @State private var snapshot: AIWorkflowBridge.BridgeSnapshot
    @State private var isWorking = false
    @State private var promptCopied = false
    @State private var statusMessage: String?
    @State private var errorMessage: String?
    @Environment(\.colorScheme) private var colorScheme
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
            BlockCell {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .center, spacing: 12) {
                        RowIconBadge(symbol: "sparkles")

                        VStack(alignment: .leading, spacing: 3) {
                            Text(L10n.tr("Connect Antigravity, Claude, and Codex"))
                                .bauspiel(Bauspiel.Typography.label, weight: .semibold)
                            Text(connectionSubtitle)
                                .font(.detail)
                                .foregroundStyle(Bauspiel.Palette.grey)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Spacer(minLength: 10)

                        Button {
                            connectAll()
                        } label: {
                            if isWorking {
                                WritingSign()
                            } else {
                                Text(snapshot.isConnected ? L10n.tr("Reconnect") : L10n.tr("Connect"))
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                        }
                        // An optional link-up, never the screen's one main action.
                        .buttonStyle(SoftButtonStyle())
                        .disabled(isWorking)
                    }

                    // The button's words are long in some languages: it goes
                    // under the apps when it does not fit beside them.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) {
                            appChips
                            Spacer(minLength: 6)
                            copyPromptButton
                        }
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 6) { appChips }
                            copyPromptButton
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.leading, 40)
                }
            }

            // Turned on by an earlier version, it keeps publishing after every
            // recording, so it stays in sight until it is off.
            if snapshot.autoPublishEnabled {
                BlockDivider(inset: 54)
                BlockRow(title: L10n.tr("Auto-publish finished recordings"), symbol: "paperplane") {
                    Button(L10n.tr("Turn off"), action: turnOffAutoPublish)
                        .buttonStyle(SoftButtonStyle())
                        .disabled(isWorking)
                        .accessibilityLabel(
                            "\(L10n.tr("Turn off")): \(L10n.tr("Auto-publish finished recordings"))"
                        )
                }
            }

            if let statusMessage {
                BlockDivider(inset: 54)
                BlockCell {
                    Text(statusMessage)
                        .font(.detail)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 40)
                }
            }

            if let errorMessage {
                BlockDivider(inset: 54)
                BlockCell {
                    Text(errorMessage)
                        .font(.detail)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 40)
                }
            }
        }
        .onAppear {
            if refreshOnAppear {
                snapshot = AIWorkflowBridge.inspect()
            }
        }
    }

    private var appChips: some View {
        ForEach(AIWorkflowBridge.DetectedAIApp.allCases) { app in
            let connected = snapshot.connectedApps.contains(app)
            let detected = snapshot.detectedApps.contains(app)
            HStack(spacing: 4) {
                if connected {
                    SignView(sign: .done, size: 12)
                }
                Text(app.displayName)
                    .font(.small.weight(.medium))
                    .foregroundStyle(connected || detected ? Bauspiel.Palette.ink : Bauspiel.Palette.grey)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(
                Bauspiel.Palette.page,
                in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous)
            )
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
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(SoftButtonStyle())
        .help(L10n.tr("Copy a prompt to paste into your AI app so it personalizes your Mac and iPhone dictionary"))
    }

    private var connectionSubtitle: String {
        if snapshot.isConnected {
            let names = snapshot.connectedApps.map(\.displayName).joined(separator: ", ")
            return L10n.tr("Connected to %@. No terminal required.", names)
        }
        return L10n.tr("Installs the Ramble plugin and command-line tool in one click, with no terminal commands.")
    }

    private func connectAll() {
        isWorking = true
        errorMessage = nil
        statusMessage = nil
        Task.detached(priority: .userInitiated) {
            do {
                let updated = try AIWorkflowBridge.connectAll()
                await MainActor.run {
                    snapshot = updated
                    isWorking = false
                    statusMessage = L10n.tr("Connected. Paste the personalize prompt into your AI app to sync names to Mac and iPhone.")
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
        statusMessage = nil
        Task.detached(priority: .userInitiated) {
            do {
                let updated = try AIWorkflowBridge.turnOffAutoPublish()
                await MainActor.run {
                    snapshot = updated
                    isWorking = false
                    statusMessage = L10n.tr("Auto-publish turned off.")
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
            HStack(spacing: 10) {
                Button {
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
                } label: {
                    if isWorking {
                        WritingSign()
                    } else {
                        ToolLabel(
                            snapshot.isConnected ? L10n.tr("Connected to AI apps") : L10n.tr("Set Up Automatically"),
                            symbol: snapshot.isConnected ? nil : "sparkles",
                            done: snapshot.isConnected
                        )
                        .fixedSize(horizontal: true, vertical: false)
                    }
                }
                .buttonStyle(InkButtonStyle())
                .disabled(isWorking)

                if snapshot.isConnected {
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
                            promptCopied ? L10n.tr("Prompt copied") : L10n.tr("Copy Personalize Prompt"),
                            symbol: "doc.on.doc",
                            done: promptCopied
                        )
                        .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(SoftButtonStyle())

                    Text(snapshot.connectedApps.map(\.displayName).joined(separator: " · "))
                        .font(.small)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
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
    }
}
