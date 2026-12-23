import AppKit
import SwiftUI
import XCTest

/// The pieces that settings, sheets and the overlay are laid out with.
@MainActor
final class LayoutTests: XCTestCase {
    /// Three buttons in a narrow window once left the words beside them the
    /// width of one letter. The words keep room to be read, or the buttons go
    /// under them.
    func testAControlNeverSqueezesTheWordsBesideIt() {
        XCTAssertTrue(RowLayout.isBeside(words: 400, control: 54, in: 332))
        XCTAssertTrue(RowLayout.isBeside(words: 100, control: 200, in: 332), "short words need only their own width")
        XCTAssertFalse(RowLayout.isBeside(words: 160, control: 290, in: 332))

        func height(_ width: CGFloat) -> CGFloat {
            let row = BlockRow(title: "Dictations and their audio", symbol: "folder") {
                Color.clear.frame(width: 290, height: 28)
            }
            let host = NSHostingView(rootView: row.frame(width: width))
            return host.fittingSize.height
        }
        XCTAssertEqual(height(540), 48, accuracy: 1, "one line, side by side")
        XCTAssertLessThan(height(404), 90, "the title in one line and the buttons under it")
        XCTAssertGreaterThan(height(404), 60)
    }

    /// A line that fitted by a hair was measured as two and drawn as one, which
    /// left a gap under it.
    func testALineThatJustFitsTakesNoRoomForASecond() {
        let row = RowLayout {
            Text(verbatim: "While you hold the key, a pause is never treated as the end.").fixedSize(horizontal: false, vertical: true)
            Color.clear.frame(width: 54, height: 10)
        }
        let own = NSHostingView(rootView: row).fittingSize
        for less in [0, 0.1, 0.2, 0.3, 0.4] {
            let size = NSHostingController(rootView: row).sizeThatFits(in: NSSize(width: own.width - less, height: 1_000))
            XCTAssertEqual(size.height, own.height, accuracy: 1, "\(less) narrower")
        }
    }

    /// "⌘ rechts" and "Leertaste" once hung over both edges of a cap that had
    /// given up its own width.
    func testAKeyCapKeepsRoomForItsName() {
        let own = NSHostingView(rootView: KeyCap(title: "Leertaste")).fittingSize.width
        let offered = NSHostingController(rootView: KeyCap(title: "Leertaste"))
            .sizeThatFits(in: NSSize(width: 10, height: 40)).width
        XCTAssertEqual(offered, own, accuracy: 0.5)
        XCTAssertGreaterThan(own, 60)
    }

    /// A long "heard as" once pushed the whole page out of the window.
    func testAPieceWiderThanTheLineFoldsIntoIt() {
        let flow = WordFlowLayout {
            Text(verbatim: "short")
            Text(verbatim: "a phrase that is much longer than the line it has to share with the others")
        }
        let size = NSHostingController(rootView: flow).sizeThatFits(in: NSSize(width: 160, height: 1_000))
        XCTAssertLessThanOrEqual(size.width, 160.5)
        XCTAssertGreaterThan(size.height, 40)
    }

    /// A long dictation is made line by line, and nobody may see it: the lines
    /// end where they ended when it was one piece.
    func testALongDictationEndsItsLinesWhereItDidInOnePiece() {
        let words = ["a", "window", "Ramble,", "speaks", "I", "understanding", "слышно", "now.", "the", "שלום"]
        let text = (0..<400).map { words[($0 * 7 + $0 / 9) % words.count] }.joined(separator: " ")
        let actions = WordActions(
            whole: { text }, canHear: false, hear: { _ in }, replay: { _ in }, languages: { [] }, fix: { _ in }
        )
        let last = SaidWords.lastWidth
        defer { SaidWords.lastWidth = last }
        for width in [420, 600, 748] as [CGFloat] {
            SaidWords.lastWidth = width
            func height(isPage: Bool) -> CGFloat {
                NSHostingController(rootView: SaidWords(text: text, role: WindowType.wordsLong, actions: actions, isPage: isPage))
                    .sizeThatFits(in: NSSize(width: width, height: 100_000)).height
            }
            let one = height(isPage: false)
            XCTAssertGreaterThan(one, WindowType.wordsLong.lineHeight * 20)
            XCTAssertEqual(height(isPage: true), one, accuracy: 1, "\(width) wide")
        }
    }

    /// The live words grow to two lines and stay there, whatever is said.
    func testLiveWordsTakeTwoLinesAtMost() {
        func height(_ words: String) -> CGFloat {
            let lines = LastLines {
                Text(verbatim: words)
                Text(verbatim: "–\n–").hidden()
                Text(verbatim: "…")
            }
            return NSHostingController(rootView: lines).sizeThatFits(in: NSSize(width: 200, height: 1_000)).height
        }
        let one = height("Hello")
        XCTAssertGreaterThan(one, 0)
        XCTAssertEqual(height(String(repeating: "and one more word ", count: 40)), one * 2, accuracy: 3)
    }
}
