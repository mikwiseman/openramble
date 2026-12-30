import DictationCore
import SwiftUI

/// Dictations that were deleted a moment ago, with what belongs to them outside
/// the list. Recordings are not among them: they go to the Trash.
struct JustDeleted {
    /// For so long they can come back.
    static let lasts: Duration = .seconds(10)

    var entries: [HistoryEntry] = []
    var flags: [HistoryEntry.ID: MomentFlagTimeline] = [:]
    var chains: [HistoryEntry.ID: RollingRambleChain] = [:]
    var recoveryFiles: [HistoryEntry.ID: RecordingDisposition] = [:]
    var laidAsideFiles: [DictationHistoryStore.LaidAsideFile] = []

    var title: String {
        entries.count == 1 ? L10n.mac("Deleted.") : L10n.mac("Deleted %lld items.", entries.count)
    }
}

/// Says over the Record button that something was deleted, and brings it back.
struct DeletedNote: View {
    var state: AppState
    let window: WindowModel
    /// The list lies under it.
    let isOnGlass: Bool
    /// The glass of Record, out of which it comes.
    let group: Namespace.ID
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        ZStack {
            if let deleted = state.justDeleted {
                HStack(spacing: 8) {
                    Text(deleted.title)
                        .written(WindowType.small)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button(L10n.mac("Undo")) { window.putBackDeleted(in: state) }
                        .buttonStyle(.pill(.soft, height: 32))
                        .help(Text(verbatim: "⌘Z"))
                }
                .padding(.leading, 20)
                .padding(.trailing, 6)
                .frame(height: 44)
                .environment(\.pillsLieFlat, true)
                .floats(isOnGlass: isOnGlass)
                .piece("Deleted", of: group)
                .transition(.opacity)
            }
        }
        .animation(still ? nil : Bauspiel.Motion.quick, value: state.justDeleted?.entries.count)
        .onChange(of: state.justDeleted?.entries.count) { _, count in
            guard count != nil, let deleted = state.justDeleted else { return }
            AccessibilityNotification.Announcement(deleted.title).post()
        }
    }
}

extension WindowModel {
    /// What came back is chosen and open, as it was before.
    func putBackDeleted(in state: AppState) {
        let back = state.putBackDeleted()
        if !back.isEmpty { go(to: .said(Set(back))) }
    }
}
