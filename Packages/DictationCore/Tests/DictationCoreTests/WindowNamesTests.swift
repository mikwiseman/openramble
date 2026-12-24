@testable import DictationCore
import XCTest

final class WindowNamesTests: XCTestCase {
    private let letter = [
        WindowPiece(.title, "Re: Handover for the Larkfield account"),
        WindowPiece(.row, "Ngozi Adeyemi"), WindowPiece(.row, "Invoice 4471 is overdue"),
        WindowPiece(.row, "Will Prescott"), WindowPiece(.row, "Lunch on Thursday?"),
        WindowPiece(.text, """
        Hi Mark, before I leave for Porto on Friday I wanted to hand Larkfield over properly. \
        Priyanka has the signed contract and Grace knows the billing history. \
        The person who decides there is Xiomara Quintero.
        """),
        WindowPiece(.text, "Best, Oisin"),
    ]

    func testTakesTheNamesAndLeavesTheOrdinaryWords() {
        let names = Set(WindowNames.extract(from: letter))
        XCTAssertTrue(
            names.isSuperset(of: ["Larkfield", "Ngozi", "Adeyemi", "Prescott", "Priyanka", "Quintero", "Oisin"]),
            "\(names)"
        )
        // "mark", "grace" and "will" are words too: on the list they would get
        // a capital where nobody meant a person.
        XCTAssertTrue(names.isDisjoint(with: ["Mark", "Grace", "Will", "Hi", "Best", "Friday", "Lunch", "Invoice", "The"]), "\(names)")
    }

    /// The model writes these by itself. On the list "Ильдар" won over a spoken
    /// "Эльдар", and "Moshe" over "Mosaic".
    func testAFirstNameThatEverybodyKnowsStaysOff() {
        let names = WindowNames.extract(from: [
            WindowPiece(.row, "Rachel Quintero"), WindowPiece(.row, "Hassan Brannigan"),
            WindowPiece(.text, "Звонил Ильдар Тухватуллин, просил Эльмиру и Семёна перезвонить."),
        ])
        XCTAssertEqual(Set(names), ["Quintero", "Brannigan", "Тухватуллин"])
    }

    /// The chat holds the letter of a colleague and, below it, what Ramble made
    /// of the same name.
    func testANameThatRambleWroteItselfIsNoName() {
        let mistake = "I spoke with Kintaro about the Larkfield account, she signs on Monday."
        let window = [
            WindowPiece(.text, "Xiomara Quintero decides about Larkfield."),
            WindowPiece(.text, "You\n10:42\nI spoke with Kintaro about the\nLarkfield account, she signs on Monday. And one more thing"),
        ]
        XCTAssertTrue(WindowNames.extract(from: window).contains("Kintaro"))
        let names = WindowNames.extract(from: window, writtenByRamble: ["Something else.", mistake])
        XCTAssertEqual(Set(names), ["Quintero", "Larkfield"], "a colleague wrote Larkfield too")
    }

    func testANameThatThePersonCorrectedCounts() {
        let names = WindowNames.extract(
            from: [WindowPiece(.field, "I spoke with Quintero about it.")], writtenByRamble: ["I spoke with Kintaro about it."]
        )
        XCTAssertEqual(names, ["Quintero"])
    }

    func testADictationOfOneNameIsKnownOnlyWhereItStandsAlone() {
        let window = [WindowPiece(.field, "Quintero"), WindowPiece(.text, "Ask Prescott or Quintero today")]
        XCTAssertEqual(WindowNames.extract(from: [window[0]], writtenByRamble: ["Quintero."]), [])
        XCTAssertEqual(Set(WindowNames.extract(from: window, writtenByRamble: ["Quintero."])), ["Prescott", "Quintero"])
    }

    /// "Your line is now open" is no company, though OpenAI stands in the window.
    func testTheRecognizerGetsNoNameThatIsMadeOfOrdinaryWords() {
        XCTAssertEqual(
            WindowNames.vocabulary(for: ["OpenAI", "SessionStore", "order_items", "maxRetries", "TimelineView.swift", "AppHTTPServer"]), []
        )
        let heard = ["Quintero", "WaiWai", "HepsiPay", "Al-Masri", "ZeynepStore", "Zephyrx.ts"]
        XCTAssertEqual(WindowNames.vocabulary(for: heard), heard)
        XCTAssertEqual(WindowNames.vocabulary(for: ["Quintero", "Росбанк"]), [
            "Quintero", "Росбанк", "Росбанка", "Росбанку", "Росбанком", "Росбанке",
        ])
    }

    func testTakesRussianNamesAndLeavesRussianWords() {
        let names = Set(WindowNames.extract(from: [
            WindowPiece(.row, "Радмила Чубарова"),
            WindowPiece(.text, "Добрый день! Договор с фирмой Кантемирова у Гюзель. Сегодня Матвей спросит про Битрикс24."),
        ]))
        XCTAssertTrue(names.isSuperset(of: ["Чубарова", "Кантемирова", "Битрикс24"]), "\(names)")
        XCTAssertTrue(names.isDisjoint(with: ["Добрый", "Договор", "Сегодня"]), "\(names)")
    }

