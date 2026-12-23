import DictationCore
import SwiftUI

/// The one question an import can have, as data.
enum ImportLanguageQuestion {
    static func title(for files: [URL]) -> String {
        guard files.count == 1, let file = files.first else {
            return L10n.tr("What language are these %@ files in?", String(describing: files.count))
        }
        return L10n.tr("What language is “%@” in?", file.deletingPathExtension().lastPathComponent)
    }

    static func answers(suggested: RecordingImportLanguage) -> [RecordingImportLanguage] {
        suggested == .hebrew ? [.hebrew, .automatic] : [.automatic, .hebrew]
    }

    static func label(for language: RecordingImportLanguage) -> String {
        switch language {
        case .hebrew: return L10n.tr("Hebrew")
        case .automatic: return L10n.tr("Another language")
        }
    }
}

/// Shown over the window while a file is held above it.
struct ImportDropOverlay: View {
    var body: some View {
        ZStack {
            Rectangle().fill(Bauspiel.Palette.page.opacity(0.88))
            VStack(spacing: 12) {
                ToolIcon(symbol: "folder", size: 20)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .frame(width: 48, height: 48)
                    .background(Bauspiel.Palette.page, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.large, style: .continuous))
                LabelText(L10n.tr("Drop to transcribe"), role: Bauspiel.Typography.display)
                    .foregroundStyle(Bauspiel.Palette.ink)
                Text(L10n.mac("The file is copied into your history. Nothing leaves this Mac."))
                    .bauspiel(Bauspiel.Typography.body)
                    .foregroundStyle(Bauspiel.Palette.grey)
            }
            .padding(.horizontal, 40)
            .padding(.vertical, 32)
            .contentBlock(padding: 0)
            .overlay {
                RoundedRectangle(cornerRadius: Bauspiel.Radius.pane, style: .continuous)
                    .strokeBorder(
                        Bauspiel.Palette.ink,
                        style: StrokeStyle(lineWidth: Bauspiel.Line.field, dash: [6, 4])
                    )
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
