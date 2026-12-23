import XCTest
@testable import DictationCore

/// A pause in the middle of a sentence is not its end. The broken cases are
/// what Voice 5.1 wrote for real voices with three seconds of quiet put in.
final class FalseStopsTests: XCTestCase {
    func testAStopBeforeASmallWordGoes() {
        for (heard, whole) in [
            (
                "Similar setups were made. which were viewed by all.",
                "Similar setups were made which were viewed by all."
            ),
            ("The enemies' ability. to move grew.", "The enemies' ability to move grew."),
            (
                "Мы обучали на обучающей выборке. но на тесте хуже.",
                "Мы обучали на обучающей выборке, но на тесте хуже."
            ),
            ("Они вышли в 2009. движение до них.", "Они вышли в 2009 движение до них."),
            ("Мы похожи на львов.\u{2029}но и нет.", "Мы похожи на львов, но и нет."),
            ("We should go. and then rest. or not.", "We should go and then rest or not."),
            (
                "Это дом, в. котором жил дед. и который продали.",
                "Это дом, в. котором жил дед и который продали."
            ),
            (
                "Мы не пошли, потому. что шёл дождь. который не кончался.",
                "Мы не пошли, потому что шёл дождь, который не кончался."
            ),
            (
                "Accepted were views on all matters. matters of science.",
                "Accepted were views on all matters of science."
            ),
            ("It was really. really good.", "It was really really good."),
        ] {
            XCTAssertEqual(FalseStops.join(heard), whole)
            XCTAssertEqual(FalseStops.join(whole), whole, "twice is the same as once")
        }
    }

    func testARealEndAndEverythingUnclearStay() {
        for text in [
            "We ship. Then we rest.",
            "We ship.\u{2029}Then we rest.",
            "Готово. Дальше тесты.",
            "Bring apples etc. and call me.",
            "We meet on Tuesday. scratch that. We meet on Wednesday.",
            "We meet on Tuesday. uh, scratch that. We meet on Wednesday.",
            "We meet on Tuesday. no, Wednesday.",
            "Встретимся во вторник. отмени последнее. Встретимся в среду.",
            "Купи молоко. с новой строки. купи хлеб.",
            "Fix the test. send it.",
            "Buy the following. first, milk. second, bread.",
            "Встретимся в три. ой, в четыре.",
            "Купить надо вот что. во-первых, хлеб. во-вторых, сыр.",
            "Купи хлеб, сыр и т. д. потом иди домой. Это 5 тыс. руб. за всё.",
            "At 5 p.m. we start. In the U.S. gymnastics grew.",
            "The c. f. o. and the c. e. o. spoke.",
            "Do this: 1. buy milk 2. call Anna.",
            "It failed. npm install fixed it. iPhone users wait.",
            "Open main. py2 is old.",
            "Look at `a. b` first.",
            "Is it done? yes. Really! no.",
            "Wait... what is this… no.",
            "Das kostet ca. drei Euro bzw. vier.",
            "first sentence. second sentence.",
            "",
            ".",
        ] {
            XCTAssertEqual(FalseStops.join(text), text)
        }
    }

    /// No paragraph and no capital in the middle of a sentence, whatever the
    /// app; a take kept as it was said is left alone.
    func testTheWholePipelineWritesOneSentence() {
        let heard = "Similar setups were made.\u{2029}which were viewed by all."
        let whole = "Similar setups were made which were viewed by all."
        XCTAssertEqual(TextPipeline(mode: .prose, toneProfile: .prose).run(heard).output.text, whole)
        XCTAssertEqual(TextPipeline(mode: .verbatim).run(heard).output.text, whole)
        XCTAssertEqual(
            TextPipeline(mode: .verbatim, toneProfile: .literal).run(heard).output.text,
            "Similar setups were made. which were viewed by all."
        )
    }
}
