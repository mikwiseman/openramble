import XCTest
@testable import OpenRamble

final class CursorTests: XCTestCase {
    func testNoSpaceJustInsideAnOpener() {
        XCTAssertEqual(Spacing.joined(after: "«", words: "hello"), "hello")
    }

    func testPreviewCommitAndUndo() throws {
        #if os(Linux)
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("CursorCases.txt")
        #else
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "CursorCases", withExtension: "txt"))
        #endif
        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").filter { !$0.hasPrefix("#") }
        XCTAssertGreaterThanOrEqual(lines.count, 60)
        let field = UUID()
        for line in lines {
            let c = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard c.count == 6 else { return XCTFail("Bad cursor case") }
            let left = c[1] == "∅" ? nil : c[1]
            let right = c[3] == "∅" ? nil : c[3]
            let spacing = Spacing(before: left, after: right?.first)
            let before = left ?? "", after = right ?? ""
            let preview = spacing.joined(String(c[2].prefix(2)))
            var document = before + preview + after
            let marked = NSRange(location: before.utf16.count, length: preview.utf16.count)
            let payload = spacing.joined(c[2])
            XCTAssertEqual(payload, c[4], c[0])
            XCTAssertEqual(spacing.joined(c[2]), payload, c[0])
            document.replaceSubrange(try XCTUnwrap(Range(marked, in: document)), with: payload)
            XCTAssertEqual(document, before + c[4] + after, c[0])
            if payload.isEmpty { continue }
            let insertion = Insertion(text: payload, field: field)
            let atCursor = String(document.dropLast(after.count))
            XCTAssertTrue(insertion.stands(in: field, before: atCursor), c[0])
            XCTAssertFalse(insertion.stands(in: field, before: atCursor + "#"), c[0])
            XCTAssertFalse(insertion.stands(in: UUID(), before: atCursor), c[0])
            XCTAssertEqual(String(atCursor.dropLast(insertion.text.count)) + after, before + after, c[0])
        }
    }

    func testStopInsideAnAddressOrPath() {
        XCTAssertEqual(Spacing(before: "https://example", after: ".").joined("new"), "new")
        XCTAssertEqual(Spacing(before: "/tmp/example", after: ".").joined("new"), "new")
        XCTAssertEqual(Spacing(before: "visit https://example.org again", after: ".").joined("soon"), " soon")
    }

    func testLineBreaksAndExistingSpaces() {
        XCTAssertEqual(Spacing(before: "a\n", after: "b").joined("hi"), "hi ")
        XCTAssertEqual(Spacing(before: "a ", after: "b").joined("hi\n"), "hi\n")
        XCTAssertEqual(Spacing(before: "a", after: "\n").joined("hi"), " hi")
        XCTAssertEqual(Spacing(before: "a\u{a0}", after: "b").joined("hi\t"), "hi\t")
    }
}
