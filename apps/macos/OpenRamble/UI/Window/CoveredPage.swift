import DictationCore
import SwiftUI

/// The words are covered, so that nobody reads them over a shoulder.
struct CoveredPage: View {
    var state: AppState

    var body: some View {
        VStack(spacing: 20) {
            PageTitle(L10n.mac("Your words are covered"))
            Button(L10n.tr("Show text")) { state.coverHistoryText = false }
                .buttonStyle(.pill(.ink))
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
