import XCTest
@testable import DictationCore

private extension Optional {
    /// Fails the test instead of stopping the run.
    func required(_ line: UInt = #line) throws -> Wrapped { try XCTUnwrap(self, line: line) }
}

final class LocalRambleRecallTests: XCTestCase {
    private func said(
        _ text: String, title: String? = nil, at seconds: TimeInterval = 0, spans: [SpokenSpan] = []
    ) -> RecallDocument {
        RecallDocument(
            id: UUID(), title: title, createdAt: Date(timeIntervalSince1970: 1_750_000_000 + seconds),
            text: text, spans: spans
        )
    }

    private func words(_ text: String, every step: TimeInterval = 1, from start: TimeInterval = 0) -> [SpokenSpan] {
        text.split(separator: " ").enumerated().map {
            SpokenSpan(text: String($0.element), startSeconds: start + Double($0.offset) * step)
        }
    }

    private func marked(_ passage: RecallPassage) -> [String] {
        passage.matches.map { String(passage.text[$0]) }
    }

    // MARK: - Exact

    func testExactComesFirstNewestFirstAndRelatedFollows() {
        let old = said("The lease ends in June.", at: 1)
        let new = said("Ask Elena about the lease.", at: 3)
        let other = said("Elena is on holiday.", at: 2)
        let index = LocalRambleRecallIndex(documents: [old, other, new])

        XCTAssertEqual(index.find("lease").exact.map(\.id), [new.id, old.id])
        let results = index.find("elena lease")
        XCTAssertEqual(results.exact.map(\.id), [new.id], "every word, in any order")
        XCTAssertEqual(Set(results.related.map(\.id)), [old.id, other.id])
    }

    func testNothingIsInBothLists() {
        let documents = (0..<30).map { said("The release is on day \($0), Elena said.", at: Double($0)) }
        let results = LocalRambleRecallIndex(documents: documents).find("elena releases", relatedLimit: 30)
        XCTAssertTrue(Set(results.exact.map(\.id)).isDisjoint(with: results.related.map(\.id)))
        XCTAssertEqual(results.exact.count + results.related.count, 30)
    }

    func testCapitalsAccentsAndPartsOfWordsDoNotMatter() throws {
        let zurich = said("Die Überweisung nach Zürich wurde bestätigt.")
        let name = said("OpenRamble is ready.")
        let index = LocalRambleRecallIndex(documents: [zurich, name])
        XCTAssertEqual(index.find("uberweisung ZURICH").exact.map(\.id), [zurich.id])
        XCTAssertEqual(index.find("ramble").exact.map(\.id), [name.id])
        try XCTAssertEqual(marked(index.find("zurich").exact.first.required().passage), ["Zürich"])
    }

    func testARecordingIsFoundByItsNameAndByItsWholeTranscript() throws {
        let long = Array(repeating: "and then we talked about other things.", count: 400).joined(separator: " ")
        let recording = said(long + " The budget is forty thousand.", title: "Architecture review")
        let index = LocalRambleRecallIndex(documents: [recording])
        XCTAssertEqual(index.find("forty thousand").exact.map(\.id), [recording.id])
        XCTAssertEqual(index.find("architecture budget").exact.map(\.id), [recording.id])

        let byName = try index.find("architecture").exact.first.required().passage
        XCTAssertTrue(byName.text.hasPrefix("and then we talked"))
        XCTAssertTrue(byName.matches.isEmpty)
        XCTAssertNil(byName.startSeconds)
    }

    func testNothingTypedFindsNothing() {
        let index = LocalRambleRecallIndex(documents: [said("Anything at all.")])
        XCTAssertTrue(index.find("").isEmpty)
        XCTAssertTrue(index.find("  \n ").isEmpty)
        XCTAssertTrue(LocalRambleRecallIndex().find("anything").isEmpty)
    }

    // MARK: - Words that say nothing

