import XCTest
@testable import DictationCore

final class MarkdownExportTests: XCTestCase {
    private let moscow = TimeZone(identifier: "Europe/Moscow")!

    private func at(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    /// A diary: the days in order, and what was said each day in the order it
    /// was said. Nothing in it but dates, times and the person's own words.
    func testEveryDictationIsInOneFileInTheOrderItWasSaid() {
        let file = MarkdownExport.file([
            .init(date: at("2026-12-22T07:08:00Z"), text: "Третья."),
            .init(date: at("2026-12-20T21:30:00Z"), text: "  Second, after midnight in Moscow.\n"),
            .init(date: at("2026-12-20T09:05:00Z"), text: "First."),
            .init(date: at("2026-12-20T09:06:00Z"), text: "   "),
        ], timeZone: moscow)

        XCTAssertEqual(file, """
        # 2026-12-20

        ## 12:05

        First.

        # 2026-12-21

        ## 00:30

        Second, after midnight in Moscow.

        # 2026-12-22

        ## 10:08

        Третья.

        """)
    }

    /// A shaped dictation keeps the words it was made from.
    func testAShapedDictationKeepsWhatWasSaid() {
        let file = MarkdownExport.file([
            .init(date: at("2026-12-22T07:08:00Z"), text: "Milk and eggs.\n\nAnd bread.", shaped: "- Milk\n- Eggs\n- Bread"),
        ], timeZone: moscow)

        XCTAssertEqual(file, """
        # 2026-12-22

        ## 10:08

        - Milk
        - Eggs
        - Bread

        > Milk and eggs.
        >
        > And bread.

        """)
    }

    func testFlagsAreListedWithTheirTimes() {
        let file = MarkdownExport.file([
            .init(date: at("2026-12-22T07:08:00Z"), text: "A long walk.", flags: [
                MomentFlag(offsetSeconds: 75), MomentFlag(offsetSeconds: 5, label: "Price"),
            ]),
        ], timeZone: moscow)

        XCTAssertTrue(file.hasSuffix("A long walk.\n\n- 00:05 Price\n- 01:15\n"), file)
    }

    func testAFileIsNamedAfterItsDayTimeAndFirstWords() {
        let date = at("2026-12-22T07:08:09Z")
        XCTAssertEqual(
            MarkdownExport.fileName(for: .init(date: date, text: "Купить молоко, и ещё: call/Alex about the big thing."), timeZone: moscow),
            "2026-12-22_100809_купить-молоко-и-ещё-call-alex-about.md"
        )
        XCTAssertEqual(MarkdownExport.fileName(for: .init(date: date, text: "?!"), timeZone: moscow), "2026-12-22_100809.md")
        XCTAssertEqual(MarkdownExport.fileNameForAll(on: date, timeZone: moscow), "Ramble 2026-12-22.md")
    }
}
