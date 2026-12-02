import SwiftUI

/// Calm, one-time launch card shown when a newer OpenRamble Voice model is ready to download.
/// Dictation continues using the current model while the update downloads in the background.
struct VoiceUpgradeView: View {
    static let windowID = "voice-upgrade"

    @ObservedObject var state: AppState
    var onUpdate: () -> Void = {}
    var onLater: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 12) {
                BrandMarkGlyph(size: 24)
                    .foregroundStyle(.primary)
                    .frame(width: 46, height: 46)
                    .groupedCardSurface(cornerRadius: 13)
                    .accessibilityHidden(true)

                Text(L10n.tr("%@ is ready", state.availableUpgradeName))
                    .displayHeading(25)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)

                Text(
                    L10n.tr(
                        "Downloads %@ MB in the background while your current model keeps working. Switches automatically when verified, then removes the old copy.",
                        String(describing: max(1, state.remainingDownloadMegabytes))
                    )
                )
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 12) {
                bulletRow(
                    symbol: "ear",
                    text: L10n.tr("Cleaner noisy pauses")
                )
                bulletRow(
                    symbol: "character.bubble",
                    text: L10n.tr("Stronger Russian")
                )
                bulletRow(
                    symbol: "doc.text.magnifyingglass",
                    text: L10n.tr("Smoother mixed files")
                )
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .groupedCardSurface()

            HStack {
                Button(L10n.tr("Later")) {
                    state.dismissVoiceUpgradeOffer()
                    onLater()
                    dismiss()
                }
                .buttonStyle(QuietButtonStyle())
                .keyboardShortcut(.cancelAction)

                Spacer(minLength: 16)

                Button(L10n.tr("Update Voice")) {
                    state.startVoiceUpgradeFromOffer()
                    onUpdate()
                    dismiss()
                }
                .prominentActionButtonStyle()
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        .background(SurfacePalette.canvas(for: colorScheme))
        .onChange(of: state.isVoiceUpgradeOfferPresented) { _, presented in
            if !presented { dismiss() }
        }
        .onDisappear {
            state.dismissVoiceUpgradeOffer()
        }
    }

    private func bulletRow(symbol: String, text: String) -> some View {
        HStack(spacing: 10) {
            RowIconBadge(symbol: symbol, tint: .primary)
            Text(text)
                .font(.callout.weight(.medium))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
