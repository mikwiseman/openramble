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

    func testDeterministicRecipeShaperProducesCleanOfflineStructures() {
        let source = "We need to ship v1.4 on Friday. Also check the AudioRoutingPolicy tests. Please email the beta testers with the changelog."

        let bullets = DeterministicRecipeShaper.shape(source, recipe: .bullets)
        XCTAssertTrue(bullets.contains("- We need to ship v1.4 on Friday."))
        XCTAssertTrue(bullets.contains("- Check the AudioRoutingPolicy tests.") || bullets.contains("- check the AudioRoutingPolicy tests."))

        let actions = DeterministicRecipeShaper.shape(source, recipe: .actionItems)
        XCTAssertTrue(actions.contains("- [ ] "))
        XCTAssertTrue(actions.contains("email the beta testers"))

        let email = DeterministicRecipeShaper.shape(source, recipe: .email)
        XCTAssertTrue(email.hasPrefix("Hi,"))
        XCTAssertTrue(email.contains("Best,"))

        let ruEmail = DeterministicRecipeShaper.shape("Нужно перенести созвон на завтра в три часа.", recipe: .email)
        XCTAssertTrue(ruEmail.hasPrefix("Привет,"))

        let spec = DeterministicRecipeShaper.shape(source, recipe: .spec)
        XCTAssertTrue(spec.contains("# Summary"))
        XCTAssertTrue(spec.contains("## "))

        let longText = "First sentence states the main decision clearly. Second sentence gives background context that is optional. Third sentence adds extra filler commentary about yesterday. Fourth sentence says we must deploy tomorrow morning."
        let shortened = DeterministicRecipeShaper.shape(longText, recipe: .shorten)
        XCTAssertLessThan(shortened.count, longText.count)
        XCTAssertTrue(shortened.contains("First sentence"))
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
