import XCTest
@testable import DictationCore

private struct FakeOnDeviceIntelligence: OnDeviceIntelligenceServicing {
    let isAvailable: Bool
    let response: String

    func rewrite(text: String, instruction: String) async throws -> String {
        guard isAvailable else { throw OnDeviceIntelligenceError.unavailable }
        return response
    }

    func summarize(transcript: String, title: String?) async throws -> MeetingSummary {
        MeetingSummary(overview: response)
    }
}

final class ShapeItRecipesTests: XCTestCase {
    func testShapeSuffixDetectorRecognizesEnglishAndRussianCuesAndStripsCleanly() {
        let enBullets = ShapeSuffixDetector.detect(in: "Ship the release, fix the crash, update docs, as a bullet list.")
        XCTAssertEqual(enBullets.recipe, .bullets)
        XCTAssertEqual(enBullets.cleanedText, "Ship the release, fix the crash, update docs")

        let enActions = ShapeSuffixDetector.detect(in: "Call Alex tomorrow and send the invoice as action items.")
        XCTAssertEqual(enActions.recipe, .actionItems)
        XCTAssertEqual(enActions.cleanedText, "Call Alex tomorrow and send the invoice")

        let enEmail = ShapeSuffixDetector.detect(in: "Thanks for the quick review, we will merge today. As an email.")
        XCTAssertEqual(enEmail.recipe, .email)
        XCTAssertEqual(enEmail.cleanedText, "Thanks for the quick review, we will merge today.")

        let ruBullets = ShapeSuffixDetector.detect(in: "Купить молоко, забрать посылку и позвонить маме как список.")
        XCTAssertEqual(ruBullets.recipe, .bullets)
        XCTAssertEqual(ruBullets.cleanedText, "Купить молоко, забрать посылку и позвонить маме")

        let ruTasks = ShapeSuffixDetector.detect(in: "Проверить билд и отправить релиз как задачи.")
        XCTAssertEqual(ruTasks.recipe, .actionItems)
        XCTAssertEqual(ruTasks.cleanedText, "Проверить билд и отправить релиз")

        // Standalone cue is NOT stripped into empty text
        let standalone = ShapeSuffixDetector.detect(in: "As a bullet list.")
        XCTAssertNil(standalone.recipe)
        XCTAssertEqual(standalone.cleanedText, "As a bullet list.")
    }

    func testWithoutALanguageModelNothingIsOfferedThatWouldDropWhatWasSaid() {
        XCTAssertEqual(ShapeRecipe.offered(withLanguageModel: false), [.bullets, .actionItems, .spec, .email, .post])
        XCTAssertEqual(ShapeRecipe.offered(withLanguageModel: true), ShapeRecipe.builtIn)

        let said = "The room is booked. We meet at ten. Anna brings the contract."
        for recipe in ShapeRecipe.offered(withLanguageModel: false) {
            let shaped = DeterministicRecipeShaper.shape(said, recipe: recipe)
            for words in ["The room is booked", "We meet at ten", "Anna brings the contract"] {
                XCTAssertTrue(shaped.contains(words), "\(recipe.recipeID) lost: \(words)")
            }
        }
        XCTAssertEqual(DeterministicRecipeShaper.shape(said, recipe: .shorten), said)
    }

    func testAListHasOneLineForEachThingSaid() {
        XCTAssertEqual(
            DeterministicRecipeShaper.shape("We ship on Friday. Also, check the tests. And then rest!", recipe: .bullets),
            "- We ship on Friday\n- Check the tests\n- Rest!"
        )
        XCTAssertEqual(
            DeterministicRecipeShaper.shape("Milk, eggs, and bread.", recipe: .bullets),
            "- Milk\n- Eggs\n- Bread"
        )
        XCTAssertEqual(DeterministicRecipeShaper.shape("Молоко, яйца и хлеб", recipe: .bullets), "- Молоко, яйца и хлеб")
        // Two parts are one thought, not a list.
        XCTAssertEqual(DeterministicRecipeShaper.shape("However, I agree.", recipe: .bullets), "- However, I agree")
    }

    func testTasksArePickedByWhatIsToBeDone() {
        XCTAssertEqual(
            DeterministicRecipeShaper.shape(
                "The latest version is out. We need to call Anna. Send the invoice and book the room, then email Petr.",
                recipe: .actionItems
            ),
            "- [ ] We need to call Anna\n- [ ] Send the invoice\n- [ ] Book the room\n- [ ] Email Petr"
        )
        XCTAssertEqual(
            DeterministicRecipeShaper.shape(
                "Это надолго. Надо позвонить Анне и отправить счёт. Встреча прошла хорошо.",
                recipe: .actionItems
            ),
            "- [ ] Надо позвонить Анне\n- [ ] Отправить счёт"
        )
        // Nothing in it is a task: the person asked for tasks, so each thought is one.
        XCTAssertEqual(
            DeterministicRecipeShaper.shape("Milk for Monday. Bread for Tuesday.", recipe: .actionItems),
            "- [ ] Milk for Monday\n- [ ] Bread for Tuesday"
        )
    }

