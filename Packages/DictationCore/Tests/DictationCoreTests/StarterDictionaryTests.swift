import XCTest
@testable import DictationCore

/// Checks on the real output of the model.
///
/// The texts below are not fiction: this is how Parakeet recognized the phrase
/// “You need to make a pull request and run deploy through Sentry”,
/// dictated in Russian. The model writes English words in Cyrillic, and the dictionary
/// exists precisely to return them to their normal appearance.
final class StarterDictionaryTests: XCTestCase {
    func testMixedScriptTermsFromVoiceFive() {
        let pipeline = TextPipeline(replacements: StarterDictionary.developer)
        XCTAssertEqual(pipeline.process("Я открыл pull реквест в GitHub.").text, "Я открыл pull request в GitHub.")
        XCTAssertEqual(pipeline.process("Открой экс-коуд и собери проект.").text, "Открой Xcode и собери проект.")
        XCTAssertEqual(pipeline.process("Открой экскоуд и собери проект.").text, "Открой Xcode и собери проект.")
        XCTAssertEqual(pipeline.process("Пришли реквест.").text, "Пришли реквест.")
    }

    func testFixesRealTranscriptionOfDeveloperSpeech() {
        let pipeline = TextPipeline(replacements: StarterDictionary.developer)

        // Exactly what the model returned during the live run.
        let recognized = "\u{041F}\u{0440}\u{043E}\u{0432}\u{0435}\u{0440}\u{044F}\u{044E} \u{0434}\u{0438}\u{043A}\u{0442}\u{043E}\u{0432}\u{043A}\u{0443}. \u{041D}\u{0443}\u{0436}\u{043D}\u{043E} \u{0441}\u{0434}\u{0435}\u{043B}\u{0430}\u{0442}\u{044C} \u{043F}\u{0443}\u{043B} \u{0440}\u{0435}\u{043A}\u{0432}\u{0435}\u{0441}\u{0442} \u{0438} \u{0437}\u{0430}\u{043F}\u{0443}\u{0441}\u{0442}\u{0438}\u{0442}\u{044C} \u{0434}\u{0435}\u{043F}\u{043B}\u{043E}\u{0439} \u{0447}\u{0435}\u{0440}\u{0435}\u{0437} \u{0446}\u{0435}\u{043D}\u{0442}\u{0440}\u{0438}."

        let output = pipeline.process(recognized)

        XCTAssertEqual(
            output.text,
            "\u{041F}\u{0440}\u{043E}\u{0432}\u{0435}\u{0440}\u{044F}\u{044E} \u{0434}\u{0438}\u{043A}\u{0442}\u{043E}\u{0432}\u{043A}\u{0443}. \u{041D}\u{0443}\u{0436}\u{043D}\u{043E} \u{0441}\u{0434}\u{0435}\u{043B}\u{0430}\u{0442}\u{044C} pull request \u{0438} \u{0437}\u{0430}\u{043F}\u{0443}\u{0441}\u{0442}\u{0438}\u{0442}\u{044C} deploy \u{0447}\u{0435}\u{0440}\u{0435}\u{0437} Sentry."
        )
    }

