import AppKit
import DictationCore
import SwiftUI

/// Zero-terminal setup for connecting OpenRamble to Antigravity, Claude, and
/// Codex, plus one-toggle automatic publishing of finished recordings.
struct AIWorkflowSettings: View {
    @State private var snapshot: AIWorkflowBridge.BridgeSnapshot
    @State private var isWorking = false
    @State private var isTestingPublish = false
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
            L10n.tr("AI apps & auto-publish"),
            footer: L10n.tr("OpenRamble itself stays offline with no cloud account. Connecting installs local plugin files on this Mac so your AI app can learn your names, sync them to iPhone via QR, and publish finished recordings.")
        ) {
            // Row 1: One-click connect for Antigravity, Claude, and Codex
            BlockCell {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .center, spacing: 12) {
                        RowIconBadge(symbol: "sparkles", tint: .secondary)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(L10n.tr("Connect Antigravity, Claude, and Codex"))
                                .font(.system(size: 13.5, weight: .semibold))
                            Text(connectionSubtitle)
                                .font(.detail)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Spacer(minLength: 10)

                        Button {
                            connectAll()
                        } label: {
                            if isWorking {
                                ProgressView().controlSize(.small)
                            } else {
                                Text(snapshot.isConnected ? L10n.tr("Reconnect") : L10n.tr("Set Up Automatically"))
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                        .disabled(isWorking)
                    }

                    HStack(spacing: 6) {
                        ForEach(AIWorkflowBridge.DetectedAIApp.allCases) { app in
                            let connected = snapshot.connectedApps.contains(app)
                            let detected = snapshot.detectedApps.contains(app)
                            HStack(spacing: 4) {
                                Image(systemName: connected ? "checkmark.circle.fill" : (detected ? "circle.dotted" : "circle"))
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(connected ? StatusColorRole.success.color : .secondary)
                                Text(app.displayName)
                                    .font(.small.weight(.medium))
                                    .foregroundStyle(connected ? .primary : .secondary)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(
                                connected
                                    ? StatusColorRole.success.color.opacity(colorScheme == .dark ? 0.16 : 0.10)
                                    : SurfacePalette.recessed(for: colorScheme),
                                in: Capsule(style: .continuous)
                            )
                        }

                        Spacer(minLength: 6)

                        Button {
                            if (try? HostOnlyPasteboard().copyHostOnly(AIWorkflowBridge.personalizePrompt)) != nil {
                                promptCopied = true
                                Task {
                                    try? await Task.sleep(for: .seconds(2))
                                    promptCopied = false
                                }
                            }
                        } label: {
                            Label(
                                promptCopied ? L10n.tr("Prompt copied") : L10n.tr("Copy Personalize Prompt"),
                                systemImage: promptCopied ? "checkmark" : "doc.on.doc"
                            )
                            .font(.small.weight(.medium))
                            .fixedSize(horizontal: true, vertical: false)
                        }
                        .buttonStyle(TactilePillButtonStyle(horizontalPadding: 9, height: 24))
                        .foregroundStyle(.secondary)
                        .help(L10n.tr("Copy a prompt to paste into your AI app so it personalizes your Mac and iPhone dictionary"))
                    }
                    .padding(.leading, 40)
                }
            }

            BlockDivider(inset: 54)

            // Row 2: One-toggle automatic post-meeting publishing
            BlockRow(
                title: L10n.tr("Auto-publish finished recordings"),
                detail: L10n.tr("Runs automatically after each recording finishes and notifies you with a clickable link."),
                symbol: "paperplane"
            ) {
                Toggle("", isOn: Binding(
                    get: { snapshot.autoPublishEnabled },
                    set: { enabled in
                        updateAutoPublish(enabled: enabled, target: snapshot.target, openLink: snapshot.openLinkAutomatically)
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .disabled(isWorking)
                .accessibilityLabel(L10n.tr("Auto-publish finished recordings"))
            }

            if snapshot.autoPublishEnabled {
                BlockDivider(inset: 54)

                BlockRow(
                    title: L10n.tr("Publish destination"),
                    detail: L10n.tr("Falls back to a local offline HTML page automatically when this Mac is offline."),
                    symbol: "arrow.up.right.square"
                ) {
                    Picker("", selection: Binding(
                        get: { snapshot.target },
                        set: { target in
                            updateAutoPublish(enabled: true, target: target, openLink: snapshot.openLinkAutomatically)
                        }
                    )) {
                        ForEach(AIWorkflowBridge.AutoPublishTarget.allCases) { target in
                            Text(target.title).tag(target)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 190)
                    .disabled(isWorking)
                    .accessibilityLabel(L10n.tr("Publish destination"))
                }

                BlockDivider(inset: 54)

                BlockRow(
                    title: L10n.tr("Open link automatically"),
                    detail: L10n.tr("Opens the finished meeting page as soon as publishing completes."),
                    symbol: "safari"
                ) {
                    Toggle("", isOn: Binding(
                        get: { snapshot.openLinkAutomatically },
                        set: { open in
                            updateAutoPublish(enabled: true, target: snapshot.target, openLink: open)
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .disabled(isWorking)
                    .accessibilityLabel(L10n.tr("Open link automatically"))
                }

                BlockDivider(inset: 54)

                BlockCell {
                    HStack(spacing: 10) {
                        Button {
                            testPublishLatest()
                        } label: {
                            if isTestingPublish {
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.small)
                                    Text(L10n.tr("Publishing latest…"))
                                }
                            } else {
                                Label(L10n.tr("Test on Latest Recording"), systemImage: "play.circle")
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                        .disabled(isWorking || isTestingPublish)

                        if let rawURL = snapshot.lastPublishedURL, let url = URL(string: rawURL) {
                            Button {
                                NSWorkspace.shared.open(url)
                            } label: {
                                Label(L10n.tr("Open Last Link"), systemImage: "arrow.up.forward.app")
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .buttonStyle(TactilePillButtonStyle(horizontalPadding: 10, height: 24))
                            .foregroundStyle(.secondary)
                        }

                        Spacer()
                    }
                    .padding(.leading, 40)
                }
            }

            if let statusMessage {
                BlockDivider(inset: 54)
                BlockCell {
                    Text(statusMessage)
                        .font(.detail)
                        .foregroundStyle(StatusColorRole.success.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 40)
                }
            }

            if let errorMessage {
                BlockDivider(inset: 54)
                BlockCell {
                    Text(errorMessage)
                        .font(.detail)
                        .foregroundStyle(StatusColorRole.attention.color)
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

    private var connectionSubtitle: String {
        if snapshot.isConnected {
            let names = snapshot.connectedApps.map(\.displayName).joined(separator: ", ")
            return L10n.tr("Connected to %@. No terminal required.", names)
        }
        return L10n.tr("Installs the OpenRamble plugin and command-line tool in one click, with no terminal commands.")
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

    private func updateAutoPublish(enabled: Bool, target: AIWorkflowBridge.AutoPublishTarget, openLink: Bool) {
        isWorking = true
        errorMessage = nil
        statusMessage = nil
        Task.detached(priority: .userInitiated) {
            do {
                let updated = try AIWorkflowBridge.setAutoPublish(enabled: enabled, target: target, openLink: openLink)
                await MainActor.run {
                    snapshot = updated
                    isWorking = false
                    statusMessage = enabled
                        ? L10n.tr("Auto-publish enabled (%@). Existing recordings were skipped.", target.title)
                        : L10n.tr("Auto-publish turned off.")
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

    private func testPublishLatest() {
        isTestingPublish = true
        errorMessage = nil
        statusMessage = nil
        let target = snapshot.target
        Task.detached(priority: .userInitiated) {
            do {
                let outcome = try AIWorkflowBridge.publishLatestNow(target: target)
                let updated = AIWorkflowBridge.inspect()
                await MainActor.run {
                    snapshot = updated
                    isTestingPublish = false
                    statusMessage = outcome.usedFallback
                        ? L10n.tr("Saved offline HTML fallback (check your AI app sign-in or connection): %@", outcome.url)
                        : L10n.tr("Published latest recording: %@", outcome.url)
                }
            } catch {
                await MainActor.run {
                    isTestingPublish = false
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
                        ProgressView().controlSize(.small)
                    } else {
                        Label(
                            snapshot.isConnected ? L10n.tr("Connected to AI apps") : L10n.tr("Set Up Automatically"),
                            systemImage: snapshot.isConnected ? "checkmark.circle.fill" : "sparkles"
                        )
                        .font(.detail.weight(.medium))
                        .fixedSize(horizontal: true, vertical: false)
                    }
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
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
                        Label(
                            promptCopied ? L10n.tr("Prompt copied") : L10n.tr("Copy Personalize Prompt"),
                            systemImage: promptCopied ? "checkmark" : "doc.on.doc"
                        )
                        .font(.small.weight(.medium))
                        .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(TactilePillButtonStyle(horizontalPadding: 9, height: 24))
                    .foregroundStyle(.secondary)

                    Text(snapshot.connectedApps.map(\.displayName).joined(separator: " · "))
                        .font(.small)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.small)
                    .foregroundStyle(StatusColorRole.attention.color)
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
