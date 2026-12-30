import DictationCore
import XCTest

final class WindowDictionaryTests: XCTestCase {
    private func word(_ spoken: String, _ written: String) -> DictionaryReplacement {
        DictionaryReplacement(spoken: spoken, written: written)
    }

    private func text(_ trigger: String, _ expansion: String) -> VoiceSnippet {
        VoiceSnippet(trigger: trigger, expansion: expansion)
    }

    // MARK: Which of the two stores

    func testASpellingIsAWord() {
        let spellings = [
            ("", "Kubernetes"), ("kubernetes", "Kubernetes"), ("post gress", "Postgres"), ("cloud code", "Claude Code"),
            ("node js", "Node.js"), ("sentri", "Sentry"), ("сентри", "Sentry"), ("r s v p", "RSVP"),
            ("new york", "NYC"), ("as soon as possible", "ASAP"),
        ]
        for (said, written) in spellings {
            XCTAssertEqual(DictionaryKind(said: said, written: written), .word, "\(said) → \(written)")
        }
    }

    func testWhatIsWrittenLetterForLetterIsAText() {
        let texts = [
            ("my email", "anna@example.com"), ("my calendar", "https://cal.example.com/anna"),
            ("my address", "12 Rose Street, London"), ("sign off", "Best regards,\nAnna"),
            ("the docs", "docs.example.com/start"), ("home folder", "~/Projects"), ("short thanks", "Thank you."),
        ]
        for (said, written) in texts {
            XCTAssertEqual(DictionaryKind(said: said, written: written), .text, "\(said) → \(written)")
        }
    }

    func testALongTextIsNotMeasuredLetterByLetter() {
        XCTAssertFalse(DictionaryKind.soundsAlike(String(repeating: "a", count: 41), String(repeating: "a", count: 41)))
        XCTAssertFalse(DictionaryKind.soundsAlike("", "a"))
    }

    // MARK: The form

    func testTheFormSaysWhatIsMissing() {
        XCTAssertEqual(DictionaryDraft().advice(words: [], texts: []), .empty)
        XCTAssertEqual(DictionaryDraft(said: "my email").advice(words: [], texts: []), .needsWritten)
        XCTAssertEqual(DictionaryDraft(written: "Best regards,\nAnna").advice(words: [], texts: []), .needsSaid)
        XCTAssertEqual(DictionaryDraft(written: "Kubernetes").advice(words: [], texts: []), .listens)
        XCTAssertEqual(DictionaryDraft(said: " a ", written: " b ").advice(words: [], texts: []), .ready)
    }

    func testTheFormKnowsWhatIsThere() {
        let words = [word("post gress", "Postgres")]
        let texts = [text("my email", "anna@example.com")]
        XCTAssertEqual(DictionaryDraft(said: "Post gress", written: "Postgres").advice(words: words, texts: texts), .isThere)
        XCTAssertEqual(
            DictionaryDraft(said: "post gress", written: "PostgreSQL").advice(words: words, texts: texts),
            .changes(from: "Postgres")
        )
        XCTAssertEqual(
            DictionaryDraft(said: "My email", written: "Gmail").advice(words: words, texts: texts),
            .changes(from: "anna@example.com")
        )
        XCTAssertFalse(DictionaryDraft.Advice.isThere.canAdd)
        XCTAssertTrue(DictionaryDraft.Advice.changes(from: "x").canAdd)
    }

    /// Another way to say a word, or its new spelling, can be somebody else's phrase. The form says so before that goes.
    func testAChangedRowSaysWhatItTakesFromAnother() throws {
        let words = [word("add res", "Adres"), word("Adres", "Adres"), word("cloud", "Claude")]
        let texts = [text("address", "123 Example Street")]
        let row = try XCTUnwrap(DictionaryList(words: words, texts: texts).rows.first { $0.written == "Adres" })
        func advice(_ said: String, _ written: String) -> DictionaryDraft.Advice {
            row.advice(on: DictionaryDraft(said: said, written: written), words: words.filter { !row.has($0) }, texts: texts)
        }
        XCTAssertEqual(advice("add res", "Address"), .changes(from: "123 Example Street"), "the word itself")
        XCTAssertEqual(advice("add res, cloud", "Adres"), .changes(from: "Claude"), "another way to say it")
        XCTAssertEqual(advice("add res, a dress", "Adres"), .ready)
        XCTAssertEqual(advice("", "Adres"), .listens)
        XCTAssertEqual(advice("add res", ""), .needsWritten)
    }

