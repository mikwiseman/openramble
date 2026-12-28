#if RAMBLE_CLEANUP_TRIAL
import DictationCore
import SwiftUI

/// One suggestion, with the words that led to it. No action is bound to Return.
struct CleanupSheet: View {
    let review: CleanupReview
    var words = CleanupWords()
    let copy: () -> Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(verbatim: words.title)
                .written(WindowType.title)
                .accessibilityAddTraits(.isHeader)
            ViewThatFits(in: .vertical) {
                comparison(scrolls: false).fixedSize(horizontal: false, vertical: true)
                comparison(scrolls: true)
            }
            .frame(maxHeight: 304)
            HStack(spacing: 8) {
                Text(verbatim: words.preserved)
                    .written(WindowType.small, Bauspiel.Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button(words.close) { dismiss() }
                    .buttonStyle(.pill(.soft))
                    .keyboardShortcut(.cancelAction)
                if review.draft != nil {
                    Button(words.copy) {
                        guard copy() else { return }
                        AccessibilityNotification.Announcement(L10n.tr("Copied")).post()
                        dismiss()
                    }
                    .buttonStyle(.pill(.ink))
                }
            }
        }
        .padding(24)
        .frame(width: 520, alignment: .leading)
        .background(Bauspiel.Palette.sheet)
    }

    // Even for long dictations, keep both section headings and the start of a draft visible.
    private func comparison(scrolls: Bool) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            passage(words.source, review.original, role: WindowType.lead,
                    scrollLimit: scrolls ? (review.draft == nil ? 204 : 98) : nil)
            Hairline()
            if let draft = review.draft {
                passage(words.draft, draft, role: WindowType.wordsLong, scrollLimit: scrolls ? 116 : nil)
            } else {
                Text(verbatim: words.unchanged)
                    .written(WindowType.lead, Bauspiel.Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func passage(_ label: String, _ text: String, role: WindowType.Role, scrollLimit: CGFloat?) -> some View {
        let body = Text(verbatim: text)
            .written(role)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.layoutDirection, text.runsRightToLeft ? .rightToLeft : .leftToRight)
        return VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: label).written(WindowType.smallStrong, Bauspiel.Palette.secondary)
            if let scrollLimit {
                ScrollView { body.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 12) }
                    .frame(maxHeight: scrollLimit)
            } else {
                body
            }
        }
        .accessibilityElement(children: .combine)
    }
}
#endif
