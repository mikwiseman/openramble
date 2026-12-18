@testable import DictationCore
import XCTest

final class CyrillicLanguageTests: XCTestCase {
    func testTellsRussianFromUkrainianAndBulgarian() {
        for russian in [
            "Встретимся в среду в три?",
            "Объявление в подъезде, съёмка в сверхъизысканном стиле.",
            "«Коммерсантъ» пишет об этом.",
            "Can we meet on Wednesday at three?",
            "",
        ] {
            XCTAssertFalse(CyrillicLanguage.isNotRussian(russian), russian)
        }
        for other in [
            "Можемо зустрітися в середу о третій?",
            "Ще се видим в сряда.",
            "Това е черен котел.",
            "Отиваме към България със кола.",
            "Ў Мінску",
        ] {
            XCTAssertTrue(CyrillicLanguage.isNotRussian(other), other)
        }
    }

    /// The stages that read Russian leave the other languages as they were said.
    func testTheRussianStagesLeaveOtherLanguagesAlone() {
        let pipeline = TextPipeline()
        for text in [
            "Можемо зустрітися в середу о третій?",
            "Това е черен котел за сто двадцять лева.",
            "Купив сто двадцять три яблука, кома, і пішов.",
        ] {
            XCTAssertEqual(pipeline.process(text).text, text)
        }
    }
}
