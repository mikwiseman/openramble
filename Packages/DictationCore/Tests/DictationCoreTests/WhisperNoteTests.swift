import XCTest
@testable import DictationCore

/// Which words the note names, where it goes, and how the text looks with it.
final class WhisperNoteTests: XCTestCase {
    /// Words of half a second each, one after the other.
    private func heard(_ text: String) -> [ASRResult.Word] {
        text.split(separator: " ").enumerated().map { at, word in
            ASRResult.Word(text: String(word), start: Double(at) / 2, end: Double(at) / 2 + 0.4)
        }
    }

    /// The sound of `words`, where the ones between the brackets were whispered.
    private func sound(_ marked: String) -> (words: [ASRResult.Word], sound: WhisperedParts) {
        var parts: [ClosedRange<TimeInterval>] = [], start = 0.0, at = 0
        for word in marked.split(separator: " ") {
            if word.hasPrefix("[") { start = Double(at) / 2 - 0.05 }
            if word.hasSuffix("]") { parts.append(start...Double(at) / 2 + 0.45) }
            at += 1
        }
        let words = heard(marked.filter { $0 != "[" && $0 != "]" })
        return (words, WhisperedParts(parts: parts, isWhole: false))
    }

    private func quotes(_ marked: String, in text: String) -> [String]? {
        let take = sound(marked)
        return WhisperNote(text: text, words: take.words, sound: take.sound)?.quotes
    }

    func testAWhisperedPartIsQuotedAsItStandsInTheText() {
        XCTAssertEqual(
            quotes("Write a caption. [My toes are still numb.] It was cold.", in: "Write a caption. My toes are still numb. It was cold."),
            ["My toes are still numb"]
        )
        // The text was cleaned: fillers are gone, a number became a figure, a name got its capital.
        XCTAssertEqual(
            quotes("so um we need [uh twenty five euros for anna right?] and then we go", in: "So we need 25 euros for Anna, right? And then we go."),
            ["25 euros for Anna, right?"]
        )
        XCTAssertEqual(quotes("Я дома. [всё ещё холодно] Пока.", in: "Я дома. Все еще холодно. Пока."), ["Все еще холодно"])
        XCTAssertEqual(quotes("ask [dot net people…] then go", in: "Ask .NET people… Then go."), [".NET people"])
        // Over the end of a line the quote goes on, and the sign of a list is no word.
        XCTAssertEqual(quotes("Buy [milk and eggs] today", in: "Buy\n- milk and\n- eggs\n\ntoday"), ["milk and eggs"])
    }

    func testSeveralPartsAreNamedInTheirOrder() {
        XCTAssertEqual(
            quotes("one two [three four] five [six seven] eight", in: "One two, three four. Five six seven, eight."), ["three four", "six seven"]
        )
        // A pause inside a whisper makes two parts of the sound and one of the words.
        XCTAssertEqual(quotes("one [two three] [four five] six", in: "One two three four five six."), ["two three four five"])
    }

    /// A note that names the wrong words is worse than none.
    func testWhereTheWordsCannotBeMatchedNothingIsSaid() {
        let take = sound("one two [three four] five")
        XCTAssertNil(WhisperNote(text: "Eins zwei drei vier fünf.", words: take.words, sound: take.sound), "another text altogether")
        XCTAssertNil(WhisperNote(text: "One two three four five.", words: [], sound: take.sound), "no times")
        XCTAssertNil(WhisperNote(text: "", words: take.words, sound: take.sound))
        XCTAssertNil(quotes("one two three", in: "One two three."), "nothing was whispered")
        let between = WhisperedParts(parts: [0.42...0.48], isWhole: false)
        XCTAssertNil(WhisperNote(text: "One two", words: heard("one two"), sound: between), "a whisper without a word")
        // The new word may stand for the spoken one or for the whispered one.
        XCTAssertNil(quotes("we use open [ai for this] now", in: "We use OpenAI for this now."))
        // One of two parts can't be found: the other one alone would say that it was the only one.
        XCTAssertNil(quotes("one [two three] four open [ai] five", in: "One two three four OpenAI five."))
        // What the cleaning took out has nothing to be quoted.
        XCTAssertNil(quotes("one two [um] three", in: "One two three."))
        let broken = [ASRResult.Word(text: "one", start: 0, end: .nan), ASRResult.Word(text: "two", start: 0.5, end: 0.9)]
        XCTAssertNil(WhisperNote(text: "One two", words: broken, sound: WhisperedParts(parts: [0.4...1], isWhole: false)))
    }

    func testAWhisperFromBeginningToEndIsNamedShortly() throws {
        func whole(_ text: String, isWhole: Bool = true) throws -> WhisperNote {
            let words = heard(text)
            return try XCTUnwrap(WhisperNote(
                text: text, words: words, sound: WhisperedParts(parts: [0...Double(words.count)], isWhole: isWhole)
            ))
        }
        let short = try whole("My toes are still numb.")
        XCTAssertEqual(short.quotes, ["My toes are still numb"])
        XCTAssertTrue(short.isWhole)
        // A long one stands right above the line already.
        XCTAssertEqual(
            try whole("a1 a2 a3 a4 a5 b1 b2 b3 c1 c2 c3 c4 c5.").quotes, ["a1 a2 a3 a4 a5 … c1 c2 c3 c4 c5"]
        )
        // A cough in an ordinary voice, and every word whispered.
        XCTAssertTrue(try whole("My toes are still numb.", isWhole: false).isWhole)
        XCTAssertFalse(try XCTUnwrap(WhisperNote(
            text: "one two", words: heard("one two"), sound: WhisperedParts(parts: [0.45...1], isWhole: false)
        )).isWhole)
    }