    /// Product names as the model wrote them in Russian sentences written
    /// for the purpose (see `StarterDictionary.products`), and sentences built
    /// on near words that must stay as said.
    func testProductNamesComeBackInLatinAndNearWordsStay() {
        let pipeline = TextPipeline(replacements: StarterDictionary.developer)
        for (heard, written) in [
            ("\u{0417}\u{0430}\u{0434}\u{0430}\u{0447}\u{0430} \u{0432}\u{0438}\u{0441}\u{0438}\u{0442} \u{0432} \u{0434}\u{0436}\u{0438}\u{0440}\u{0435}.", "\u{0417}\u{0430}\u{0434}\u{0430}\u{0447}\u{0430} \u{0432}\u{0438}\u{0441}\u{0438}\u{0442} \u{0432} Jira."),
            ("\u{041C}\u{043E}\u{0434}\u{0435}\u{043B}\u{044C} \u{043E}\u{0431}\u{0443}\u{0447}\u{0430}\u{0435}\u{0442}\u{0441}\u{044F} \u{043D}\u{0430} \u{043F}\u{0430}\u{0439}\u{0442}\u{043E}\u{0440}\u{0447}\u{0435}.", "\u{041C}\u{043E}\u{0434}\u{0435}\u{043B}\u{044C} \u{043E}\u{0431}\u{0443}\u{0447}\u{0430}\u{0435}\u{0442}\u{0441}\u{044F} \u{043D}\u{0430} PyTorch."),
            ("\u{0421}\u{043E}\u{0437}\u{0434}\u{0430}\u{0439} \u{043E}\u{0442}\u{0434}\u{0435}\u{043B}\u{044C}\u{043D}\u{044B}\u{0439} \u{043A}\u{0430}\u{043D}\u{0430}\u{043B} \u{0432} \u{0421}\u{043B}\u{0430}\u{043A}\u{0435} \u{0434}\u{043B}\u{044F} \u{0440}\u{0435}\u{043B}\u{0438}\u{0437}\u{0430}.", "\u{0421}\u{043E}\u{0437}\u{0434}\u{0430}\u{0439} \u{043E}\u{0442}\u{0434}\u{0435}\u{043B}\u{044C}\u{043D}\u{044B}\u{0439} \u{043A}\u{0430}\u{043D}\u{0430}\u{043B} \u{0432} Slack \u{0434}\u{043B}\u{044F} release."),
            ("\u{0414}\u{0430}\u{0432}\u{0430}\u{0439} \u{0441}\u{043E}\u{0437}\u{0432}\u{043E}\u{043D}\u{0438}\u{043C}\u{0441}\u{044F} \u{0432} \u{0437}\u{0443}\u{043C}\u{0435} \u{0437}\u{0430}\u{0432}\u{0442}\u{0440}\u{0430}.", "\u{0414}\u{0430}\u{0432}\u{0430}\u{0439} \u{0441}\u{043E}\u{0437}\u{0432}\u{043E}\u{043D}\u{0438}\u{043C}\u{0441}\u{044F} \u{0432} Zoom \u{0437}\u{0430}\u{0432}\u{0442}\u{0440}\u{0430}."),
            ("\u{041F}\u{043E}\u{043B}\u{043E}\u{0436}\u{0438} \u{0444}\u{0430}\u{0439}\u{043B} \u{0432} \u{0433}\u{0443}\u{0433}\u{043B} \u{0434}\u{0440}\u{0430}\u{0439}\u{0432}\u{0435}.", "\u{041F}\u{043E}\u{043B}\u{043E}\u{0436}\u{0438} \u{0444}\u{0430}\u{0439}\u{043B} \u{0432} Google Drive."),
            ("\u{042F} \u{0438}\u{0441}\u{043F}\u{043E}\u{043B}\u{044C}\u{0437}\u{0443}\u{044E} \u{0447}\u{0430}\u{0442} GPT \u{043A}\u{0430}\u{0436}\u{0434}\u{044B}\u{0439} \u{0434}\u{0435}\u{043D}\u{044C}.", "\u{042F} \u{0438}\u{0441}\u{043F}\u{043E}\u{043B}\u{044C}\u{0437}\u{0443}\u{044E} ChatGPT \u{043A}\u{0430}\u{0436}\u{0434}\u{044B}\u{0439} \u{0434}\u{0435}\u{043D}\u{044C}."),
        ] {
            XCTAssertEqual(pipeline.process(heard).text, written)
        }
        for sentence in [
            "\u{041E}\u{043D} \u{0441}\u{0435}\u{0433}\u{043E}\u{0434}\u{043D}\u{044F} \u{0441}\u{043B}\u{0430}\u{0431} \u{043F}\u{043E}\u{0441}\u{043B}\u{0435} \u{0431}\u{043E}\u{043B}\u{0435}\u{0437}\u{043D}\u{0438}.",
            "\u{0423} \u{043C}\u{0435}\u{043D}\u{044F} \u{0431}\u{043E}\u{043B}\u{0438}\u{0442} \u{0437}\u{0443}\u{0431}.",
            "\u{0421}\u{0434}\u{0435}\u{043B}\u{0430}\u{0439} \u{0437}\u{0443}\u{043C} \u{043A}\u{0430}\u{043C}\u{0435}\u{0440}\u{044B} \u{043F}\u{043E}\u{0431}\u{043E}\u{043B}\u{044C}\u{0448}\u{0435}.",
            "\u{041D}\u{0430} \u{0441}\u{0442}\u{0430}\u{043D}\u{0446}\u{0438}\u{0438} \u{043E}\u{0441}\u{0442}\u{0430}\u{043D}\u{043E}\u{0432}\u{0438}\u{043B}\u{0438} \u{0440}\u{0435}\u{0430}\u{043A}\u{0442}\u{043E}\u{0440}.",
            "\u{042D}\u{0442}\u{043E} \u{043A}\u{0430}\u{043A}\u{0430}\u{044F}-\u{0442}\u{043E} \u{0444}\u{0438}\u{0433}\u{043D}\u{044F}.",
            "\u{0412} \u{0437}\u{043E}\u{043E}\u{043F}\u{0430}\u{0440}\u{043A}\u{0435} \u{0436}\u{0438}\u{0432}\u{0451}\u{0442} \u{0431}\u{043E}\u{043B}\u{044C}\u{0448}\u{043E}\u{0439} \u{043F}\u{0438}\u{0442}\u{043E}\u{043D}.",
        ] {
            XCTAssertEqual(pipeline.process(sentence).text, sentence)
        }
    }

