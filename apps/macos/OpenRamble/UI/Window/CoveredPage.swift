import DictationCore
import SwiftUI

/// The words are covered, so that nobody reads them over a shoulder.
struct CoveredPage: View {
    var state: AppState
    @Environment(\.windowShape) private var shape

    var body: some View {
        HiddenWords(state: state)
            .modifier(SaidColumnShape(shape: shape))
            .frame(maxHeight: .infinity, alignment: .top)
    }
}

/// Stands where the words would.
struct HiddenWords: View {
    var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(L10n.mac("Your text is hidden."))
                .written(WindowType.words, Bauspiel.Palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Button(L10n.tr("Show text")) { state.coverHistoryText = false }
                .buttonStyle(.pill)
        }
    }
}
