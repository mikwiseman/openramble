import DictationCore
import SwiftUI

/// More than one thing is chosen in the list: all of them are copied or
/// deleted together.
struct ChosenPage: View {
    var state: AppState
    let window: WindowModel

    var body: some View {
        // A search or a tab may have taken some of them out of sight since.
        let ids = window.shownChoice(in: state)
        let dictations = state.history.filter { ids.contains($0.id) }.count
        VStack(spacing: 20) {
            PageTitle(L10n.mac("%lld selected", ids.count))
            HStack(spacing: 8) {
                CopyPill { state.copyItems(ids) }
                Button(SaidDelete.title(dictations: dictations, of: ids.count), role: .destructive) {
                    window.delete(ids, in: state)
                }
                .buttonStyle(.pill)
            }
            .disabled(ids.isEmpty)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private extension WindowModel {
    /// What was heard last may be among them, but nothing plays while more
    /// than one thing is chosen, so there is no player to stop.
    func delete(_ ids: Set<UUID>, in state: AppState) {
        let order = listContents(of: state.history, state.recordings).order
        state.deleteHistoryEntries(ids)
        let recordings = state.recordings.map(\.id).filter { ids.contains($0) && $0 != state.liveRecording?.id }
        if !recordings.isEmpty { state.trashRecordings(Set(recordings)) }
        forgetWhatIsGone(from: state, order: order)
    }
}
