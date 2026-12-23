import DictationCore
import SwiftUI

/// More than one thing is chosen: copy or delete them together.
struct ChosenPage: View {
    var state: AppState
    let window: WindowModel
    let ids: Set<UUID>

    var body: some View { Color.clear }
}
