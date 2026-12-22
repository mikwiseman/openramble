import SwiftUI

struct CommandLineToolSettings: View {
    @State private var link: URL?
    @State private var failure: String?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        BlockSection(
            L10n.tr("Command line"),
            footer: L10n.tr("Transcribe audio files using the installed speech model. Move Ramble to Applications before installing the command-line tool. Creates a link in ~/.local/bin; does not change your shell settings.")
        ) {
            BlockRow(
                title: L10n.tr("Command-line tool"),
                detail: link.map { L10n.tr("Installed at %@", String(describing: $0.path)) },
                symbol: "terminal"
            ) {
                Button(link == nil ? L10n.tr("Install") : L10n.tr("Reinstall")) {
                    do {
                        link = try CommandLineToolInstaller.install()
                        failure = nil
                    } catch {
                        failure = error.localizedDescription
                    }
                }
                .buttonStyle(SoftButtonStyle())
            }

            if link != nil {
                BlockDivider(inset: 54)
                BlockCell {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(verbatim: """
openramble last --json
openramble search "release notes"
openramble listen
openramble audio.m4a
""")
                            .font(.system(size: 11.5, design: .monospaced))
                            .textSelection(.enabled)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                SurfacePalette.recessed(for: colorScheme),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )

                        Text(L10n.tr("The command and the plugin’s MCP server (openramble-mcp) run only on this Mac and open no network ports."))
                            .font(.detail)
                            .foregroundStyle(Bauspiel.Palette.grey)
                            .fixedSize(horizontal: false, vertical: true)

                        Text(L10n.tr("If your terminal says 'command not found', add this line to your shell startup file, such as ~/.zshrc, then open a new terminal:"))
                            .font(.detail)
                            .foregroundStyle(Bauspiel.Palette.grey)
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
                        StateGlyphView(glyph: .attention, size: 16)
                            .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
                        Text(failure)
                            .font(.detail)
                            .foregroundStyle(Bauspiel.Palette.ink)
                            .textSelection(.enabled)
                    }
                }
            }
        }
        .onAppear { link = CommandLineToolInstaller.installedLink() }
    }
}
