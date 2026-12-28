import XCTest

@testable import DictationCore

/// Invented sentences only.
final class EverydayNamesTests: XCTestCase {
    func testANameThatWasSaidGetsItsCapital() {
        for (heard, written) in [
            ("Please save it in telegram and tell me when.", "Please save it in Telegram and tell me when."),
            ("Then check codex, it should be done.", "Then check Codex, it should be done."),
            ("Take the plan from codex and send it with whatsapp.", "Take the plan from Codex and send it with WhatsApp."),
            ("She signs in with her google account there.", "She signs in with her Google account there."),
            ("Test it on ios and mac and then send it.", "Test it on ios and Mac and then send it."),
            ("The version for mac app users is what you need.", "The version for Mac app users is what you need."),
            ("Look at what people write on instagram and reddit.", "Look at what people write on Instagram and Reddit."),
            ("Whatsapp is where they talk.", "WhatsApp is where they talk."),
            ("Our launch on product hunt is next.", "Our launch on Product Hunt is next."),
            ("Это работает на mac и в telegram.", "Это работает на Mac и в Telegram."),
            ("When does the android app come?", "When does the Android app come?"),
            ("Открой ещё telegram.", "Открой ещё Telegram."),
            ("Открой еще\u{0308} telegram.", "Открой еще\u{0308} Telegram."),
        ] {
            XCTAssertEqual(EverydayNames.capitalize(heard), written)
            XCTAssertEqual(EverydayNames.capitalize(written), written, "twice is the same as once")
        }
    }

    func testAnOrdinaryWordStaysSmall() {
        for text in [
            "He sent a telegram from Paris, you know.",
            "The telegram arrived before the letter.",
            "That medieval codex is what the museum shows.",
            "They kept their notes in codex form.",
            "The film is about an android who can dream.",
            "Just google it when you need it.",
            "You could google the address yourself.",
            "I want to google how this works.",
            "We had mac and cheese before the film.",
            "What is the mac address of this printer?",
            "That happens in the mac layer of the network.",
            "Every product hunts for its own people.",
            "Look at github.com/telegram and codex-cli there.",
            "Write to help@telegram.org about this.",
            "Han skickade ett telegram till henne.",
        ] {
            XCTAssertEqual(EverydayNames.capitalize(text), text)
        }
    }

    func testAWordThePersonTaughtInSmallLettersStays() {
        XCTAssertEqual(EverydayNames.capitalize("Take it from codex there.", taught: ["codex"]), "Take it from codex there.")
        XCTAssertEqual(EverydayNames.capitalize("Take it from codex there.", taught: ["the codex board"]), "Take it from codex there.")
        let text = "Наш проект на product hunt."
        XCTAssertEqual(EverydayNames.capitalize(text, taught: ["hunt"]), text)
        XCTAssertEqual(EverydayNames.capitalize(text, taught: ["product"]), text)
    }

    func testATerminalAndWordForWordKeepWhatWasSaid() {
        let heard = "Then open codex and check what it says."
        let known = DictationContext(useBuiltInPack: true)
        let inATerminal = DictationContext(appCategory: .terminal, useBuiltInPack: true)
        XCTAssertEqual(TextPipeline(context: known).process(heard).text, "Then open Codex and check what it says.")
        XCTAssertEqual(TextPipeline(context: inATerminal).process(heard).text, heard)
        XCTAssertEqual(TextPipeline(context: known, toneProfile: .literal).process(heard).text, heard)
    }

    func testOrdinaryWordsAndExplicitSpelling() {
        let context = DictationContext(useBuiltInPack: true)
        let pipeline = TextPipeline(context: context)
        for text in [
            "He sent a telegram from Paris, just google it and make mac and cheese.",
            "That medieval codex is what the museum shows.",
            "What is the mac address of this printer?",
            "They kept their notes in codex form.",
            "The film is about an android who can dream.",
            "Look at codex-cli there.",
        ] {
            XCTAssertEqual(pipeline.process(text).text, text)
        }
        let taught = [DictionaryReplacement(spoken: "codexes", written: "codex")]
        let heard = "Then open codex and check what it says."
        let terminal = DictationContext(appCategory: .terminal, useBuiltInPack: true)
        XCTAssertEqual(TextPipeline(replacements: taught, context: context).process(heard).text, heard)
        XCTAssertEqual(TextPipeline(context: terminal).process(heard).text, heard)
        XCTAssertEqual(TextPipeline(context: context, toneProfile: .literal).process(heard).text, heard)
        XCTAssertEqual(TextPipeline().process(heard).text, heard)
    }
}
