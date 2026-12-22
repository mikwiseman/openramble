import XCTest
@testable import DictationCore

@MainActor
final class RecallSearchTests: XCTestCase {
    private let document = RecallDocument(id: UUID(), createdAt: Date(), text: "The train leaves at nine, platform four.")

    private func until(_ done: () -> Bool) async {
        for _ in 0..<400 where !done() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    func testTheLastLetterIsTheOneThatIsAnswered() async {
        let index = LocalRambleRecallIndex(documents: [document])
        var asked: [String] = []
        let search = RecallSearch { words in
            asked.append(words)
            // The answer to fewer letters takes longer than the last one.
            try? await Task.sleep(for: .milliseconds(max(0, 40 - words.count * 4)))
            return index.find(words)
        }
        for letter in "platfrom" {
            search.query.append(letter)
            await Task.yield()
        }
        await until { search.results?.related.isEmpty == false }
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(asked.last, "platfrom")
        XCTAssertEqual(search.results?.related.map(\.id), [document.id], "a late answer to fewer letters does not replace it")
    }

    func testWordsThatAreStillBeingTypedAreNotLookedFor() async {
        var asked: [String] = []
        let search = RecallSearch(pause: .milliseconds(30)) { asked.append($0); return RecallResults.none }
        for letter in "lease" { search.query.append(letter) }
        await until { search.results != nil }
        XCTAssertEqual(asked, ["lease"])
    }

    func testAnEmptyFieldHasNoResultsAtOnce() async {
        let search = RecallSearch { _ in RecallResults.none }
        search.query = "lease"
        await until { search.results != nil }
        search.query = "  "
        XCTAssertNil(search.results)
        XCTAssertTrue(search.isBlank)
    }

    func testAChangedLibraryIsSearchedForTheSameWords() async {
        var documents: [RecallDocument] = []
        let search = RecallSearch { LocalRambleRecallIndex(documents: documents).find($0) }
        search.query = "platform"
        await until { search.results != nil }
        XCTAssertEqual(search.results?.isEmpty, true)
        documents = [document]
        search.lookAgain()
        await until { search.results?.isEmpty == false }
        XCTAssertEqual(search.results?.exact.map(\.id), [document.id])
    }

    func testASearchThatWasStoppedKeepsWhatIsShown() async {
        var stops = false
        let index = LocalRambleRecallIndex(documents: [document])
        let search = RecallSearch { stops ? nil : index.find($0) }
        search.query = "platform"
        await until { search.results != nil }
        stops = true
        search.lookAgain()
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(search.results?.exact.count, 1)
    }
}