    func testASentenceNamesATextByItsStart() {
        XCTAssertEqual(DictionaryDraft.glimpse("Best regards,\nAnna"), "Best regards, Anna")
        XCTAssertEqual(DictionaryDraft.glimpse("one two three", upTo: 4), "one…")
    }

    // MARK: The list

    func testTheNewestIsFirstAndAWordStaysTogether() {
        let words = [word("post gress", "Postgres"), word("cloud", "Claude"), word("post gray", "Postgres")]
        let list = DictionaryList(words: words, texts: [text("a", "one two three"), text("b", "four five six")])
        XCTAssertEqual(list.rows.map(\.written), ["Postgres", "Claude", "four five six", "one two three"])
        XCTAssertEqual(list.rows[0].said, ["post gress", "post gray"])
        XCTAssertEqual(list.rows[0].parts.count, 2)
        XCTAssertTrue(list.rows[1].parts.isEmpty)
    }

    func testAWordWithOnlyASpellingIsSaidAsItIsWritten() {
        let list = DictionaryList(words: [word("Kubernetes", "Kubernetes")])
        XCTAssertEqual(list.rows[0].said, ["Kubernetes"])
    }

    func testWhatWasJustAddedIsAtTheTop() {
        let words = [word("a", "A1"), word("b", "B1"), word("c", "C1")]
        let list = DictionaryList(words: words, fresh: [DictionaryList.Row.id(ofWord: "A1"), "word gone"])
        XCTAssertEqual(list.rows.map(\.written), ["A1", "C1", "B1"])
        XCTAssertEqual(list.total, 3)
    }

    func testTheSearchIsThereForALongListOnly() {
        let many = (1...21).map { word("said \($0)", "Écrit\($0)") }
        let list = DictionaryList(words: many, query: " ecrit21 ")
        XCTAssertTrue(list.hasSearch)
        XCTAssertEqual(list.rows.map(\.written), ["Écrit21"])
        XCTAssertEqual(DictionaryList(words: many, query: "SAID 7").rows.map(\.written), ["Écrit7"])
        let few = DictionaryList(words: Array(many.prefix(20)), query: "ecrit1")
        XCTAssertFalse(few.hasSearch)
        XCTAssertEqual(few.rows.count, 20, "a query left behind by a longer list hides nothing")
    }

    // MARK: Taken away, and back

    func testWhatWasRemovedComesBackToItsPlace() {
        let words = [word("a", "A1"), word("b", "B1"), word("c", "B1"), word("d", "D1")]
        let row = DictionaryList(words: words).rows.first { $0.written == "B1" }!
        let removal = DictionaryRemoval(row, words: words, texts: [])
        XCTAssertEqual(removal.back(into: [words[0], words[3]]), words)
        let part = DictionaryRemoval(row, only: words[2].id, words: words, texts: [])
        let other = DictionaryList(words: words).rows.first { $0.written == "A1" }!
        XCTAssertFalse(removal.affects(other), "removing a different row keeps the draft in the fields")
        XCTAssertFalse(part.affects(other))
        XCTAssertTrue(part.affects(row))
        XCTAssertEqual(part.words.map(\.entry), [words[2]])
        XCTAssertEqual(part.back(into: [words[0], words[1], words[3]]), words)
    }

    func testWhatWasTaughtAgainMeanwhileStays() {
        let texts = [text("a", "one"), text("b", "two")]
        let removal = DictionaryRemoval(text: texts[1].id, of: texts)
        let again = [texts[0], text("B", "three")]
        XCTAssertEqual(removal.back(into: again), again)
        XCTAssertEqual(removal.back(into: []), [texts[1]])
    }
}