    func testHandlesBothSpellingsOfPullRequest() {
        let pipeline = TextPipeline(replacements: StarterDictionary.developer)

        // The model can be written together or separately - both options should work.
        XCTAssertEqual(pipeline.process("\u{0437}\u{0430}\u{043A}\u{0438}\u{043D}\u{0443}\u{043B} \u{043F}\u{0443}\u{043B}\u{0440}\u{0435}\u{043A}\u{0432}\u{0435}\u{0441}\u{0442}").text, "\u{0417}\u{0430}\u{043A}\u{0438}\u{043D}\u{0443}\u{043B} pull request")
        XCTAssertEqual(pipeline.process("\u{0437}\u{0430}\u{043A}\u{0438}\u{043D}\u{0443}\u{043B} \u{043F}\u{0443}\u{043B} \u{0440}\u{0435}\u{043A}\u{0432}\u{0435}\u{0441}\u{0442}").text, "\u{0417}\u{0430}\u{043A}\u{0438}\u{043D}\u{0443}\u{043B} pull request")
    }

    /// Parakeet Ultra's own spellings of terms said the Russian way, from the
    /// end-to-end run that first used it (research/model-upgrade-2026-10).
    func testFixesParakeetUltraSpellings() {
        let pipeline = TextPipeline(replacements: StarterDictionary.developer)

        XCTAssertEqual(
            pipeline.process("\u{0412}\u{043A}\u{043B}\u{044E}\u{0447}\u{0438} \u{0444}\u{0438}\u{0447}\u{0435}\u{0440}\u{0444}\u{043B}\u{044D}\u{0433} \u{043D}\u{0430} staging.").text,
            "\u{0412}\u{043A}\u{043B}\u{044E}\u{0447}\u{0438} feature flag \u{043D}\u{0430} staging."
        )
        XCTAssertEqual(
            pipeline.process("\u{0421}\u{0434}\u{0435}\u{043B}\u{0430}\u{0439} commit \u{0432} branch, \u{043F}\u{043E}\u{0442}\u{043E}\u{043C} Rebace \u{0438} Mordge.").text,
            "\u{0421}\u{0434}\u{0435}\u{043B}\u{0430}\u{0439} commit \u{0432} branch, \u{043F}\u{043E}\u{0442}\u{043E}\u{043C} rebase \u{0438} merge."
        )
    }

