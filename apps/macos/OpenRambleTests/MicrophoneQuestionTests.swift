import DictationCore
import XCTest

/// The picture of the microphone question must say what macOS will say.
@MainActor
final class MicrophoneQuestionTests: XCTestCase {
    private let table: [String: Any] = [
        "LocProvenance": 1,
        "en": words("Allow “%@” to access your microphone?", "Allow", "Don’t Allow"),
        "de": words("Darf „%@“ auf dein Mikrofon zugreifen?", "Erlauben", "Nicht erlauben"),
        "pt_BR": words("Permitir que o app %@ acesse o microfone?", "Permitir", "Não Permitir"),
        "he": words("לאפשר גישה של ״%@״ למיקרופון?", "אישור", "סירוב"),
    ]

    nonisolated private static func words(_ question: String, _ allow: String, _ deny: String) -> [String: Any] {
        [
            "REQUEST_ACCESS_SERVICE_kTCCServiceMicrophone": question,
            "REQUEST_ACCESS_ALLOW": allow,
            "REQUEST_ACCESS_DENY": deny,
        ]
    }

    func testItSpeaksTheMacsLanguageNotTheApps() {
        let question = MicrophoneQuestion.system(appName: "OpenRamble", table: table, languages: ["de-DE", "en-DE"])
        XCTAssertEqual(
            question,
            MicrophoneQuestion(
                question: "Darf „OpenRamble“ auf dein Mikrofon zugreifen?",
                allow: "Erlauben",
                deny: "Nicht erlauben",
                isRightToLeft: false
            )
        )
    }

    func testARegionalLanguageFindsItsOwnWords() {
        let question = MicrophoneQuestion.system(appName: "OpenRamble", table: table, languages: ["pt-BR"])
        XCTAssertEqual(question?.allow, "Permitir")
        XCTAssertEqual(question?.question, "Permitir que o app OpenRamble acesse o microfone?")
    }

    /// macOS has no Bulgarian, so a Bulgarian Mac asks in its next language.
    func testALanguageMacOSDoesNotSpeakFallsToTheNextOne() {
        let next = MicrophoneQuestion.system(appName: "OpenRamble", table: table, languages: ["bg-BG", "he-IL"])
        XCTAssertEqual(next?.allow, "אישור")
        let english = MicrophoneQuestion.system(appName: "OpenRamble", table: table, languages: ["bg-BG"])
        XCTAssertEqual(english?.allow, "Allow")
    }

    /// macOS draws its own windows in the Mac's language. A picture of one is
    /// mirrored only when the real one will be, whatever OpenRamble speaks.
    func testThePictureIsMirroredOnlyWhenTheMacIs() {
        XCTAssertEqual(MicrophoneQuestion.system(appName: "OpenRamble", table: table, languages: ["he-IL"])?.isRightToLeft, true)
        XCTAssertEqual(MicrophoneQuestion.system(appName: "OpenRamble", table: table, languages: ["pt-BR", "he"])?.isRightToLeft, false)
        XCTAssertEqual(MicrophoneQuestion.system(appName: "OpenRamble", table: table, languages: ["bg"])?.isRightToLeft, false)
        XCTAssertTrue(MicrophoneQuestion.own(appName: "OpenRamble", language: .hebrew).isRightToLeft)
        XCTAssertFalse(MicrophoneQuestion.own(appName: "OpenRamble", language: .greek).isRightToLeft)
    }

    func testAMacWithoutTheWordsUsesTheAppsOwn() {
        XCTAssertNil(MicrophoneQuestion.system(appName: "OpenRamble", table: nil, languages: ["en"]))
        XCTAssertNil(MicrophoneQuestion.system(appName: "OpenRamble", table: ["en": ["REQUEST_ACCESS_ALLOW": "Allow"]], languages: ["en"]))
        let own = MicrophoneQuestion.own(appName: "OpenRamble", language: .english)
        XCTAssertEqual(own.question, "Allow “OpenRamble” to access your microphone?")
        XCTAssertEqual(own.allow, "Allow")
        XCTAssertEqual(own.deny, "Don’t Allow")
    }

    /// Whatever this Mac says, the picture names the app and both answers.
    func testThisMacsQuestionIsUsable() {
        let question = MicrophoneQuestion.current()
        XCTAssertTrue(question.question.contains("OpenRamble"), question.question)
        XCTAssertFalse(question.allow.isEmpty)
        XCTAssertFalse(question.deny.isEmpty)
        XCTAssertNotEqual(question.allow, question.deny)
    }
}