/// The same through the app: both stores, and the way back.
@MainActor
final class WindowDictionaryStoreTests: XCTestCase {
    private var harness: AppHarness!

    override func setUp() async throws { harness = try AppHarness() }
    override func tearDown() async throws { harness.tearDown() }

    func testEachEntryGoesToItsStore() {
        let state = harness.makeState()
        XCTAssertEqual(
            state.addToDictionary(DictionaryDraft(said: "post gress", written: "Postgres")),
            DictionaryList.Row.id(ofWord: "Postgres")
        )
        XCTAssertNotNil(state.addToDictionary(DictionaryDraft(said: "my email", written: "anna@example.com")))
        XCTAssertEqual(state.replacements.map(\.written), ["Postgres"])
        XCTAssertEqual(state.snippets.map(\.expansion), ["anna@example.com"])
    }

    func testAPhraseThatChangesItsKindLeavesTheOtherStore() {
        let state = harness.makeState()
        state.addSnippet(trigger: "my mail", expansion: "anna@example.com")
        XCTAssertNotNil(state.addToDictionary(DictionaryDraft(said: "My mail", written: "Mymail")))
        XCTAssertTrue(state.snippets.isEmpty)
        XCTAssertEqual(state.replacements.map(\.written), ["Mymail"])
        XCTAssertNotNil(state.addToDictionary(DictionaryDraft(said: "my mail", written: "anna@example.com")))
        XCTAssertTrue(state.replacements.isEmpty)
        XCTAssertEqual(state.snippets.map(\.expansion), ["anna@example.com"])
    }

    /// A row that was clicked stands in the two fields, and what is saved takes its place.
    func testAChangedRowTakesThePlaceOfTheOldOne() throws {
        let state = harness.makeState()
        for (said, written) in [("a a", "Aa"), ("", "Postgres"), ("post gress", "Postgres"), ("post gray", "Postgres"), ("c c", "Cc")] {
            state.addDictionaryWord(written: written, heardAs: said)
        }
        func row(_ written: String) throws -> DictionaryList.Row {
            try XCTUnwrap(DictionaryList(words: state.replacements, texts: state.snippets).rows.first { $0.written == written })
        }
        let old = try row("Postgres")
        XCTAssertEqual(old.draft, DictionaryDraft(said: "post gress, post gray", written: "Postgres"))
        let kept = try XCTUnwrap(state.replacements.first { $0.spoken == "post gress" }).id

        // One way to say it goes, another comes, and the word is spelled another way.
        let changed = DictionaryDraft(said: "post gress, post grass", written: "PostgreSQL")
        XCTAssertEqual(state.changeInDictionary(old, to: changed), DictionaryList.Row.id(ofWord: "PostgreSQL"))
        XCTAssertEqual(state.replacements.map(\.spoken), ["a a", "post gress", "post grass", "PostgreSQL", "c c"])
        XCTAssertEqual(state.replacements.map(\.written), ["Aa", "PostgreSQL", "PostgreSQL", "PostgreSQL", "Cc"])
        XCTAssertEqual(state.replacements[1].id, kept)

        // A word that becomes a text goes to the other store, and a text gets another phrase.
        XCTAssertNotNil(state.changeInDictionary(try row("Cc"), to: DictionaryDraft(said: "c c", written: "cc@example.com")))
        XCTAssertFalse(state.replacements.contains { $0.written == "Cc" })
        XCTAssertNotNil(
            state.changeInDictionary(try row("cc@example.com"), to: DictionaryDraft(said: "copy", written: "cc@example.com"))
        )
        XCTAssertEqual(state.snippets.map(\.trigger), ["copy"])
    }

