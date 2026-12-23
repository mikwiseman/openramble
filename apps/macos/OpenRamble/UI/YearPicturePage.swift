import DictationCore
import SwiftUI
import UniformTypeIdentifiers

/// The small picture of a year beside the numbers it is made of.
struct YearPictureButton: View {
    /// As on Windows and Linux.
    private static let size = CGSize(width: 104, height: 130)

    let year: SpokenYear
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            YearPicture(days: year.days, words: year.words)
                .framed(radius: 8)
                .frame(width: Self.size.width, height: Self.size.height)
                .contentShape(.rect)
        }
        .buttonStyle(LiftedButtonStyle())
        .help(L10n.tr("Your year as a picture"))
        .accessibilityLabel(L10n.tr("Your year as a picture"))
    }

    /// Comes a little closer under the pointer.
    private struct LiftedButtonStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View { Lifted(configuration: configuration) }

        private struct Lifted: View {
            let configuration: Configuration
            @State private var isHovered = false
            @Environment(\.accessibilityReduceMotion) private var still

            var body: some View {
                configuration.label
                    .scaleEffect(still || configuration.isPressed || !isHovered ? 1 : 1.03)
                    .animation(.easeOut(duration: 0.15), value: isHovered)
                    .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
                    .onHover { isHovered = $0 }
            }
        }
    }
}

/// The picture of a year, large, in the place of the numbers. It is written
/// once, and can be kept as a file or dragged out of the window as one.
struct YearPicturePage: View {
    let year: SpokenYear
    let back: () -> Void
    let close: () -> Void

    @State private var isSaved = false
    @State private var problem: String?
    @Environment(\.self) private var environment

    /// All of the sheet stays on a small screen.
    private var height: Double { min(600, max(320, (NSScreen.main?.visibleFrame.height ?? 900) - 240)) }

    var body: some View {
        VStack(spacing: 20) {
            HStack(spacing: 12) {
                Button(action: back) { ToolIcon(symbol: "chevron.left") }
                    .buttonStyle(IconBlockButtonStyle())
                    // Escape goes back to the numbers first.
                    .keyboardShortcut(.cancelAction)
                    .help(L10n.tr("Back"))
                    .accessibilityLabel(L10n.tr("Back"))
                Text(L10n.tr("Your year as a picture"))
                    .bauspiel(Bauspiel.Typography.heading)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button(action: close) { ToolIcon(symbol: "xmark") }
                    .buttonStyle(IconBlockButtonStyle())
                    .accessibilityLabel(L10n.tr("Close"))
            }

            YearPicture(days: year.days, words: year.words, growing: .grows)
                .framed(radius: Bauspiel.Radius.block)
                .frame(height: height)
                .onDrag { year.dragged(in: environment) } preview: {
                    YearPicture(days: year.days, words: year.words, isOnPaper: true)
                        .framed(radius: 8)
                        .frame(width: 160)
                        .environment(\.colorScheme, environment.colorScheme)
                        .followingInterfaceLanguage()
                }
                .accessibilityElement()
                .accessibilityLabel([year.words, YearPicture.span(year.days, locale: environment.locale)].joined(separator: ", "))
                .accessibilityAddTraits(.isImage)

            Button(action: save) {
                ToolLabel(L10n.tr("Save picture"), symbol: "square.and.arrow.down", done: isSaved)
            }
            .buttonStyle(InkButtonStyle())
        }
        .alert(L10n.tr("Couldn’t save the file"), isPresented: Binding(
            get: { problem != nil },
            set: { if !$0 { problem = nil } }
        )) {
            Button(L10n.tr("OK"), role: .cancel) {}
        } message: {
            Text(verbatim: problem ?? "")
        }
    }

    private func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = YearPicture.fileName(year.days)
        panel.canCreateDirectories = true
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try year.write(to: url, in: environment)
                isSaved = true
            } catch { problem = error.localizedDescription }
        }
    }
}

/// The days of the picture, and how many words were said in them.
struct SpokenYear: Equatable {
    let days: [YearDay]
    let words: String

    /// `nil` while nothing has been said: there is no picture of that.
    init?(_ numbers: RambleNumbers) {
        guard !numbers.year.isEmpty else { return nil }
        days = numbers.year
        words = L10n.tr("%lld words", numbers.year.reduce(0) { $0 + $1.words })
    }

    @MainActor
    func write(to url: URL, in environment: EnvironmentValues) throws {
        guard let picture = YearPicture.png(days, words: words, in: environment) else { throw CocoaError(.fileWriteUnknown) }
        try picture.write(to: url, options: .atomic)
    }

    /// The picture as a file for the Finder or another app. There is one, made
    /// again at each drag, in the folder that macOS clears by itself.
    @MainActor
    func dragged(in environment: EnvironmentValues) -> NSItemProvider {
        let url = FileManager.default.temporaryDirectory.appending(path: YearPicture.fileName(days))
        guard (try? write(to: url, in: environment)) != nil, let file = NSItemProvider(contentsOf: url) else { return NSItemProvider() }
        file.suggestedName = url.deletingPathExtension().lastPathComponent
        return file
    }
}

private extension View {
    /// A sheet of paper on the page.
    func framed(radius: Double) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return clipShape(shape).overlay { shape.strokeBorder(Bauspiel.Palette.divider, lineWidth: 1) }
    }
}