    func testCommitDecoderErrorRequiresCommitContext() {
        let pipeline = TextPipeline(replacements: StarterDictionary.developer)

        XCTAssertEqual(
            pipeline.process("\u{0441}\u{0434}\u{0435}\u{043B}\u{0430}\u{0439} \u{044D}\u{043C}\u{0438}\u{0442} \u{0432} branch").text,
            "\u{0421}\u{0434}\u{0435}\u{043B}\u{0430}\u{0439} commit \u{0432} branch"
        )
        XCTAssertEqual(
            pipeline.process("\u{044D}\u{043C}\u{0438}\u{0442} \u{0441}\u{043E}\u{0431}\u{044B}\u{0442}\u{0438}\u{0435}").text,
            "\u{042D}\u{043C}\u{0438}\u{0442} \u{0441}\u{043E}\u{0431}\u{044B}\u{0442}\u{0438}\u{0435}"
        )
    }

    func testDoesNotTouchWordsInsideOtherWords() {
        let pipeline = TextPipeline(replacements: StarterDictionary.developer)

        // “api” is in the dictionary, but “april” and “lapi” cannot be touched.
        let output = pipeline.process("\u{0432} \u{0430}\u{043F}\u{0440}\u{0435}\u{043B}\u{0435} \u{043B}\u{0430}\u{043F}\u{0438}\u{0434}\u{0430}\u{0440}\u{043D}\u{043E}")

        XCTAssertEqual(output.text, "\u{0412} \u{0430}\u{043F}\u{0440}\u{0435}\u{043B}\u{0435} \u{043B}\u{0430}\u{043F}\u{0438}\u{0434}\u{0430}\u{0440}\u{043D}\u{043E}")
    }

    func testContainsNoPointlessSelfReplacements() {
        // Replacing a word with itself does nothing, it just clutters the list,
        // which the user then views with their eyes.
        for replacement in StarterDictionary.developer {
            XCTAssertNotEqual(
                replacement.spoken.lowercased(),
                replacement.written.lowercased(),
                "\u{0411}\u{0435}\u{0441}\u{0441}\u{043C}\u{044B}\u{0441}\u{043B}\u{0435}\u{043D}\u{043D}\u{0430}\u{044F} \u{0437}\u{0430}\u{043C}\u{0435}\u{043D}\u{0430}: \(replacement.spoken)"
            )
        }
    }

    func testMissingSkipsWhatUserAlreadyHas() {
        let existing = [
            DictionaryReplacement(spoken: "\u{0434}\u{0435}\u{043F}\u{043B}\u{043E}\u{0439}", written: "\u{0432}\u{044B}\u{043A}\u{0430}\u{0442}\u{043A}\u{0430}"),
        ]

        let missing = StarterDictionary.missing(from: existing)

        // Our replacement is more important than our workpiece - we do not offer a duplicate.
        XCTAssertFalse(missing.contains { $0.spoken.lowercased() == "\u{0434}\u{0435}\u{043F}\u{043B}\u{043E}\u{0439}" })
        XCTAssertTrue(missing.contains { $0.spoken == "\u{043F}\u{0443}\u{043B} \u{0440}\u{0435}\u{043A}\u{0432}\u{0435}\u{0441}\u{0442}" })
    }