    func testAFormOpenedBeforeAnImportCannotReplaceOrRemoveTheNewWords() throws {
        let state = harness.makeState()
        state.addReplacement(spoken: "alpha", written: "A1")
        state.addSnippet(trigger: "link", expansion: "https://example.com/old")
        let rows = DictionaryList(words: state.replacements, texts: state.snippets).rows
        let word = try XCTUnwrap(rows.first { $0.written == "A1" })
        let text = try XCTUnwrap(rows.first { $0.said == ["link"] })
        state.importDictionary(from: try DictionaryTransfer.export(
            [DictionaryReplacement(spoken: "alpha", written: "A2")],
            snippets: [VoiceSnippet(trigger: "link", expansion: "https://example.com/new")]
        ))

        XCTAssertTrue(word.has(try XCTUnwrap(state.replacements.first)))
        XCTAssertTrue(text.has(try XCTUnwrap(state.snippets.first)))
        for row in [word, text] {
            XCTAssertNil(state.changeInDictionary(row, to: DictionaryDraft(said: "beta", written: row.written)))
            XCTAssertEqual(state.lastNotice?.kind, .warning)
            XCTAssertNil(state.removeFromDictionary(row, only: nil))
        }
        let reopened = harness.makeState()
        XCTAssertEqual(reopened.replacements.map(\.written), ["A2"])
        XCTAssertEqual(reopened.snippets.map(\.expansion), ["https://example.com/new"])
    }

    func testARemovalCanBeTakenBack() {
        let state = harness.makeState()
        for (said, written) in [("a a", "Aa"), ("b b", "Bb"), ("c c", "Cc")] {
            state.addDictionaryWord(written: written, heardAs: said)
        }
        let before = state.replacements
        let removal = DictionaryRemoval(words: [before[1].id], of: before)
        XCTAssertTrue(state.removeFromDictionary(removal))
        XCTAssertEqual(state.replacements.map(\.written), ["Aa", "Cc"])
        XCTAssertTrue(state.putBack(removal))
        XCTAssertEqual(state.replacements, before)
    }

    /// The page keeps Undo until it has worked, and says why it did not.
    func testAnUndoThatFailedSaysWhyAndCanBeTriedAgain() throws {
        let state = harness.makeState()
        state.addDictionaryWord(written: "Aa", heardAs: "a a")
        let before = state.replacements
        let removal = DictionaryRemoval(words: [before[0].id], of: before)
        XCTAssertTrue(state.removeFromDictionary(removal))
        let saved = try XCTUnwrap(harness.defaults.data(forKey: "replacements"))

        // Another program left something that cannot be read.
        harness.defaults.set(Data("junk".utf8), forKey: "replacements")
        state.reloadDictionaryFromStore()
        XCTAssertFalse(state.putBack(removal))
        XCTAssertTrue(state.replacements.isEmpty)
        XCTAssertNotNil(state.dictionaryProblem)
        XCTAssertEqual(state.lastNotice?.message, state.dictionaryProblem?.message)

        harness.defaults.set(saved, forKey: "replacements")
        state.reloadDictionaryFromStore()
        XCTAssertTrue(state.putBack(removal))
        XCTAssertEqual(state.replacements, before)
    }

    /// The two stores are apart: words that cannot be read do not hold back a
    /// text.
    func testATextComesBackWhileTheWordsAreLocked() {
        harness.defaults.set(Data("junk".utf8), forKey: "replacements")
        let state = harness.makeState()
        state.addSnippet(trigger: "my email", expansion: "anna@example.com")
        let before = state.snippets
        let removal = DictionaryRemoval(text: before[0].id, of: before)
        XCTAssertTrue(state.removeFromDictionary(removal))
        XCTAssertTrue(state.putBack(removal))
        XCTAssertEqual(state.snippets, before)
        XCTAssertNotNil(state.dictionaryProblem, "the words stay as they are")
    }

    // MARK: Columns

    /// The arrow and the written words of a row stand under those of the form,
    /// however wide the word on its button is.
    func testTheFormAndTheRowsHaveTheSameColumns() {
        for width: CGFloat in [548, 688, 748] {
            let row = DictionaryColumns.widths(in: width, end: WindowSize.pill)
            for button: CGFloat in [70, 130] {
                let form = DictionaryColumns.widths(in: width, end: button)
                XCTAssertEqual(form.prefix(2), row.prefix(2), "\(width), \(button)")
                XCTAssertEqual(form.reduce(0, +) + 36, width, accuracy: 0.01, "the button ends where the page ends")
                XCTAssertGreaterThan(form[2], 120, "room to write in")
            }
        }
    }
}