    func testTheWordsOfAQuestionAreIgnored() {
        XCTAssertEqual(LocalRambleRecallIndex.terms("What did we decide about the lease?"), ["decide", "lease"])
        XCTAssertEqual(LocalRambleRecallIndex.terms("что мы говорили про договор"), ["договор"])
        XCTAssertEqual(LocalRambleRecallIndex.terms("co powiedział był mówiła kontrakt"), ["kontrakt"])
        XCTAssertEqual(LocalRambleRecallIndex.terms("Was haben wir über den Vertrag gesagt"), ["Vertrag"])
        XCTAssertEqual(LocalRambleRecallIndex.terms("מה אמרנו על החוזה"), ["החוזה"])
        XCTAssertEqual(LocalRambleRecallIndex.terms("τι είπαμε για το συμβόλαιο"), ["συμβόλαιο"])
    }

    func testTheMarksOfASentenceAreNotSearchedFor() {
        XCTAssertEqual(LocalRambleRecallIndex.terms("«lease», (rent)"), ["lease", "rent"])
        XCTAssertEqual(LocalRambleRecallIndex.terms("C++ or C#"), ["C++", "C#"])
        XCTAssertEqual(LocalRambleRecallIndex.terms("?"), ["?"])
        let note = said("The lease ends in June.")
        XCTAssertEqual(LocalRambleRecallIndex(documents: [note]).find("When does the lease end?").exact.map(\.id), [note.id])
    }

    func testAWordIsIgnoredOnlyInItsOwnLanguage() {
        XCTAssertEqual(LocalRambleRecallIndex.terms("the war in the north"), ["war", "north"])
        XCTAssertEqual(LocalRambleRecallIndex.terms("our son and the car"), ["son", "car"])
        XCTAssertEqual(LocalRambleRecallIndex.terms("на back"), ["back"], "every language with it agrees")
        XCTAssertEqual(LocalRambleRecallIndex.terms("on на back"), ["on", "на", "back"], "two languages, one word each")
    }

    func testASearchForNothingButSuchWordsStillSearchesForThem() {
        XCTAssertEqual(LocalRambleRecallIndex.terms("where"), ["where"])
        let note = said("To be or not to be.")
        XCTAssertEqual(LocalRambleRecallIndex(documents: [note, said("Ship it.")]).find("to be").exact.map(\.id), [note.id])
    }

    func testEveryLanguageOfTheAppHasAList() {
        let languages = "en ru bg hr cs da nl et fi fr de el he hu it lv lt mt pl pt ro sk sl es sv uk"
        XCTAssertEqual(Set(RecallStopWords.lists.keys), Set(languages.split(separator: " ").map(String.init)))
        for (language, list) in RecallStopWords.lists { XCTAssertGreaterThan(list.count, 40, language) }
    }

    // MARK: - Related

    func testAnotherEndingAndASlipOfTheFingerAreRelated() throws {
        let contract = said("Нужно согласовать договор по деплою новой версии.")
        let cluster = said("We decided to move the Kubernetes cluster on Monday.")
        let index = LocalRambleRecallIndex(documents: [contract, cluster, said("Buy lemons and bread.")])
        XCTAssertEqual(index.find("договорами").related.map(\.id), [contract.id])
        XCTAssertEqual(index.find("Kuberntes").related.map(\.id), [cluster.id])
        try XCTAssertEqual(marked(index.find("Kuberntes").related.first.required().passage), ["Kubernetes"])
    }

    func testOneCommonWordOutOfManyIsNotAnAnswer() {
        let documents = (0..<40).map { said("Meeting number \($0) went fine.") }
        let answer = said("Elena signed the insurance contract.")
        let results = LocalRambleRecallIndex(documents: documents + [answer]).find("Elena insurance contract meeting")
        XCTAssertTrue(results.exact.isEmpty)
        XCTAssertEqual(results.related.map(\.id), [answer.id])
    }

    func testRelatedShowsTheSentenceThatSaysTheMost() throws {
        let take = said("The contract is long. Then lunch. Elena read the contract twice. The end.")
        let passage = try LocalRambleRecallIndex(documents: [take]).find("Elena contract Friday").related.first.required().passage
        XCTAssertTrue(passage.text.hasPrefix("Elena read the contract twice."), passage.text)
        XCTAssertEqual(marked(passage), ["Elena", "contract"])
    }