    func testTakesNamesOfCode() {
        let names = Set(WindowNames.extract(from: [
            WindowPiece(.field, "const session = await store.findUnique(userId) // see SessionStore, order_items"),
            WindowPiece(.row, "useAuthToken.ts"),
        ]))
        XCTAssertTrue(
            names.isSuperset(of: ["findUnique", "userId", "SessionStore", "order_items", "useAuthToken.ts", "useAuthToken"]),
            "\(names)"
        )
        XCTAssertFalse(names.contains("const"))
    }

    func testAWindowWithNamesOnlyIsReadAsWell() {
        let people = ["Thandiwe Mokoena", "Caoimhe Brannigan", "Ikenna Obi", "order_items", "billing.ts"]
        let names = WindowNames.extract(from: people.map { WindowPiece(.row, $0) })
        XCTAssertTrue(Set(names).isSuperset(of: ["Thandiwe", "Mokoena", "Caoimhe", "Brannigan", "Ikenna"]), "\(names)")
    }

    /// German writes every noun with a capital, and its words are not known
    /// here: no name is better than a list of nouns.
    func testAGermanWindowGivesNoNouns() {
        let names = WindowNames.extract(from: [WindowPiece(.text, """
        Der Vertrag liegt auf dem Tisch und die Rechnung ist im Ordner. Bitte schick mir die Unterlagen \
        für das Treffen am Freitag, damit der Leiter der Abteilung die Zahlen vor dem Gespräch mit dem Kunden prüfen kann.
        """)])
        XCTAssertEqual(names, [])
    }

    func testLeavesOutWhatMayBeASecret() {
        let names = WindowNames.extract(from: [WindowPiece(.field, """
        API_KEY=sk_live_Xiomara99 https://Quintero.example/Oisin oisin@brightwell.example
        aB3dE5fG7hJ9kL2m 4f9a1c22be07 token Zx81-44210-9931
        """)])
        XCTAssertEqual(names, [])
    }

    func testTheNearestComeFirstAndTheListEnds() {
        let names = WindowNames.extract(from: letter + [WindowPiece(.field, "Thank you, Caoimhe")], limit: 2)
        XCTAssertEqual(names.first, "Caoimhe")
        XCTAssertEqual(names.count, 2)
        XCTAssertEqual(WindowNames.extract(from: letter, limit: 0), [])
    }

    func testALongWindowIsReadOnlyAsFarAsTheLimit() {
        let long = String(repeating: "the contract is ready and somebody has to look at it ", count: 4_000)
        let names = WindowNames.extract(from: [WindowPiece(.text, "Caoimhe. " + long + "Ask Oisin.")])
        XCTAssertEqual(names, ["Oisin"])
    }
}

final class WindowPrivacyTests: XCTestCase {
    private let chrome = "com.google.Chrome"

    func testAPrivateWindowIsToldByTheBrowserInAnyLanguage() {
        XCTAssertFalse(WindowPrivacy.isPrivate(window: "Launch (draft) - Google Chrome", identifier: nil, in: chrome))
        XCTAssertFalse(WindowPrivacy.isPrivate(window: "Launch - Google Chrome - Work", identifier: nil, in: chrome))
        for title in ["Launch - Google Chrome (Incognito)", "Launch - Google Chrome (Инкогнито)", "Launch"] {
            XCTAssertTrue(WindowPrivacy.isPrivate(window: title, identifier: nil, in: chrome), title)
        }
        let safari = "com.apple.Safari", identifier = "SafariWindow?IsSecure=false&UUID=1"
        XCTAssertFalse(WindowPrivacy.isPrivate(window: "Launch", identifier: identifier, toolbar: [], in: safari))
        // Seen on macOS 15: a private window says "IsSecure=false" as well.
        // Only the word beside its first button tells it apart.
        XCTAssertTrue(WindowPrivacy.isPrivate(window: "Start Page, Private Browsing", identifier: identifier, toolbar: ["Private"], in: safari))
        XCTAssertTrue(WindowPrivacy.isPrivate(window: "Launch", identifier: identifier, toolbar: ["Частный доступ"], in: safari))
        XCTAssertTrue(WindowPrivacy.isPrivate(window: "Launch", identifier: identifier, toolbar: nil, in: safari), "no toolbar, no answer")
        XCTAssertTrue(WindowPrivacy.isPrivate(window: "Launch", identifier: "SafariWindow?IsSecure=true&UUID=1", toolbar: [], in: safari))
        XCTAssertTrue(WindowPrivacy.isPrivate(window: "Launch", identifier: nil, toolbar: [], in: safari))
        XCTAssertFalse(WindowPrivacy.isPrivate(window: "Launch", identifier: nil, in: "com.apple.mail"))
    }

    func testPasswordManagersAndRambleItselfAreNeverRead() {
        for bundle in ["com.apple.Passwords", "com.1password.1password", "com.bitwarden.desktop", "is.waiwai.dictation", "is.waiwai.dictation.dev", nil] {
            XCTAssertTrue(WindowPrivacy.isNeverRead(bundle), bundle ?? "no name")
        }
        XCTAssertFalse(WindowPrivacy.isNeverRead("com.apple.mail"))
    }

    func testOnlyBrowsersWithKnownPrivateWindowsAreNamed() {
        XCTAssertNotNil(WindowPrivacy.browser("com.apple.Safari"))
        XCTAssertNil(WindowPrivacy.browser("org.mozilla.firefox"))
    }
}
