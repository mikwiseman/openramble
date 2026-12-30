@testable import DictationCore
import XCTest

/// The names in a message that somebody copied, and nothing else in it.
final class NamesInTextTests: XCTestCase {
    func testTakesTheNamesAndLeavesTheOrdinaryWords() {
        // "mark", "grace" and "will" are words too: on the list they would get a capital where nobody meant a person.
        XCTAssertEqual(NamesInText.names(in: """
        Hi Mark, I'm off soon. Don't worry, We're nearly done with ADMIN and SEC. Before I leave for Porto on Friday I wanted to hand Larkfield over properly. Priyanka has the signed \
        contract and Grace knows the billing history. The person who decides there is Xiomara Quintero.
        Best, Oisin
        """), ["Porto", "Larkfield", "Priyanka", "Quintero", "Oisin"])
        XCTAssertEqual(
            NamesInText.hints(from: "Добрый день! Договор с фирмой Росбанк у Радмилы Чубаровой, сегодня Матвей спросит."),
            ["Росбанк", "Чубаровой", "Росбанка", "Росбанку", "Росбанком", "Росбанке", "Чубарова", "Чубарову", "Чубаровы", "Чубарове", "Чубаров"]
        )
    }

    /// The model writes these by itself. On the list "Ильдар" won over a spoken "Эльдар", and "Moshe" over "Mosaic".
    func testAFirstNameThatEverybodyKnowsStaysOff() {
        XCTAssertEqual(
            NamesInText.names(in: "Звонил Ильдар Тухватуллин, просил Эльмиру и Семёна перезвонить."), ["Тухватуллин"]
        )
        XCTAssertEqual(NamesInText.names(in: "I asked Rachel Brannigan and Hassan about it."), ["Brannigan"])
    }

    /// "The queen" is not Qwen, "can you track my order" not YouTrack, and "your line is now open" not OpenAI.
    func testAProductThatSoundsLikeOrdinaryWordsStaysOff() {
        XCTAssertEqual(
            NamesInText.names(in: "Please have a look at Qwen, YouTrack and OpenAI today, and at SessionStore and order_items."), []
        )
    }

    func testOnlyASentenceIsRead() {
        for text in ["Quintero", "Xiomara Quintero", "correct-Horse-Battery", "https://larkfield.example/a b c d", "Larkfield 4471 12 99 3"] {
            XCTAssertEqual(NamesInText.names(in: text), [], text)
        }
    }

    func testLeavesOutWhatMayBeASecret() {
        for text in [
            "Please use the temporary password below.\nZephyrine",
            "The temporary password is MoonLight, ask Quintero",
            "Привет, вот пароль от почты: Чубарова",
            "Here is the key for the server: API_KEY=Xiomara https://Quintero.example/Oisin oisin@brightwell.example",
            "Use this for the server please: Tr0ub4dor Kx7vQpLm Summer2024 ghp_aBcDeFgH AKIAIOSFODNN ggfTYu DemoToken42",
        ] {
            XCTAssertEqual(NamesInText.names(in: text), [], text)
        }
    }

    /// Only the ordinary words of English and Russian are known. Elsewhere no name is better than a list of nouns.
    func testAnyOtherLanguageGivesNothing() {
        for text in [
            "Der Vertrag ist im Ordner.", "Über den Preis reden wir am Freitag mit dem Leiter der Abteilung.",
            "Merci de me le dire demain, Quintero", "Договір лежить у Радмили, це її справа",
        ] {
            XCTAssertEqual(NamesInText.names(in: text), [], text)
        }
        XCTAssertEqual(NamesInText.names(in: "Договор с фирмой Larkfield лежит на столе"), ["Larkfield"])
    }

    /// A chat that was copied holds the message of a colleague and, below it, what Ramble made of the same name.
    func testANameThatRambleWroteItselfIsNoName() {
        let mistake = "I spoke with Kintaro about the Larkfield account, she signs on Monday."
        let chat = """
        Xiomara Quintero decides about Larkfield.
        I spoke with Kintaro about the
        Larkfield account, she signs on Monday. And one more thing
        """
        XCTAssertEqual(NamesInText.names(in: chat), ["Quintero", "Larkfield", "Kintaro"])
        XCTAssertEqual(
            NamesInText.names(in: chat, writtenByRamble: ["Something else.", mistake]), ["Quintero", "Larkfield"],
            "a colleague wrote Larkfield too"
        )
        XCTAssertEqual(
            NamesInText.names(in: "I spoke with Quintero about it.", writtenByRamble: ["I spoke with Kintaro about it."]),
            ["Quintero"], "corrected by the person, it is theirs"
        )
    }

    func testAListOfNamesEnds() {
        let text = "Caoimhe wants to know it. " + String(repeating: "the contract is ready and somebody has to look at it ", count: 1_000) + "Ask Oisin."
        XCTAssertEqual(NamesInText.names(in: text), ["Caoimhe"])
        let many = (0..<400).map { "Quin" + String(repeating: "a", count: $0 % 20 + 1) + String(repeating: "x", count: $0 / 20 + 1) }
        XCTAssertEqual(NamesInText.hints(from: "Please ask all of these: " + many.joined(separator: ", ")).count, 150)
    }
}
