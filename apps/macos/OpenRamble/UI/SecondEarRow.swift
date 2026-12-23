import SwiftUI

/// What Settings says about the second recognizer for Russian. A trial for
/// people who put its file on their Mac by hand, so it is in English only.
enum SecondEarRow {
    static let title = "Second check for Russian"

    /// `nil` where there is no such file, and then there is no row.
    static func detail(for file: AppState.SecondEarFile) -> String? {
        switch file {
        case .none: nil
        case .ready: "A second speech model checks short dictations in Russian. Your text comes a moment later."
        case .damaged: "Its file is damaged, so Ramble uses the standard model alone."
        }
    }

    /// The switch shows what happens: off while the file can't be used.
    @MainActor
    static func isOn(_ state: AppState) -> Binding<Bool> {
        Binding(
            get: { state.usesSecondEar && state.secondEarFile == .ready },
            set: { state.usesSecondEar = $0 }
        )
    }
}