    func testRelatedStopsAtItsLimit() {
        let documents = (0..<30).map { said("Elena called, take \($0).", at: Double($0)) }
        let index = LocalRambleRecallIndex(documents: documents)
        XCTAssertEqual(index.find("elena friday", relatedLimit: 5).related.count, 5)
        XCTAssertTrue(index.find("elena friday", relatedLimit: 0).related.isEmpty)
    }

    // MARK: - Misheard

    func testAMisheardNameIsFoundByItsOwnSpelling() throws {
        let vault = said("We keep the secrets in open bowel now.", at: 1)
        let cluster = said("Перенеси кластер на кубернетис до пятницы.", at: 2)
        let index = LocalRambleRecallIndex(documents: [vault, cluster, said("Buy lemons and bread.", at: 3)])
        let found = index.find("OpenBao")
        XCTAssertTrue(found.exact.isEmpty)
        XCTAssertEqual(found.related.map(\.id), [vault.id])
        try XCTAssertEqual(marked(found.related.first.required().passage), ["open", "bowel"])
        try XCTAssertEqual(marked(index.find("Kubernetes").related.first.required().passage), ["кубернетис"])
    }

    func testAtMostThreeOnlySoundLikeIt() {
        let documents = (0..<9).map { said("Перенеси кластер \($0) на кубернетис.", at: Double($0)) }
        let index = LocalRambleRecallIndex(documents: documents)
        XCTAssertEqual(index.find("Kubernetes").related.map(\.id), documents.suffix(3).reversed().map(\.id))
        XCTAssertEqual(index.find("Kubernetes", relatedLimit: 2).related.count, 2)
    }

    func testWhatIsSpelledAlikeComesBeforeWhatSoundsAlike() {
        let spelled = said("The Kubernets cluster is up.", at: 1)
        let heard = said("Перенеси кластер на кубернетис.", at: 2)
        let index = LocalRambleRecallIndex(documents: [spelled, heard])
        XCTAssertEqual(index.find("Kubernetes").related.map(\.id), [spelled.id, heard.id])
    }

    func testWhatWasDeletedIsNotHeardAnyMore() {
        let heard = said("Перенеси кластер на кубернетис.")
        var index = LocalRambleRecallIndex(documents: [heard, said("Buy lemons and bread.")])
        index.remove(id: heard.id)
        XCTAssertTrue(index.find("Kubernetes").related.isEmpty)
        index.upsert(heard)
        XCTAssertEqual(index.find("Kubernetes").related.map(\.id), [heard.id])
    }

    func testBothAlphabetsAreReadIntoTheSameSounds() {
        for (latin, cyrillic) in [
            ("waiwai", "ваиваи"), ("why", "ваи"), ("nadia", "надя"), ("grafana", "графана"), ("gpt", "джипити"),
        ] {
            XCTAssertEqual(RecallSounds.read(latin), RecallSounds.read(cyrillic), latin)
        }
        XCTAssertTrue(RecallSounds.read("שלום").isEmpty)
        XCTAssertTrue(RecallSounds.read(String(repeating: "a", count: 200)).isEmpty)
    }

