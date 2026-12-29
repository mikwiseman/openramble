import DictationCore
import SwiftUI
#if canImport(Translation)
import Translation
#endif

// The same dictation another way: as it was said, as a list, as an email, or in
// another language. Everything is made on this Mac.

/// The tabs over a dictation. A short one has none, and its menu has the same
/// ways to read it.
struct ShapeTabs: View {
    var state: AppState
    let entry: HistoryEntry
    let isTranslating: Bool
    let translate: (OfflineTranslationLanguage) -> Void

    /// The tab that was clicked. Its words may take a few seconds, and until
    /// then the line under the tabs already stands there.
    @State private var wanted: ShapeRecipe?

    var body: some View {
        let shaped = state.shapedRambles[entry.id]?.recipe
        let isShaping = state.shapingEntryID == entry.id
        let shown = isShaping ? wanted ?? shaped : shaped
        let hasLanguageModel = state.isOnDeviceIntelligenceAvailable
        let tabs = SaidTab.offered(for: entry.text, shaped: shown, hasLanguageModel: hasLanguageModel)
        if !tabs.isEmpty {
            FlowRow(spacing: 22, lineSpacing: 4) {
                TextTabs(
                    name: L10n.mac("Versions of this text"),
                    options: tabs,
                    choice: SaidTab(shown),
                    title: { $0.title },
                    choose: { choose($0, shaped: shaped) }
                )
                TabMenu(name: L10n.tr("Translate")) {
                    Text(L10n.tr("Translate")).bauspiel(WindowType.text, weight: .medium)
                } items: {
                    TranslateItems(translate: translate)
                }
                TabMenu(name: L10n.tr("More")) {
                    // Hidden, it would take the menu with it: see MoreMenu.
                    ToolIcon(symbol: "ellipsis", size: 18).accessibilityHidden(false)
                } items: {
                    ForEach(SaidTab.more(shaped: shown, hasLanguageModel: hasLanguageModel), id: \.recipeID) { recipe in
                        Button(SaidTab.name(recipe)) { choose(.shape(recipe), shaped: shaped) }
                    }
                }
                .help(L10n.tr("More"))
                if isShaping || isTranslating {
                    ProgressView()
                        .controlSize(.small)
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
                        .accessibilityLabel(isShaping ? SaidTab(wanted).title : L10n.tr("Translate"))
                }
            }
            // One shape is made at a time.
            .disabled(state.shapingEntryID != nil)
        }
    }

    private func choose(_ tab: SaidTab, shaped: ShapeRecipe?) {
        guard state.shapingEntryID == nil, tab.recipe != shaped else { return }
        wanted = tab.recipe
        state.shapeHistoryEntry(entry, recipe: tab.recipe)
    }
}

/// Looks like one more tab, and opens a menu.
private struct TabMenu<Label: View, Items: View>: View {
    let name: String
    @ViewBuilder let label: () -> Label
    @ViewBuilder let items: () -> Items
    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    var body: some View {
        Menu(content: items) {
            label()
                .foregroundStyle(isHovered || isFocused ? Bauspiel.Palette.ink : Bauspiel.Palette.caption)
                .padding(.vertical, 6)
                .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .focused($isFocused)
        .modifier(FocusRing(shape: .rect(cornerRadius: 4), isShown: isFocused))
        .onHover { isHovered = $0 }
        .accessibilityLabel(name)
    }
}

struct TranslateItems: View {
    let translate: (OfflineTranslationLanguage) -> Void

    var body: some View {
        ForEach(OfflineTranslationLanguage.supported) { language in
            Button(language.displayName) { translate(language) }
        }
    }
}

/// The ways to read a short dictation, for its menu.
struct ShapeItems: View {
    var state: AppState
    let entry: HistoryEntry

    var body: some View {
        ForEach(ShapeRecipe.offered(withLanguageModel: state.isOnDeviceIntelligenceAvailable), id: \.recipeID) { recipe in
            Button(SaidTab.name(recipe)) { state.shapeHistoryEntry(entry, recipe: recipe) }
        }
    }
}

// MARK: - Translating

/// Words to translate, and into what.
struct TranslationRequest: Equatable {
    let id = UUID()
    let text: String
    let language: String
}

/// Translates with what macOS keeps on this Mac. Ramble asks no server.
struct TranslatesHere: ViewModifier {
    @Binding var request: TranslationRequest?
    let done: @MainActor (_ words: String, _ language: String) -> Void
    let failed: @MainActor () -> Void

    /// macOS can do it from version 15 on.
    static var isThere: Bool {
        #if canImport(Translation)
        if #available(macOS 15.0, *) { return true }
        #endif
        return false
    }

    func body(content: Content) -> some View {
        #if canImport(Translation)
        if #available(macOS 15.0, *) {
            content.modifier(SystemTranslation(request: $request, done: done, failed: failed))
        } else {
            content
        }
        #else
        content
        #endif
    }
}

#if canImport(Translation)
/// The session comes from macOS for one translation and is used in one place at
/// a time.
@available(macOS 15.0, *)
private struct TranslationSessionBox: @unchecked Sendable {
    let session: TranslationSession

    nonisolated func translate(_ text: String) async throws -> String {
        try await session.translate(text).targetText
    }
}

@available(macOS 15.0, *)
private struct SystemTranslation: ViewModifier {
    @Binding var request: TranslationRequest?
    let done: @MainActor (_ words: String, _ language: String) -> Void
    let failed: @MainActor () -> Void
    @State private var configuration: TranslationSession.Configuration?

    func body(content: Content) -> some View {
        content
            .onChange(of: request) { _, request in
                configuration = request.map {
                    TranslationSession.Configuration(source: nil, target: Locale.Language(identifier: $0.language))
                }
            }
            .translationTask(configuration) { session in
                guard let wanted = await MainActor.run(body: { request }) else { return }
                let box = TranslationSessionBox(session: session)
                let words = try? await box.translate(wanted.text)
                // The page was left, or another language was asked for.
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    request = nil
                    if let words { done(words, wanted.language) } else { failed() }
                }
            }
    }
}
#endif
