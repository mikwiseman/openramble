import SwiftUI
import XCTest

/// Buttons in a row of the window.
@MainActor
final class WindowRowTests: XCTestCase {
    /// Three dots have no baseline. Taken for one, their lower edge once stood on
    /// the line of the words beside them, and the button hung above the others.
    func testAButtonWithoutWordsStandsInTheMiddleOfItsNeighbour() {
        let copy = Button("Copy") {}.buttonStyle(.pill)
        let row = FlowRow {
            copy
            MoreMenu { Button("Delete") {} }
        }
        XCTAssertEqual(height(of: row), height(of: copy), accuracy: 0.5)
    }

    private func height(of view: some View) -> CGFloat {
        NSHostingView(rootView: view.fixedSize()).fittingSize.height
    }
}