    /// The Rust search of the other platforms is held to the same cases.
    func testASearchFindsWhatTheRustOneFinds() throws {
        struct Cases: Decodable {
            struct Search: Decodable {
                let typed: String
                let exact: [[Seen]]
                let related: [[Seen]]
            }

            struct Recording: Decodable {
                let typed: String
                let lines: [String]
                let text: String?
                let line: Int
                let firstWord: Int?
            }

            let said: [String]
            let searches: [Search]
            let recordings: [Recording]
        }
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // DictationCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // DictationCore
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // repo root
            .appending(path: "core/conformance/corpus-recall.json")
        let cases = try JSONDecoder().decode(Cases.self, from: Data(contentsOf: file))
        let documents = cases.said.enumerated().map { said($0.element, at: Double($0.offset)) }
        let index = LocalRambleRecallIndex(documents: documents)
        func seen(_ matches: [RecallMatch]) -> [[Seen]] {
            matches.map { match in
                [.text(documents.firstIndex { $0.id == match.id } ?? -1)] + marked(match.passage).map(Seen.word)
            }
        }
        XCTAssertGreaterThan(cases.searches.count, 10)
        for search in cases.searches {
            let found = index.find(search.typed)
            XCTAssertEqual(seen(found.exact), search.exact, search.typed)
            XCTAssertEqual(seen(found.related), search.related, search.typed)
        }
        for recording in cases.recordings {
            let spans = recording.lines.enumerated().map { SpokenSpan(text: $1, startSeconds: Double($0)) }
            let take = said(recording.text ?? recording.lines.joined(separator: "\n"), spans: spans)
            let found = LocalRambleRecallIndex(documents: [take]).find(recording.typed)
            let hit = try found.exact.first.required().passage
            let line = recording.lines[recording.line].split(whereSeparator: \.isWhitespace).joined(separator: " ")
            XCTAssertEqual(hit.startSeconds, Double(recording.line), line)
            XCTAssertTrue(hit.text.hasPrefix(line), hit.text)
            let earlier = recording.lines.prefix(recording.line).joined(separator: " ")
            let firstWord = recording.firstWord ?? 0
            XCTAssertEqual(hit.wordsBefore, recording.line == 0 ? firstWord : earlier.split(whereSeparator: \.isWhitespace).count)
            let untimed = said(take.text)
            let history = try LocalRambleRecallIndex(documents: [untimed]).find(recording.typed).exact.first.required()
            XCTAssertNil(history.passage.startSeconds)
            XCTAssertEqual(history.passage.wordsBefore, firstWord)
        }
    }

    /// The number of a text, or a word that is marked in it.
    private enum Seen: Decodable, Equatable {
        case text(Int)
        case word(String)

        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if let number = try? value.decode(Int.self) { self = .text(number) } else { self = try .word(value.decode(String.self)) }
        }
    }

    // MARK: - Passages

    func testALongTextIsShownAroundTheFirstMatch() throws {
        let before = Array(repeating: "word", count: 40).joined(separator: " ")
        let after = Array(repeating: "more", count: 80).joined(separator: " ")
        let passage = try LocalRambleRecallIndex(documents: [said("\(before) the needle is here \(after)")])
            .find("needle").exact.first.required().passage
        XCTAssertTrue(passage.text.hasPrefix("…word "), passage.text)
        XCTAssertTrue(passage.text.hasSuffix("…"), passage.text)
        XCTAssertEqual(marked(passage), ["needle"])
        XCTAssertLessThan(passage.text.count, 220)
    }

    /// Two lines of a row hold about seventy letters. A word near the end of a
    /// long sentence was found, and the row did not show it.
    func testTheFoundWordStandsWhereARowShowsIt() throws {
        for before in stride(from: 0, through: 30, by: 1) {
            let text = String(repeating: "word ", count: before) + "needle and so on, as people do when they talk"
            let passage = try LocalRambleRecallIndex(documents: [said(text)]).find("needle").exact.first.required().passage
            let place = try XCTUnwrap(passage.matches.first)
            XCTAssertLessThan(passage.text.distance(from: passage.text.startIndex, to: place.upperBound), 45, passage.text)
        }
    }

    func testAShortTextIsShownWhole() throws {
        let passage = try LocalRambleRecallIndex(documents: [said("We ship on Friday.\n\nThen we rest.")])
            .find("ship").exact.first.required().passage
        XCTAssertEqual(passage.text, "We ship on Friday. Then we rest.", "one line, no dots")
    }

    func testEveryPlaceAWordIsFoundIsMarkedOnce() throws {
        let passage = try LocalRambleRecallIndex(documents: [said("Go to town tomorrow, to the market.")])
            .find("to tomorrow town").exact.first.required().passage
        XCTAssertEqual(marked(passage), ["town", "tomorrow"])
    }

