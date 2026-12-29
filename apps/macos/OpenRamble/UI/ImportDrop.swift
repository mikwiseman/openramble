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

/// Shown over the window while a file is held above it: what happens when it is let go.
struct ImportDropOverlay: View {
    @State private var isHere = false
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        ZStack {
            // The page is still there, only quieter.
            Bauspiel.Palette.sheet.opacity(0.6)
            VStack(spacing: 6) {
                Image(systemName: "arrow.down.doc")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .padding(.bottom, 8)
                Text(L10n.tr("Drop to transcribe")).written(WindowType.title)
                Text(L10n.mac("The file is copied into Ramble. Nothing leaves this Mac."))
                    .written(WindowType.text, Bauspiel.Palette.secondary)
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 400)
            .padding(.horizontal, 36)
            .padding(.vertical, 32)
            .floats(in: .rect(cornerRadius: 28, style: .continuous))
            .scaleEffect(isHere || still ? 1 : 0.97)
            .padding(24)
        }
        .opacity(isHere ? 1 : 0)
        .onAppear { withAnimation(Bauspiel.Motion.quick) { isHere = true } }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
