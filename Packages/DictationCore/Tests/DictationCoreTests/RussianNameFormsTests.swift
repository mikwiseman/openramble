@testable import DictationCore
import XCTest

final class RussianNameFormsTests: XCTestCase {
    func testANameGetsItsOtherCases() {
        XCTAssertEqual(RussianNameForms.others(of: "Росбанк"), ["Росбанка", "Росбанку", "Росбанком", "Росбанке"])
        XCTAssertEqual(RussianNameForms.others(of: "Чубаров"), ["Чубарова", "Чубарову", "Чубаровым", "Чубарове", "Чубаровой"])
        XCTAssertEqual(RussianNameForms.others(of: "Лебедева"), ["Лебедевой", "Лебедеву", "Лебедевы", "Лебедеве", "Лебедев"])
        XCTAssertEqual(RussianNameForms.others(of: "Тухватуллина").first, "Тухватуллиной")
        XCTAssertEqual(RussianNameForms.others(of: "Гюзель"), ["Гюзеля", "Гюзелю", "Гюзелем", "Гюзеле", "Гюзели"])
        XCTAssertTrue(RussianNameForms.others(of: "Ожегович").contains("Ожеговичем"))
    }

    /// The message may have the name in any case.
    func testAFormLeadsBackToTheName() {
        XCTAssertTrue(RussianNameForms.others(of: "Ильнара").contains("Ильнар"))
        XCTAssertTrue(RussianNameForms.others(of: "Рогозинская").contains("Рогозинской"))
    }

    func testWhatHasNoCasesStaysAlone() {
        for name in ["Загоруйко", "Quintero", "useAuthToken", "Битрикс24", "ВТБ", "Яна", "зендеск", ""] {
            XCTAssertEqual(RussianNameForms.others(of: name), [], name)
        }
    }
}
