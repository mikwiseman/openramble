import LocalASR
import SwiftUI

/// What Settings says about the version of the speech model that learned from
/// this person's own dictations.
enum PersonalModelRow {
    /// `nil` where there is no such version, and then there is no row.
    static func detail(for model: PersonalModel) -> String? {
        switch model {
        case .none:
            return nil
        case .ready:
            return L10n.mac("This version of the speech model learned from your own dictations. When this is off, Ramble uses the standard one.")
        case .outdated:
            return L10n.mac("It was made for an older speech model, so Ramble uses the standard one.")
        case .damaged:
            return L10n.mac("This version is damaged, so Ramble uses the standard one.")
        }
    }

    /// The switch shows what recognizes: off while the version can't be used,
    /// without forgetting that the person wants it.
    @MainActor
    static func isOn(_ state: AppState) -> Binding<Bool> {
        Binding(
            get: { state.usesPersonalModel && state.personalModel.directory != nil },
            set: { state.usesPersonalModel = $0 }
        )
    }
}
