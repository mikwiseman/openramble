import SwiftUI

/// The model row shared between Onboarding and Settings.
///
/// Everything visible comes from `ModelStatus`; this view only composes it
/// into the unified `SetupRow` grammar with crisp status pills and capsule buttons.
struct ModelStatusView: View {
    let status: ModelStatus
    var symbol: String = "waveform.circle"
    let install: () -> Void
    let cancel: () -> Void
    let delete: () -> Void
    var openKeyboardSettings: () -> Void = {}
    var announcer: any AccessibilityAnnouncing = SystemAccessibilityAnnouncer()

    @State private var announced: String?

    var body: some View {
        SetupRow(
            glyph: glyph,
            title: status.title,
            detail: status.detail,
            symbol: symbol,
            action: {
                HStack(spacing: 8) {
                    if let badge = status.badge, status.actions.isEmpty || status.actions.first == .delete {
                        StatusPill(title: badge.title, role: pillRole(for: badge.role))
                            .accessibilityHidden(true)
                    } else if status.tone == .success && (status.actions.isEmpty || status.actions.first == .delete) {
                        StatusPill(title: L10n.tr("Ready"), role: .success)
                            .accessibilityHidden(true)
                    }
                    if let first = status.actions.first {
                        button(for: first)
                    }
                }
            },
            below: {
                if let progress = status.progress {
                    HStack(spacing: 10) {
                        ProgressView(value: progress)
                            .tint(StatusColorRole.processing.color)
                            .accessibilityLabel(status.title)
                            .accessibilityValue(status.progressLabel ?? "")
                        if let label = status.progressLabel {
                            Text(label)
                                .font(.small.weight(.medium))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .fixedSize()
                                .accessibilityHidden(true)
                        }
                    }
                    .padding(.top, 8)
                }
                if status.actions.count > 1 {
                    HStack(spacing: 8) {
                        ForEach(status.actions.dropFirst(), id: \.self) { action in
                            button(for: action)
                        }
                    }
                    .controlSize(.small)
                    .padding(.top, 8)
                }
                if let supplement = status.supplement {
                    supplementView(supplement)
                        .padding(.top, 10)
                }
            }
        )
        .onChange(of: status.announcement, initial: true) { _, announcement in
            guard announced != announcement else { return }
            announced = announcement
            announcer.announce(announcement, urgent: status.tone == .failure)
        }
    }

    private var glyph: StateGlyph {
        switch status.tone {
        case .success: return .pasted
        case .failure: return .attention
        case .neutral: return status.progress == nil ? .silent : .working
        }
    }

    private func pillRole(for role: ModelStatus.BadgeRole) -> StatusColorRole {
        switch role {
        case .active: return .success
        case .previous: return .attention
        }
    }

    @ViewBuilder
    private func supplementView(_ supplement: ModelStatus.Supplement) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            BlockDivider()
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(supplement.title)
                        .font(.small.weight(.medium))
                    if let detail = supplement.detail {
                        Text(detail)
                            .font(.small)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                if let actionTitle = supplement.actionTitle, let actionRole = supplement.actionRole {
                    switch actionRole {
                    case .install:
                        Button(actionTitle, action: install)
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .controlSize(.small)
                    case .cancel:
                        Button(actionTitle, role: .cancel, action: cancel)
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .controlSize(.small)
                    }
                }
            }
            .padding(.top, 2)
            if let progress = supplement.progress {
                HStack(spacing: 10) {
                    ProgressView(value: progress)
                        .tint(StatusColorRole.processing.color)
                    if let label = supplement.progressLabel {
                        Text(label)
                            .font(.small.weight(.medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func button(for action: ModelStatus.Action) -> some View {
        switch action {
        case .install where status.isAddition:
            Button(status.title(for: action), action: install)
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .accessibilityHint(status.hint(for: action))
        case .upgrade:
            Button(status.title(for: action), action: install)
                .prominentActionButtonStyle()
                .accessibilityHint(status.hint(for: action))
        case .install, .retry, .repair:
            Button(status.title(for: action), action: install)
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .accessibilityHint(status.hint(for: action))
        case .cancel:
            Button(status.title(for: action), role: .cancel, action: cancel)
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .accessibilityHint(status.hint(for: action))
        case .delete:
            Button(status.title(for: action), role: .destructive, action: delete)
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .accessibilityHint(status.hint(for: action))
        case .keyboardSettings:
            Button(status.title(for: action), action: openKeyboardSettings)
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .accessibilityHint(status.hint(for: action))
        }
    }
}