    func testAPassageKnowsWhichWordItIsAbout() throws {
        let index = LocalRambleRecallIndex(documents: [said("One  two\n\n“three four” OpenRamble.", title: "Numbers")])
        XCTAssertEqual(try index.find("one").exact.first.required().passage.wordsBefore, 0)
        XCTAssertEqual(try index.find("three").exact.first.required().passage.wordsBefore, 2)
        XCTAssertEqual(try index.find("ramble").exact.first.required().passage.wordsBefore, 4)
        XCTAssertNil(try index.find("numbers").exact.first.required().passage.wordsBefore)
    }

    // MARK: - Time

    func testTheTimeIsTheOneTheWordWasSaidAt() throws {
        let text = "We met on Monday and again on Tuesday then Monday was over"
        let take = said(text, spans: words(text, every: 2, from: 10))
        let index = LocalRambleRecallIndex(documents: [take])
        try XCTAssertEqual(index.find("monday").exact.first.required().passage.startSeconds, 16)
        try XCTAssertEqual(index.find("tuesday").exact.first.required().passage.startSeconds, 24)
        XCTAssertEqual(LocalRambleRecallIndex.passage(of: take, for: "tuesdays")?.startSeconds, 24, "related too")
    }

    func testALineOfATranscriptGivesItsOwnStart() throws {
        let lines = [
            SpokenSpan(text: "Hello everyone.", startSeconds: 0),
            SpokenSpan(text: "The release is on Tuesday, a big release.", startSeconds: 42),
        ]
        let recording = said(lines.map(\.text).joined(separator: " "), spans: lines)
        try XCTAssertEqual(LocalRambleRecallIndex(documents: [recording]).find("release").exact.first.required().passage.startSeconds, 42)
    }

    func testNoTimeIsInvented() throws {
        try XCTAssertNil(LocalRambleRecallIndex(documents: [said("The release is on Tuesday.")])
            .find("release").exact.first.required().passage.startSeconds, "none was kept")
        let changed = said("The release, yes the release, is on Friday.", spans: words("The release is on Tuesday"))
        let index = LocalRambleRecallIndex(documents: [changed])
        try XCTAssertNil(index.find("release").exact.first.required().passage.startSeconds, "the text was changed since")
        try XCTAssertNil(index.find("friday").exact.first.required().passage.startSeconds, "and this was never said")
    }

    // MARK: - Keeping up

    func testWhatChangesOrGoesIsNoLongerFound() {
        let id = UUID()
        func take(_ text: String) -> RecallDocument { RecallDocument(id: id, createdAt: .now, text: text) }
        var index = LocalRambleRecallIndex(documents: [take("Buy lemons.")])
        index.upsert(take("Buy oranges."))
        XCTAssertEqual(index.documentCount, 1)
        XCTAssertTrue(index.find("lemons").isEmpty)
        XCTAssertEqual(index.find("oranges").exact.map(\.id), [id])
        index.remove(id: id)
        XCTAssertEqual(index.documentCount, 0)
        XCTAssertTrue(index.find("oranges").isEmpty)
    }

    func testTenThousandDictationsAnswerWhileTyping() {
        let vocabulary = (0..<4_000).map { "слово\($0 * 7_919 % 10_007)" }
        let documents = (0..<10_000).map { take -> RecallDocument in
            let words = (0..<50).map { at -> String in vocabulary[(take * 31 + at * at * 17) % vocabulary.count] }
            return said(words.joined(separator: " "), at: Double(take))
        }
        let clock = ContinuousClock()
        var index = LocalRambleRecallIndex()
        let reading = clock.measure { index = LocalRambleRecallIndex(documents: documents) }
        let one = clock.measure { _ = index.find(vocabulary[5]) }
        let everything = clock.measure { XCTAssertEqual(index.find("с").exact.count, 10_000) }
        print("recall: reading 10,000 \(reading), one word \(one), one letter in everything \(everything)")
        XCTAssertLessThan(one, .seconds(1))
    }
}