    func testTheWordsStayAsTheyAreAndTheNextOnesBeginBelowTheNote() {
        func text(_ words: String, _ app: String) -> String { WhisperNote.text(words, with: "↳ x", in: self.app(app)) }
        let chat = "com.anthropic.claudefordesktop"
        XCTAssertEqual(text("It was cold.", chat), "It was cold.\n↳ x\n")
        XCTAssertEqual(text("It was cold. ", chat), "It was cold. \n↳ x\n")
        XCTAssertEqual(text("It was cold.\n", chat), "It was cold.\n↳ x\n")
        // An editor may have its terminal in front, where a line break runs what stands before it.
        for editor in ["com.todesktop.230313mzl4w4u92", "com.google.antigravity", "com.openai.codex"] {
            XCTAssertEqual(text("rm old.txt", editor), "rm old.txt ↳ x ")
            XCTAssertEqual(text("rm old.txt ", editor), "rm old.txt ↳ x ")
        }
    }

    /// The matching runs right before the words go in, so a dictation of a quarter of an hour goes without.
    func testAVeryLongDictationIsNotMatched() {
        func note(words count: Int) -> WhisperNote? {
            let text = (0..<count).map { "w\($0 % 700)" }.joined(separator: " ")
            return WhisperNote(text: text, words: heard(text), sound: WhisperedParts(parts: [99.9...100.9], isWhole: false))
        }
        XCTAssertEqual(note(words: WhisperNote.mostWords)?.quotes, ["w200 w201"])
        XCTAssertNil(note(words: WhisperNote.mostWords + 1))
    }

    // MARK: - Where it goes

    private func app(_ identifier: String?) -> TargetApplication {
        TargetApplication(bundleIdentifier: identifier, processIdentifier: 7, localizedName: nil)
    }

    func testNobodyGetsANoteBeforeTheyWerePicked() {
        var policy = WhisperNotePolicy()
        for app in WhisperNotePolicy.apps { XCTAssertFalse(policy.isEnabled(for: self.app(app.bundleIdentifier)), app.displayName) }
        policy.setEnabled(true, forBundleIdentifier: "com.anthropic.claudefordesktop")
        XCTAssertTrue(policy.isEnabled(for: app("com.anthropic.ClaudeForDesktop")), "capitals don't matter")
        XCTAssertFalse(policy.isEnabled(for: app("com.openai.chat")))
        policy.setEnabled(false, forBundleIdentifier: "com.anthropic.claudefordesktop")
        XCTAssertEqual(policy, WhisperNotePolicy())
        policy.setEnabled(true, forBundleIdentifier: "com.openai.chat")
        XCTAssertTrue(policy.isEnabled(for: app("com.openai.codex")), "the ChatGPT of today")
    }

    /// Mail, chats, notes, browsers, office apps and unknown ones, even if they are in the stored list.
    func testOnlyAnAppFromTheListCanGetOne() throws {
        let others = [
            "com.apple.mail", "com.tinyspeck.slackmacgap", "ru.keepcoder.telegram", "com.apple.Notes", "com.google.chrome",
            "com.microsoft.word", "com.apple.terminal", "com.microsoft.vscode", "who.knows",
        ]
        var policy = WhisperNotePolicy(bundleIdentifiers: Set(others + ["com.openai.chat"]))
        for other in others {
            policy.setEnabled(true, forBundleIdentifier: other)
            XCTAssertFalse(policy.isEnabled(for: app(other)), other)
        }
        let stored = Data(#"{"bundleIdentifiers":["com.apple.mail","com.openai.chat"]}"#.utf8)
        let read = try JSONDecoder().decode(WhisperNotePolicy.self, from: stored)
        XCTAssertFalse(read.isEnabled(for: app("com.apple.mail")))
        XCTAssertEqual(read.bundleIdentifiers, ["com.openai.chat"])
        XCTAssertEqual(try JSONDecoder().decode(WhisperNotePolicy.self, from: JSONEncoder().encode(read)), read)
        XCTAssertFalse(read.isEnabled(for: nil))
        XCTAssertFalse(read.isEnabled(for: app(nil)))
        // Somebody who asked aloud takes the words themselves: nothing is pasted there.
        var asker = app("com.openai.chat")
        asker.takesWords = { _ in }
        XCTAssertFalse(read.isEnabled(for: asker))
    }

    // MARK: - A quiet office

    func testOnlyTheFirstOfSeveralWholeWhispersIsNews() {
        let desk = TakeMicrophone(kind: .builtIn, sampleRate: 48_000)
        let start = ContinuousClock.now
        func at(_ minutes: Double) -> ContinuousClock.Instant { start + .seconds(minutes * 60) }
        var streak = WhisperStreak()
        XCTAssertFalse(streak.isInOne(at: at(0), on: desk))
        streak.landed(isWhole: true, at: at(0), on: desk)
        XCTAssertTrue(streak.isInOne(at: at(5), on: desk), "the second")
        streak.landed(isWhole: true, at: at(4), on: desk)
        XCTAssertTrue(streak.isInOne(at: at(8.9), on: desk), "the third, five minutes after the second")
        XCTAssertFalse(streak.isInOne(at: at(9.1), on: desk), "later")
        XCTAssertFalse(streak.isInOne(at: at(5), on: TakeMicrophone(kind: .bluetooth, sampleRate: 24_000)), "another microphone")
        streak.landed(isWhole: false, at: at(5), on: desk)
        XCTAssertFalse(streak.isInOne(at: at(5.1), on: desk), "an ordinary one lay between")
    }
}
