import DictationCore
import SwiftUI
import UniformTypeIdentifiers

/// The picture of a year as large as the sheet lets it be. It is written once,
/// and can be kept as a file or dragged out of the window as one.
struct SpokenYearPage: View {
    var state: AppState
    let window: WindowModel

    @State private var year: SpokenYear?
    @State private var saves = 0
    @State private var isSaved = false
    @State private var problem: String?
    @Environment(\.windowShape) private var shape
    @Environment(\.self) private var environment

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            RowLayout {
                PageTitle(L10n.tr("Your year as a picture"))
                HStack(spacing: 8) {
                    Button(isSaved ? L10n.tr("Saved") : L10n.tr("Save picture"), action: save)
                        .buttonStyle(.pill(.ink))
                        .disabled(year == nil)
                    Button(L10n.tr("Done"), action: window.leave)
                        .buttonStyle(.pill(.quiet))
                        .keyboardShortcut(window.key(.cancelAction))
                }
            }
            if let problem { ProblemNote(problem) }
            if let year {
                picture(of: year)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, shape.side)
        .padding(.top, shape.top)
        .padding(.bottom, 28 + shape.lift)
        .onAppear { year = SpokenYear(RambleNumbers(state.allNumbers)) }
        .task(id: saves) {
            guard isSaved else { return }
            try? await Task.sleep(for: .seconds(Bauspiel.Motion.Seconds.copiedHold))
            if !Task.isCancelled { isSaved = false }
        }
    }

    private func picture(of year: SpokenYear) -> some View {
        YearPicture(days: year.days, words: year.words, growing: .grows)
            .asPaper(radius: 16)
            .onDrag { year.dragged(in: environment) } preview: {
                YearPicture(days: year.days, words: year.words, isOnPaper: true)
                    .asPaper(radius: 8)
                    .frame(width: 160)
                    .environment(\.colorScheme, environment.colorScheme)
                    .followingInterfaceLanguage()
            }
            .accessibilityElement()
            .accessibilityLabel([year.words, YearPicture.span(year.days, locale: environment.locale)].joined(separator: ", "))
            .accessibilityAddTraits(.isImage)
    }

    private func save() {
        guard let year else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = YearPicture.fileName(year.days)
        panel.canCreateDirectories = true
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try year.write(to: url, in: environment)
                problem = nil
                isSaved = true
                saves += 1
            } catch {
                problem = L10n.tr("Couldn’t save the file") + " " + error.localizedDescription
            }
        }
    }
}

/// The same picture, small, beside the numbers it is made of.
struct YearThumbnail: View {
    let year: SpokenYear
    let open: () -> Void
    @State private var isHovered = false
    @FocusState private var isFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let label = L10n.tr("Your year as a picture")
        Button(action: open) {
            YearPicture(days: year.days, words: "")
                .asPaper(radius: 6)
                .frame(width: 64, height: 80)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focused($isFocused)
        .modifier(FocusRing(shape: .rect(cornerRadius: 6), isShown: isFocused))
        // It comes a little closer under the pointer, as a card in a hand does.
        .scaleEffect(isHovered && !still ? 1.06 : 1, anchor: .bottom)
        .rotationEffect(.degrees(isHovered && !still ? -2 : 0), anchor: .bottom)
        .animation(Bauspiel.Motion.quick, value: isHovered)
        .onHover { isHovered = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

/// The days of the picture, and how many words were said in them.
struct SpokenYear: Equatable {
    let days: [YearDay]

    /// `nil` while nothing has been said: there is no picture of that.
    init?(_ numbers: RambleNumbers) {
        guard !numbers.year.isEmpty else { return nil }
        days = numbers.year
    }

    var words: String { L10n.tr("%lld words", days.reduce(0) { $0 + $1.words }) }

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
    /// A sheet of paper that lies on the page.
    func asPaper(radius: Double) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return clipShape(shape)
            .overlay { shape.strokeBorder(Bauspiel.Palette.hairline, lineWidth: 1) }
            .background { shape.fill(Bauspiel.Palette.sheet).shadow(color: .black.opacity(0.08), radius: 8, y: 3) }
    }
}
