@testable import DictationCore
import XCTest

/// The names in a message that somebody copied, and nothing else in it.
final class NamesInTextTests: XCTestCase {
    func testTakesTheNamesAndLeavesTheOrdinaryWords() {
        // "mark", "grace" and "will" are words too: on the list they would get a capital where nobody meant a person.
        XCTAssertEqual(NamesInText.extract(from: """
        Hi Mark, before I leave for Porto on Friday I wanted to hand Larkfield over properly. Priyanka has the signed \
        contract and Grace knows the billing history. The person who decides there is Xiomara Quintero.
        Best, Oisin
        """), ["Porto", "Larkfield", "Priyanka", "Quintero", "Oisin"])
        XCTAssertEqual(NamesInText.extract(from: """
        Добрый день! Договор с фирмой Кантемирова у Радмилы Чубаровой. Сегодня Матвей спросит про Битрикс24.
        """), ["Кантемирова", "Чубаровой", "Битрикс24"])
        XCTAssertEqual(
            Set(NamesInText.extract(from: "Please look at SessionStore and order_items in useAuthToken.ts today")),
            ["SessionStore", "order_items", "useAuthToken.ts", "useAuthToken"]
        )
    }

    /// The model writes these by itself. On the list "Ильдар" won over a spoken "Эльдар", and "Moshe" over "Mosaic".
    func testAFirstNameThatEverybodyKnowsStaysOff() {
        XCTAssertEqual(
            NamesInText.extract(from: "Звонил Ильдар Тухватуллин, просил Эльмиру и Семёна перезвонить."), ["Тухватуллин"]
        )
        XCTAssertEqual(NamesInText.extract(from: "I asked Rachel Brannigan and Hassan about it."), ["Brannigan"])
    }

    func testOnlyASentenceIsRead() {
        for text in ["Quintero", "Xiomara Quintero", "correct-Horse-Battery", "https://larkfield.example/a b c d", "Larkfield 4471 12 99 3"] {
            XCTAssertEqual(NamesInText.extract(from: text), [], text)
        }
    }

    func testLeavesOutWhatMayBeASecret() {
        XCTAssertEqual(NamesInText.extract(from: """
        Here is the key for the server: API_KEY=sk_live_Xiomara99 https://Quintero.example/Oisin oisin@brightwell.example
        aB3dE5fG7hJ9kL2m 4f9a1c22be07 token Zx81-44210-9931
        """), [])
    }

    /// German writes every noun with a capital, and its words are not known here: no name is better than a list of nouns.
    func testAGermanMessageGivesNoNouns() {
        XCTAssertEqual(NamesInText.extract(from: """
        Der Vertrag liegt auf dem Tisch und die Rechnung ist im Ordner. Bitte schick mir die Unterlagen \
        für das Treffen am Freitag, damit der Leiter der Abteilung die Zahlen vor dem Gespräch mit dem Kunden prüfen kann.
        """), [])
    }

    /// A chat that was copied holds the message of a colleague and, below it, what Ramble made of the same name.
    func testANameThatRambleWroteItselfIsNoName() {
        let mistake = "I spoke with Kintaro about the Larkfield account, she signs on Monday."
        let chat = """
        Xiomara Quintero decides about Larkfield.
        I spoke with Kintaro about the
        Larkfield account, she signs on Monday. And one more thing
        """
        XCTAssertEqual(NamesInText.extract(from: chat), ["Quintero", "Larkfield", "Kintaro"])
        XCTAssertEqual(
            NamesInText.extract(from: chat, writtenByRamble: ["Something else.", mistake]), ["Quintero", "Larkfield"],
            "a colleague wrote Larkfield too"
        )
        XCTAssertEqual(
            NamesInText.extract(from: "I spoke with Quintero about it.", writtenByRamble: ["I spoke with Kintaro about it."]),
            ["Quintero"], "corrected by the person, it is theirs"
        )
    }

    /// "Your line is now open" is no company, though OpenAI stands in the message.
    func testTheRecognizerGetsNoNameThatIsMadeOfOrdinaryWords() {
        XCTAssertEqual(
            NamesInText.vocabulary(for: ["OpenAI", "SessionStore", "order_items", "maxRetries", "TimelineView.swift", "AppHTTPServer"]), []
        )
        let heard = ["Quintero", "WaiWai", "HepsiPay", "Al-Masri", "ZeynepStore", "Zephyrx.ts"]
        XCTAssertEqual(NamesInText.vocabulary(for: heard), heard)
        XCTAssertEqual(NamesInText.vocabulary(for: ["Quintero", "Росбанк"]), [
            "Quintero", "Росбанк", "Росбанка", "Росбанку", "Росбанком", "Росбанке",
        ])
    }

    func testAListOfNamesEnds() {
        let text = "Caoimhe wants to know it. " + String(repeating: "the contract is ready and somebody has to look at it ", count: 1_000) + "Ask Oisin."
        XCTAssertEqual(NamesInText.extract(from: text), ["Caoimhe"])
        XCTAssertEqual(NamesInText.extract(from: "Please ask Quintero or Brannigan about it", limit: 1), ["Quintero"])
    }
}
