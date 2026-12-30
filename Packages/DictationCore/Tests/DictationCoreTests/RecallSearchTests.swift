import XCTest
@testable import DictationCore

@MainActor
final class RecallSearchTests: XCTestCase {
    /// What a search looks through, which changes under it.
    private final class Library {
        var documents: [RecallDocument]
        var stops = false
        init(_ documents: [RecallDocument] = []) { self.documents = documents }
        func find(_ words: String) -> RecallResults? {
            stops ? nil : LocalRambleRecallIndex(documents: documents).find(words)
        }
    }

    private let document = RecallDocument(id: UUID(), createdAt: Date(), text: "The train leaves at nine, platform four.")

    private func until(_ done: () -> Bool) async {
        for _ in 0..<12_000 where !done() { try? await Task.sleep(for: .milliseconds(5)) }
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
        let library = Library()
        let search = RecallSearch { library.find($0) }
        search.query = "platform"
        await until { search.results != nil }
        XCTAssertEqual(search.results?.isEmpty, true)
        library.documents = [document]
        search.lookAgain()
        await until { search.results?.isEmpty == false }
        XCTAssertEqual(search.results?.exact.map(\.id), [document.id])
    }

    /// Return pressed before the answer opened what had been found for fewer
    /// letters, or something nobody had looked for.
    func testReturnWaitsForTheAnswerToTheseWords() async {
        let library = Library([document])
        let search = RecallSearch(pause: .milliseconds(20)) { library.find($0) }
        var opened: [Int] = []
        search.query = "nothing like it"
        await until { search.results != nil }
        search.query = "platform"
        search.whenAnswered { opened.append(search.results?.exact.count ?? 0) }
        XCTAssertEqual(opened, [], "what is here is the answer to other words")
        await until { !opened.isEmpty }
        XCTAssertEqual(opened, [1])

        search.whenAnswered { opened.append(2) }
        XCTAssertEqual(opened, [1, 2], "the answer is here")
    }

    func testOtherWordsForgetTheReturn() async {
        let search = RecallSearch(pause: .milliseconds(20)) { _ in RecallResults.none }
        var isOpened = false
        search.query = "plat"
        search.whenAnswered { isOpened = true }
        search.query = "platform"
        await until { search.results != nil }
        XCTAssertFalse(isOpened)

        search.query = " "
        search.whenAnswered { isOpened = true }
        XCTAssertFalse(isOpened, "nothing was looked for")
    }

    func testASearchThatWasStoppedKeepsWhatIsShown() async {
        let library = Library([document])
        let search = RecallSearch { library.find($0) }
        search.query = "platform"
        await until { search.results != nil }
        library.stops = true
        search.lookAgain()
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(search.results?.exact.count, 1)
    }
}
