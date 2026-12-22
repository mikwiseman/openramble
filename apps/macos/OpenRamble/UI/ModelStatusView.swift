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
                    // The leading sign already says done: the pill is a word.
                    if let badge = status.badge, status.actions.isEmpty || status.actions.first == .delete {
                        StatusPill(title: badge.title)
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
                        BlockProgress(fraction: progress)
                        if let label = status.progressLabel {
                            Text(label)
                                .font(.small.weight(.medium))
                                .monospacedDigit()
                                .foregroundStyle(Bauspiel.Palette.grey)
                                .fixedSize()
                                .accessibilityHidden(true)
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(status.title)
                    .accessibilityValue(status.progressLabel ?? "")
                    .padding(.top, 8)
                }
                if status.actions.count > 1 {
                    HStack(spacing: 8) {
                        ForEach(status.actions.dropFirst(), id: \.self) { action in
                            button(for: action)
                        }
                    }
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

    @ViewBuilder
    private func supplementView(_ supplement: ModelStatus.Supplement) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            BlockDivider(inset: 0)
            RowLayout {
                VStack(alignment: .leading, spacing: 2) {
                    Text(supplement.title)
                        .font(.system(size: 13, weight: .medium))
                        .fixedSize(horizontal: false, vertical: true)
                    if let detail = supplement.detail {
                        Text(detail)
                            .font(.detail)
                            .foregroundStyle(Bauspiel.Palette.grey)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let actionTitle = supplement.actionTitle, let actionRole = supplement.actionRole {
                    switch actionRole {
                    case .install:
                        Button(action: install) { LabelText(actionTitle) }
                            .buttonStyle(SoftButtonStyle())
                    case .cancel:
                        Button(role: .cancel, action: cancel) { LabelText(actionTitle) }
                            .buttonStyle(SoftButtonStyle())
                    }
                }
            }
            .padding(.top, 2)
            if let progress = supplement.progress {
                HStack(spacing: 10) {
                    BlockProgress(fraction: progress)
                    if let label = supplement.progressLabel {
                        Text(label)
                            .font(.small.weight(.medium))
                            .monospacedDigit()
                            .foregroundStyle(Bauspiel.Palette.grey)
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
            Button(action: install) { LabelText(status.title(for: action)) }
                .buttonStyle(SoftButtonStyle())
                .accessibilityHint(status.hint(for: action))
        case .upgrade:
            Button(action: install) { LabelText(status.title(for: action)) }
                .prominentActionButtonStyle()
                .accessibilityHint(status.hint(for: action))
        case .install, .retry, .repair:
            Button(action: install) { LabelText(status.title(for: action)) }
                .buttonStyle(InkButtonStyle())
                .accessibilityHint(status.hint(for: action))
        case .cancel:
            Button(role: .cancel, action: cancel) { LabelText(status.title(for: action)) }
                .buttonStyle(SoftButtonStyle())
                .accessibilityHint(status.hint(for: action))
        case .delete:
            Button(role: .destructive, action: delete) { LabelText(status.title(for: action)) }
                .buttonStyle(QuietButtonStyle())
                .accessibilityLabel(status.isAddition ? status.title(for: action) : LabelCase.text(L10n.tr("Delete speech model…")))
                .accessibilityHint(status.hint(for: action))
        case .keyboardSettings:
            Button(action: openKeyboardSettings) { LabelText(status.title(for: action)) }
                .buttonStyle(SoftButtonStyle())
                .accessibilityHint(status.hint(for: action))
        }
    }
}
