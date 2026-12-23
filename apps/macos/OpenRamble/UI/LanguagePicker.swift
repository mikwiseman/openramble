import DictationCore
import SwiftUI

/// The interface languages in the order a person looks for theirs: the Mac's
/// own languages first, then every language under its own name.
private struct LanguageOptions: View {
    var body: some View {
        let suggested = AppLanguage.suggested(by: MacLanguages.preferred)
        ForEach(suggested) { language in
            Text(language.title).tag(language)
        }
        if !suggested.isEmpty {
            Divider()
        }
        ForEach(AppLanguage.listed.filter { !suggested.contains($0) }) { language in
            Text(language.title).tag(language)
        }
    }
}

private var interfaceLanguage: Binding<AppLanguage> {
    Binding(
        get: { L10n.shared.language },
        set: { L10n.shared.language = $0 }
    )
}

struct LanguagePicker: View {
    var body: some View {
        Picker(L10n.tr("Interface language"), selection: interfaceLanguage) {
            LanguageOptions()
        }
        .accessibilityIdentifier("interface-language")
    }
}

/// The language is read inside `body`, so SwiftUI redraws whatever carries
/// this when the language changes. That matters for panels AppKit builds once
/// and keeps, such as the dictation overlay: read outside a body, the first
/// language's direction would stay until the app restarts.
private struct FollowingInterfaceLanguage: ViewModifier {
    func body(content: Content) -> some View {
        let language = L10n.shared.language
        content
            .environment(\.locale, language.locale)
            .environment(\.layoutDirection, InterfaceDirection.ofContent(in: language))
    }
}

extension View {
    /// Dates, numbers and the direction of the whole layout follow the
    /// interface language. Hebrew mirrors every window that carries this.
    func followingInterfaceLanguage() -> some View {
        modifier(FollowingInterfaceLanguage())
    }
}
