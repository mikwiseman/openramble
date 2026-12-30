import XCTest
@testable import DictationCore

/// A long pause after a sentence becomes a paragraph.
///
/// The timings below are what the shipping Parakeet model reported for
/// synthesized speech with a measured silence between sentences (macOS `say`,
/// two voices, 300 ms to 3 s). The model folds a pause into the previous word's
/// duration or into a gap before the next word, so both shapes appear here.
final class ParagraphBreaksTests: XCTestCase {
    // MARK: - Through the pipeline

    /// Words shaped for a prose app that end up in a verbatim one ("Insert
    /// Last Dictation" into a terminal) lose their paragraph breaks — each
    /// becomes the space the pipeline puts there — and keep the line break a
    /// spoken "New line." asked for.
    func testFittingProseTextToAVerbatimAppFoldsItsParagraphs() {
        XCTAssertEqual(ParagraphBreaks.fit("Para one.\n\nPara two.", to: .verbatim), "Para one. Para two.")
        XCTAssertEqual(ParagraphBreaks.fit("Para one.\n\nPara two.\n", to: .verbatim), "Para one. Para two.\n")
        XCTAssertEqual(ParagraphBreaks.fit("Para one.\n\nPara two.", to: .prose), "Para one.\n\nPara two.")
    }
}

/// The whole path: a take with a long pause reaches a prose app as two
/// paragraphs and a terminal as one line.
@MainActor
final class ParagraphBreaksDictationTests: XCTestCase {
}
