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

    func testAChangedLibraryIsSearchedForTheSameWords() async {
        let library = Library()
        let search = RecallSearch { library.find($0) }
        search.query = "platform"
        await until { search.results != nil }
        XCTAssertEqual(search.results?.isEmpty, true)
        library.documents = [document]
        search.lookAgain()
        var opened: [UUID] = []
        search.whenAnswered { opened = search.results?.exact.map(\.id) ?? [] }
        await until { search.results?.isEmpty == false }
        XCTAssertEqual(search.results?.exact.map(\.id), [document.id])
        XCTAssertEqual(opened, [document.id], "Return during a refresh must use the changed library")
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

    /// Two different queries can both find nothing. A note quoting the second
    /// one has to wait for its own answer, even when the rows never change.
    func testAnEmptyAnswerBelongsToOneQuery() async {
        let search = RecallSearch { _ in RecallResults.none }
        for query in ["lamp", "lamp shade"] {
            search.query = query
            XCTAssertFalse(search.hasAnswer)
            await withCheckedContinuation { done in
                search.whenAnswered { done.resume() }
            }
            XCTAssertTrue(search.hasAnswer)
            XCTAssertEqual(search.results, RecallResults.none)
        }
        search.query = ""
        XCTAssertFalse(search.hasAnswer)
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
}