    /// "Ещё" is "also" only before what is to be done. Elsewhere it says how
    /// often, how many or not yet, and a line without it says something else.
    func testOneMoreIsTakenOffOnlyBeforeWhatIsToBeDone() {
        XCTAssertEqual(
            DeterministicRecipeShaper.shape(
                "Ещё раз Петр придёт. Ещё три письма без ответа. Еще не готово. Ещё купи молоко.", recipe: .bullets
            ),
            "- Ещё раз Петр придёт\n- Ещё три письма без ответа\n- Еще не готово\n- Купи молоко"
        )
        XCTAssertEqual(
            DeterministicRecipeShaper.shape(
                "Петр звонил. Ещё раз нужно проверить счёт. Ещё позвони Анне.", recipe: .actionItems
            ),
            "- [ ] Ещё раз нужно проверить счёт\n- [ ] Позвони Анне"
        )
    }

    func testASpecHasNoHeadingsInALanguageThatWasNotSpoken() {
        XCTAssertEqual(
            DeterministicRecipeShaper.shape(
                "Новый экран входа. Сейчас на нём шесть полей. Нужно оставить два.", recipe: .spec
            ),
            "# Новый экран входа\n\n- Сейчас на нём шесть полей\n\n- [ ] Нужно оставить два"
        )
        let long = String(repeating: "very ", count: 20) + "long."
        XCTAssertEqual(DeterministicRecipeShaper.shape(long, recipe: .spec), long)
    }

    func testAnEmailGreetsOnlyInTheLanguageThatWasSpoken() {
        func email(_ text: String) -> String { DeterministicRecipeShaper.shape(text, recipe: .email) }
        XCTAssertEqual(email("The invoice is attached."), "Hi,\n\nThe invoice is attached.\n\nBest,")
        XCTAssertEqual(email("Hi Anna, the invoice is attached."), "Hi Anna, the invoice is attached.\n\nBest,")
        XCTAssertTrue(email("Highlights of the week are attached.").hasPrefix("Hi,\n\nHighlights"))
        XCTAssertEqual(email("Созвон перенесли на завтра."), "Привет,\n\nСозвон перенесли на завтра.\n\nСпасибо,")
        XCTAssertEqual(email("Зустріч перенесли на завтра о третій."), "Зустріч перенесли на завтра о третій.")
        XCTAssertEqual(email("Die Rechnung für März hängt an."), "Die Rechnung für März hängt an.")
    }

    func testShorterLeavesTheTextAloneWithoutAModel() async {
        let shaped = await RambleShaper.shape("One. Two.", recipe: .shorten, intelligence: nil)
        XCTAssertNil(shaped.shaped)
        XCTAssertEqual(shaped.activeText, "One. Two.")
    }

    func testTwoLayerShapedRambleAlwaysPreservesUntouchedOriginalAndFallsBackCleanly() async {
        let original = "We should fix the pre-roll ring buffer. Then we need to ship the release."

        // Unavailable intelligence -> deterministic 0-ms fallback, original untouched
        let offline = await RambleShaper.shape(
            original,
            recipe: .actionItems,
            intelligence: FakeOnDeviceIntelligence(isAvailable: false, response: "")
        )
        XCTAssertEqual(offline.original, original)
        XCTAssertNotNil(offline.shaped)
        XCTAssertEqual(offline.recipeID, "action_items")
        XCTAssertFalse(offline.usedOnDeviceModel)
        XCTAssertTrue(offline.activeText.contains("- [ ] "))

        // Reverting restores original untouched
        let reverted = offline.revertingToOriginal()
        XCTAssertEqual(reverted.original, original)
        XCTAssertNil(reverted.shaped)
        XCTAssertEqual(reverted.activeText, original)

        // Available intelligence -> uses on-device model output while preserving original
        let modelBacked = await RambleShaper.shape(
            original,
            recipe: .bullets,
            intelligence: FakeOnDeviceIntelligence(isAvailable: true, response: "- Fix pre-roll\n- Ship release")
        )
        XCTAssertEqual(modelBacked.original, original)
        XCTAssertEqual(modelBacked.shaped, "- Fix pre-roll\n- Ship release")
        XCTAssertTrue(modelBacked.usedOnDeviceModel)

        let prompt = RambleShaper.buildPrompt(for: original, recipe: .custom(prompt: "Rewrite as a haiku"))
        XCTAssertTrue(prompt.contains("Rewrite as a haiku"))
        XCTAssertTrue(prompt.contains(original))
    }
}