    func testEveryEntryIsUsable() {
        for replacement in StarterDictionary.developer {
            XCTAssertFalse(replacement.spoken.trimmingCharacters(in: .whitespaces).isEmpty)
            XCTAssertFalse(replacement.written.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }
}

final class ShortRecordingPolicyTests: XCTestCase {
    func testVeryShortRecordingIsNotWorthTranscribing() {
        // The engine refuses to work with records shorter than 300 ms, but the main thing is not
        // this: the person who pressed and immediately released the key simply changed his mind.
        // Showing him a recognition error is scary out of the blue.
        XCTAssertFalse(DictationDurationPolicy.isWorthTranscribing(duration: 0.1))
        XCTAssertFalse(DictationDurationPolicy.isWorthTranscribing(duration: 0.3))
        XCTAssertTrue(DictationDurationPolicy.isWorthTranscribing(duration: 0.5))
        XCTAssertTrue(DictationDurationPolicy.isWorthTranscribing(duration: 5))
    }
}

/// The sign “do not boost with acoustics” lives in the workpiece data.
final class StarterDictionaryBoostFlagTests: XCTestCase {
    /// Main tripwire of the task.
    ///
    /// The hardcode has been removed from `VocabularyBoost`, and if the sign is not included here,
    /// deploy/Sentry/commit will silently return to acoustics - that is, it will roll back
    /// a measurement that was worth a separate day.
    func testDangerousTermsCarryTheFlagInTheData() {
        let flagged = Set(
            StarterDictionary.developer.filter(\.noAcousticBoost).map(\.written)
        )
        XCTAssertTrue(flagged.isSuperset(of: ["deploy", "Sentry", "commit"]))
    }

    /// Dangerous terms cannot reach acoustics. The two whose phonetic keys are
    /// ordinary Russian words are also exact-only.
    func testEverySpellingOfAFlaggedTermIsFlagged() {
        for term in StarterDictionary.developer where ["deploy", "Sentry", "commit"].contains(term.written) {
            XCTAssertTrue(term.noAcousticBoost, "\(term.spoken) → \(term.written)")
            if ["Sentry", "commit"].contains(term.written) {
                XCTAssertFalse(term.allowsPhoneticMatching, "\(term.spoken) → \(term.written)")
            }
        }
    }

    func testOrdinaryTermsAreStillBoosted() {
        for written in ["Postgres", "Kubernetes", "code review"] {
            XCTAssertTrue(
                StarterDictionary.developer.contains {
                    $0.written == written && !$0.noAcousticBoost
                },
                "\(written) must retain at least one measured acoustic alias"
            )
        }
    }

    /// Dictionaries written before the sign appears are read as “boosts” -
    /// used to solve the list, not the record.
    func testOldDictionariesDecodeWithoutTheFlag() throws {
        let json = """
        {"id":"\(UUID().uuidString)","spoken":"\u{0433}\u{0440}\u{0430}\u{0444}\u{0430}\u{043D}\u{0430}","written":"Grafana"}
        """
        let decoded = try JSONDecoder().decode(DictionaryReplacement.self, from: Data(json.utf8))
        XCTAssertFalse(decoded.noAcousticBoost)
        XCTAssertTrue(decoded.inflects)
        XCTAssertTrue(decoded.allowsPhoneticMatching)
    }

    func testFlagSurvivesRoundTrip() throws {
        let original = DictionaryReplacement(
            spoken: "\u{043A}\u{0430}\u{0441}\u{0441}\u{0430}",
            written: "Kassa",
            inflects: false,
            noAcousticBoost: true,
            allowsPhoneticMatching: false
        )
        let data = try JSONEncoder().encode(original)
        let restored = try JSONDecoder().decode(DictionaryReplacement.self, from: data)
        XCTAssertEqual(restored, original)
    }

    func testMeasuredDecoderRepairsAreExactOnly() throws {
        let repair = try XCTUnwrap(
            StarterDictionary.developer.first { $0.spoken == "\u{043A}\u{043E}\u{0443}\u{0442}\u{0440}\u{0438}\u{0432}\u{044C}\u{044E}" }
        )
        XCTAssertFalse(repair.allowsPhoneticMatching)
        XCTAssertEqual(
            DictionaryReplacements.apply([repair], to: "\u{0421}\u{0434}\u{0435}\u{043B}\u{0430}\u{0439} \u{043A}\u{043E}\u{0443}\u{0442}\u{0440}\u{0438}\u{0432}\u{044C}\u{044E}"),
            "\u{0421}\u{0434}\u{0435}\u{043B}\u{0430}\u{0439} code review"
        )
        XCTAssertEqual(
            DictionaryReplacements.apply([repair], to: "\u{0421}\u{0434}\u{0435}\u{043B}\u{0430}\u{0439} \u{043A}\u{0430}\u{0443}\u{0442}\u{0440}\u{0435}\u{0432}\u{044C}\u{044E}"),
            "\u{0421}\u{0434}\u{0435}\u{043B}\u{0430}\u{0439} \u{043A}\u{0430}\u{0443}\u{0442}\u{0440}\u{0435}\u{0432}\u{044C}\u{044E}"
        )
    }
}
