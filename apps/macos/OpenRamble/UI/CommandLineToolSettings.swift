import SwiftUI

struct CommandLineToolSettings: View {
    @State private var link: URL?
    @State private var failure: String?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        BlockSection(
            L10n.tr("Command line"),
            footer: L10n.tr("Transcribe audio files using the installed model. Move OpenRamble to Applications before installing the command-line tool. Creates a link in ~/.local/bin; does not change your shell settings.")
        ) {
            BlockRow(
                title: link == nil ? L10n.tr("Install command-line tool") : L10n.tr("Reinstall command-line tool"),
                detail: link.map { L10n.tr("Installed at %@", String(describing: $0.path)) },
                symbol: "terminal"
            ) {
                Button(link == nil ? L10n.tr("Install command-line tool") : L10n.tr("Reinstall command-line tool")) {
                    do {
                        link = try CommandLineToolInstaller.install()
                        failure = nil
                    } catch {
                        failure = error.localizedDescription
                    }
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
            }

            if link != nil {
                BlockDivider(inset: 54)
                BlockCell {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.tr("Run: openramble audio.m4a"))
                            .font(.system(size: 11.5, design: .monospaced))
                            .textSelection(.enabled)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                SurfacePalette.recessed(for: colorScheme),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )

                        Text(L10n.tr("If your terminal says 'command not found', add this line to your shell startup file, such as ~/.zshrc, then open a new terminal:"))
                            .font(.detail)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        Text("export PATH=\"$HOME/.local/bin:$PATH\"")
                            .font(.system(size: 11.5, design: .monospaced))
                            .textSelection(.enabled)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                SurfacePalette.recessed(for: colorScheme),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                    }
                }
            }

            if let failure {
                BlockDivider(inset: 16)
                BlockCell {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        StateGlyphView(glyph: .attention, size: 12)
                            .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1.5 }
                        Text(failure)
                            .font(.detail)
                            .foregroundStyle(StatusColorRole.attention.color)
                            .textSelection(.enabled)
                    }
                }
            }
        }
        .onAppear { link = CommandLineToolInstaller.installedLink() }
    }
}
