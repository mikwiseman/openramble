import DictationCore
import SwiftUI
#if canImport(Translation)
import Translation
#endif

// The same dictation another way: as a list, as an email, shorter, or in another language.
// Everything is made on this Mac.

/// The one button that makes something else of a dictation.
struct RewriteMenu: View {
    let hasLanguageModel: Bool
    /// Something is being made of this dictation.
    let isBusy: Bool
    let rewrite: (ShapeRecipe) -> Void
    let translate: (OfflineTranslationLanguage) -> Void

    var body: some View {
        let offered = SaidTab.offered(hasLanguageModel: hasLanguageModel)
        Menu {
            items(offered.first)
            Menu(L10n.tr("Translate")) { TranslateItems(translate: translate) }
            Divider()
            items(offered.rest)
        } label: {
            Text(L10n.tr("Rewrite")).opacity(isBusy ? 0 : 1)
        }
        .menuStyle(.button)
        .buttonStyle(.pill(.quiet))
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(L10n.tr("Rewrite"))
        .overlay {
            if isBusy { ProgressView().controlSize(.small) }
        }
    }

    private func items(_ recipes: [ShapeRecipe]) -> some View {
        ForEach(recipes, id: \.recipeID) { recipe in
            Button(SaidTab.name(recipe)) { rewrite(recipe) }
        }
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

// MARK: - Translating

/// Words to translate, and into what.
struct TranslationRequest: Equatable {
    let id = UUID()
    let text: String
    let language: String
    /// What was said, as it is now.
    let original: String
}

/// Translates with what macOS keeps on this Mac. Ramble asks no server.
struct TranslatesHere: ViewModifier {
    @Binding var request: TranslationRequest?
    let done: @MainActor (_ words: String, _ request: TranslationRequest) -> Void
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
    let done: @MainActor (_ words: String, _ request: TranslationRequest) -> Void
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
                    if let words { done(words, wanted) } else { failed() }
                }
            }
    }
}
#endif
