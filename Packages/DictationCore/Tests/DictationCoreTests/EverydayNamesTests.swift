import XCTest
@testable import DictationCore

final class EverydayNamesTests: XCTestCase {
    func testAppNamesInProse() {
        let context = DictationContext(useBuiltInPack: true)
        let pipeline = TextPipeline(context: context)
        let heard = "Save it in telegram and on instagram, then check codex on your mac."
        let written = "Save it in Telegram and on Instagram, then check Codex on your Mac."
        XCTAssertEqual(pipeline.process(heard).text, written)
        XCTAssertEqual(pipeline.process(written).text, written)
        XCTAssertEqual(pipeline.process("They sign in with their google account there.").text,
                       "They sign in with their Google account there.")
        XCTAssertEqual(pipeline.process("Это работает на mac и в telegram.").text, "Это работает на Mac и в Telegram.")
        XCTAssertEqual(pipeline.process("Открой ещё telegram.").text, "Открой ещё Telegram.")
        XCTAssertEqual(pipeline.process("Открой еще\u{0308} telegram.").text, "Открой еще\u{0308} Telegram.")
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
        let launch = "Наш проект на product hunt."
        XCTAssertEqual(EverydayNames.capitalize(launch, taught: ["hunt"]), launch)
        XCTAssertEqual(EverydayNames.capitalize(launch, taught: ["product"]), launch)
    }
}
