import Foundation
import XCTest
@testable import DictationCore

/// A whispered take: who writes it when the first recognizer heard nothing, and
/// how long a person waits for the second one.
final class WhisperedTakeTests: XCTestCase {
    private func source(
        russian: String?, english: String?, spoken: Float = 0.1, whispered: Float = 0.4,
        limit: Duration = .seconds(20), after pause: Duration = .zero, answers: Bool = true,
        isEnglish: @escaping @Sendable (String) -> Bool = { _ in true }
    ) -> SecondEarSource {
        var readers: [SecondEar.Language: SecondEarSource.Reader] = [:]
        if let russian { readers[.russian] = { _, _ in russian } }
        if let english { readers[.english] = { _, _ in
            try? await Task.sleep(for: pause)
            return answers ? english : nil
        } }
        var source = SecondEarSource(taught: [], readers: readers, isEnglish: isEnglish)
        source.limit = { _ in limit }
        let steps = (0..<20).map {
            WhisperMode.Step(spokenLong: spoken, whisperedLong: whispered, loudness: Float($0) / 10 - 1, isVoiced: true)
        }
        source.whisperVoice = { _ in LeadingEarSource.Voice(mark: [], lock: [], whisperSteps: steps) }
        return source
    }

    private func heard(
        _ source: SecondEarSource, seconds: Double = 1.6
    ) async -> (text: String, language: SecondEar.Language)? {
        await DictationController.whisperFromSilence(samples: Array(repeating: 0.1, count: Int(seconds * 16_000)), source: source)
            .map { ($0.text, $0.language) }
    }

    func testAYesNeedsSoundAtTheWordWhenOnlyTheFirstReaderHeardIt() async {
        func trySound(
            level: Float, at second: Double, end: Double = 2.6, helper: String? = "", word: String = "yes",
            duration: Int = 1600
        ) async -> SecondHearing.Outcome {
            // A quiet steady floor, a sound at the word or far away from it.
            var samples = [Float](repeating: 0, count: 5 * 16_000)
            let start = Int(second * 16_000)
            for i in samples.indices {
                let amplitude: Float = (start..<(start + duration)).contains(i) ? level : 0.0016
                samples[i] = i.isMultiple(of: 2) ? amplitude : -amplitude
            }
            let source = source(russian: "", english: helper ?? "", answers: helper != nil)
            return await DictationController.hearAgain(SecondHearing(
                text: word, words: [.init(text: word, start: 2, end: end, confidence: 0.86)], samples: samples,
                stretches: [TakeStretch(range: samples.indices, text: word)], early: nil, source: source,
                isLocked: true, pipeline: TextPipeline(), scorer: nil, displaced: false, cleaning: nil
            ))
        }

        for word in ["yes", "да"] {
            let unsupported = await trySound(level: 0.02, at: 4, word: word)
            XCTAssertEqual(unsupported.report?.whisper, .empty)
            XCTAssertNil(unsupported.written)
            XCTAssertEqual(unsupported.report?.answered, true)
            XCTAssertFalse(unsupported.isSomebodyElse)
        }
        let missing = await trySound(level: 0.02, at: 4, helper: nil)
        XCTAssertEqual(missing.report?.whisper, .first)
        XCTAssertEqual(missing.report?.answered, false)
        let lateTiming = await trySound(level: 0.02, at: 1.55)
        XCTAssertEqual(lateTiming.report?.whisper, .first)
        let sustained = await trySound(level: 0.0038, at: 2, end: 3, duration: 16000)
        XCTAssertEqual(sustained.report?.whisper, .first)
        let brief = await trySound(level: 0.02, at: 2.3)
        XCTAssertEqual(brief.report?.whisper, .first)
        XCTAssertFalse(brief.isSomebodyElse)
        let soft = await trySound(level: 0.0038, at: 2.3)
        XCTAssertEqual(soft.report?.whisper, .first)
        let corroborated = await trySound(level: 0.02, at: 4, helper: "Yes.")
        XCTAssertEqual(corroborated.written?.text, "Yes.")
        for end in [Double.nan, Double.infinity, -1, 7] {
            let invalidTime = await trySound(level: 0.02, at: 4, end: end)
            XCTAssertFalse(invalidTime.isSomebodyElse)
        }
    }

    func testAnEnglishWhisperIsWrittenByTheEnglishOne() async {
        let answer = await heard(source(russian: "send the letter tomorow", english: "Send the letter tomorrow."))
        XCTAssertEqual(answer?.text, "Send the letter tomorrow.")
        XCTAssertEqual(answer?.language, .english)
    }

    /// Same strong voice evidence for both languages. The difference is which reader
    /// actually followed that voice. A grammatical answer in another script proves nothing.
    private func wellMatchedWhisper() -> LeadingEarSource.Voice {
        let step = WhisperMode.Step(spokenLong: 0.52, whisperedLong: 0.77, loudness: 0.2, isVoiced: true)
        let steps = Array(repeating: step, count: 20)
        XCTAssertTrue(WhisperMode.assess(hasWhisperedMark: true, steps: steps).isActive)
        return LeadingEarSource.Voice(
            mark: [Float(1)] + Array(repeating: 0, count: 255),
            lock: steps.flatMap { [$0.spokenLong, $0.whisperedLong, $0.loudness, Float(1)] },
            whisperSteps: steps, spokenWholeSimilarity: 0.52
        )
    }

    func testRoomRussianCannotPreemptEnglishThatFollowedTheOwner() async {
        let voice = wellMatchedWhisper()
        let owner = "Please keep the window closed."
        let audio = Array(repeating: Float(0.1), count: 25_600)
        var s = source(russian: "Откройте окно прямо сейчас.", english: "Open the window now.")
        s.whisperVoice = { _ in voice }
        s.leadingEnglish = LeadingEnglishSource(
            voice: s.whisperVoice, hearAhead: { _, _ in },
            read: { _, _, person in
                guard case let .known(found) = person, found == voice else { return nil }
                return owner
            }
        )
        let live = await heard(s)
        let history = await DictationController.taughtWhisper(in: audio, by: s, patience: .seconds(5))
        XCTAssertEqual(live?.language, .english)
        XCTAssertEqual(live?.text, owner)
        XCTAssertEqual(history, owner)
    }

    func testTaughtRussianBlankCannotPromoteRoomEnglishOverOrdinaryOwnerOrIntoHistory() async {
        let voice = wellMatchedWhisper()
        let audio = Array(repeating: Float(0.1), count: 25_600)
        let owner = "Оставьте окно закрытым."
        var s = source(russian: nil, english: "Open the window now.")
        s.whisperVoice = { _ in voice }
        s.leading = LeadingEarSource(voice: { _ in voice }, read: { _, pieces, _ in pieces.map { _ in [] } })
        let recovered = await DictationController.whisperFromSilenceOrOrdinary(
            samples: audio, source: s, transcribeOrdinary: { _ in
                ASRResult(
                    text: owner, words: [
                        .init(text: "Оставьте", start: 0.1, end: 0.5),
                        .init(text: "окно", start: 0.6, end: 0.9),
                        .init(text: "закрытым.", start: 1, end: 1.5),
                    ],
                    audioDuration: 1.6, processingDuration: 0, usedSpeakerConditioning: true
                )
            }
        )
        if case let .ordinary(text, _)? = recovered {
            XCTAssertEqual(text, owner)
        } else {
            XCTFail("Keep the available owner-conditioned reading.")
        }
        // Decline the room answer so History can try its own conditioned decoder.
        let history = await DictationController.taughtWhisper(in: audio, by: s, patience: .seconds(5))
        XCTAssertNil(history)
    }

    func testOnlyAnAvailableEnglishReaderWithAVoiceLessonCanDisplaceRoomRussian() async {
        let voice = wellMatchedWhisper()
        let room = "Завтра позвоните мне."
        for (installed, follows) in [(false, true), (true, false), (true, true)] {
            var s = source(russian: room, english: installed ? "Call tomorrow." : nil)
            s.whisperVoice = { _ in voice }
            s.leadingEnglish = LeadingEnglishSource(
                voice: follows ? s.whisperVoice : nil, hearAhead: { _, _ in },
                read: { _, _, _ in nil }
            )
            // A real owner reader declined. A wrapper without a reader or lesson cannot do so.
            let live = await heard(s)
            XCTAssertEqual(live?.text, installed && follows ? nil : room)
        }
    }

    func testTaughtEnglishStillFollowsATaughtRussianReaderWithLatinWords() async {
        let voice = wellMatchedWhisper()
        var s = source(russian: nil, english: "Call tomorrow.")
        s.whisperVoice = { _ in voice }
        s.leading = LeadingEarSource(voice: { _ in voice }) { _, _, _ in
            [[.init(text: "call tomorrow", start: 0.1, end: 1.2, confidence: 1)]]
        }
        s.leadingEnglish = LeadingEnglishSource(
            voice: s.whisperVoice, hearAhead: { _, _ in },
            read: { _, _, person in
                guard case let .known(found) = person, found == voice else { return nil }
                return "Call on Friday."
            }
        )
        let live = await heard(s)
        XCTAssertEqual(live?.language, .english)
        XCTAssertEqual(live?.text, "Call on Friday.")
    }

    func testARussianWhisperIsWrittenByTheRussianOne() async {
        let answer = await heard(source(russian: "отправь письмо завтра", english: "Send the letter tomorrow."))
        XCTAssertEqual(answer?.text, "отправь письмо завтра")
        XCTAssertEqual(answer?.language, .russian)
    }

    func testTheEnglishOneIsToldThatThereAreWords() async {
        var source = SecondEarSource(
            taught: [], readers: [.english: { _, first in first.isEmpty ? "" : "One more try." }], isEnglish: { _ in true }
        )
        source.limit = { _ in .seconds(20) }
        source.whisperVoice = self.source(russian: nil, english: nil).whisperVoice
        let answer = await heard(source)
        XCTAssertEqual(answer?.text, "One more try.")
    }

    func testAWhisperThatIsHardlyTheOwnersStaysUnwritten() async {
        let answer = await heard(source(russian: "чужой шёпот", english: "A stranger.", spoken: 0.05, whispered: 0.2))
        XCTAssertNil(answer)
    }

    /// Colleagues are as loud as a whisper: the helper is told whose voice to follow,
    /// where it has learned to.
    func testTheEnglishOneIsToldWhoseWhisperItIs() async {
        let heardMarks = MeasurementBox<[[Float]]>()
        heardMarks.set([])
        let nobody: LeadingEarSource.Listener = { _ in nil }
        func leading(knowsVoices: Bool) -> LeadingEnglishSource {
            LeadingEnglishSource(voice: knowsVoices ? nobody : nil, hearAhead: { _, _ in }, read: { _, _, person in
                guard case let .known(voice) = person else { return "Everybody's words." }
                heardMarks.set((heardMarks.get() ?? []) + [voice.mark])
                return "Close the front door."
            })
        }
        var source = source(russian: nil, english: "Everybody's words.")
        let whisperVoice = source.whisperVoice
        source.whisperVoice = { samples in
            await whisperVoice?(samples).map { .init(mark: [0.5], lock: [], whisperSteps: $0.whisperSteps) }
        }
        source.leadingEnglish = leading(knowsVoices: true)
        let silent = await heard(source), first = await written(source)
        XCTAssertEqual(silent?.text, "Close the front door.")
        XCTAssertEqual(first, "Close the front door.")
        XCTAssertEqual(heardMarks.get(), [[0.5], [0.5]])

        // Without that lesson it reads as it always did.
        source.leadingEnglish = leading(knowsVoices: false)
        let anybody = await heard(source)
        XCTAssertEqual(anybody?.text, "Everybody's words.")
    }

    /// The longer part of the helper's work is done while the first one still listens:
    /// for the person, and in the sound as it was recorded, where a cleaner had begun.
    func testAWhisperIsHeardAheadAsItIsRead() async {
        let recorded = [Float](repeating: 0.1, count: 25_600), cleaned = [Float](repeating: 0.05, count: 25_600)
        for (spoken, whispered, isWhisper) in [(Float(0.1), Float(0.6), true), (0.7, 0.3, false)] {
            let heard = MeasurementBox<[Float]>(), marks = MeasurementBox<[Float]>()
            var source = source(russian: nil, english: "Close the front door.", spoken: spoken, whispered: whispered)
            let steps = await source.whisperVoice?(recorded)?.whisperSteps ?? []
            let voice: LeadingEarSource.Listener = { _ in .init(mark: [0.5], lock: [], whisperSteps: steps) }
            source.leadingEnglish = LeadingEnglishSource(voice: voice, hearAhead: { samples, person in
                heard.set(samples)
                if case let .known(voice) = person { marks.set(voice.mark) }
            }, read: { _, _, _ in nil })
            await source.leadingEnglish?.hearAhead(cleaned, recorded: recorded)
            XCTAssertEqual(heard.get(), isWhisper ? recorded : cleaned)
            XCTAssertEqual(marks.get(), isWhisper ? [0.5] : nil)
        }
    }

    /// Nobody writes such a take ahead, but what was heard of it is what the helper needs.
    func testWhatIsHeardAheadOfAWhisperIsKept() async {
        for (spoken, whispered, end) in [(Float(0.1), Float(0.6), "listened to the end"), (0.7, 0.3, "given up")] {
            var source = source(russian: nil, english: "Close the front door.", spoken: spoken, whispered: whispered)
            let became = MeasurementBox<String>(), begun = expectation(description: "begun"), over = expectation(description: "over")
            source.leadingEnglish = LeadingEnglishSource(voice: nil, hearAhead: { _, _ in
                begun.fulfill()
                try? await Task.sleep(for: .milliseconds(300))
                became.set(Task.isCancelled ? "given up" : "listened to the end")
                over.fulfill()
            }, read: { _, _, _ in nil })
            let writing = TakeWriting(source, samples: .init(repeating: 0.1, count: 25_600), early: nil, cleaner: nil)
            writing.reading.hearAhead()
            await fulfillment(of: [begun], timeout: 10)
            writing.begin(ASRResult(text: "close front", words: [], audioDuration: 1.6, processingDuration: 0, usedSpeakerConditioning: true))
            await writing.hasBegun()
            if spoken > whispered { writing.cancel() }
            await fulfillment(of: [over], timeout: 10)
            XCTAssertEqual(became.get(), end)
            writing.cancel()
        }
    }

    /// Speech, loud or soft, goes the way it always went: nobody reads it as a whisper.
    func testOrdinarySpeechIsReadAsBefore() async {
        for (spoken, whispered) in [(Float(0.7), Float(0.3)), (0.45, 0.45), (0.4, 0.46), (0.05, 0.3)] {
            var source = source(russian: nil, english: "Close the front door.", spoken: spoken, whispered: whispered)
            let isWhisper = await DictationController.isWhispered(Array(repeating: 0.1, count: 25_600), by: source)
            XCTAssertFalse(isWhisper)
            let before = await written(source), silent = await heard(source)
            XCTAssertNil(silent)
            let asked = MeasurementBox<Bool>()
            source.leadingEnglish = LeadingEnglishSource(voice: { _ in nil }, hearAhead: { _, _ in }, read: { _, _, person in
                if person != nil { asked.set(true) }
                return "Close the front door."
            })
            let after = await written(source), stillSilent = await heard(source)
            XCTAssertNil(stillSilent)
            XCTAssertEqual(after, before)
            XCTAssertNil(asked.get(), "nobody's marks go to the helper here")
        }
    }

    func testAWhisperIsWaitedForLongerThanAnOrdinaryTake() async {
        let slow = Duration.milliseconds(900), limit = Duration.milliseconds(400)
        let silent = await heard(source(russian: nil, english: "A late whisper.", limit: limit, after: slow))
        XCTAssertEqual(silent?.text, "A late whisper.")

        let whisper = await written(source(russian: nil, english: "Close the front door.", limit: limit, after: slow))
        XCTAssertEqual(whisper, "Close the front door.")

        let ordinary = await written(source(
            russian: nil, english: "Close the front door.", spoken: 0.7, whispered: 0.3, limit: limit, after: slow
        ))
        XCTAssertNil(ordinary)
    }

    func testALongWhisperKeepsEachLockRowAndCannotUseAPartialAnswer() async {
        let step = WhisperMode.Step(spokenLong: 0.1, whisperedLong: 0.4, loudness: 0.2, isVoiced: true)
        let rows = 750
        let lock = (0..<rows).flatMap { row -> [Float] in [Float(row), 0.4, 0.2, 1] }
        let voice = LeadingEarSource.Voice(mark: [1], lock: lock, whisperSteps: Array(repeating: step, count: rows))
        for fail in [false, true] {
            var s = source(russian: nil, english: "Room speech.")
            s.whisperVoice = { _ in voice }
            let next = MeasurementBox<Int>()
            s.leadingEnglish = LeadingEnglishSource(voice: s.whisperVoice, hearAhead: { _, _ in }, read: { sound, _, person in
                let start = next.get() ?? 0
                let end = start + sound.count / LeadingEarSource.step
                guard case let .known(found) = person, found.mark == voice.mark, end <= rows,
                      sound.count <= 35 * 16_000, sound.count.isMultiple(of: LeadingEarSource.step),
                      found.lock == Array(lock[4 * start..<4 * end]), found.whisperSteps.count == end - start
                else { return nil }
                next.set(end)
                if start == 0 { return "Close the door" }
                if fail { return nil }
                return end == rows ? "until tomorrow." : "and leave it closed"
            })
            let response = await written(s, seconds: 60)
            XCTAssertEqual(response, fail ? nil : "Close the door and leave it closed until tomorrow.")
            if fail { XCTAssertGreaterThan(next.get() ?? 0, 0) } else { XCTAssertEqual(next.get(), rows) }
        }
    }

    /// Voice 5.1 hears so little of a whisper that the length doesn't count.
    /// The English reader has a hard input limit even when the whisper lasts a minute.
    func testAWhisperOfAMinuteIsStillTheSecondOnes() async {
        let count = MeasurementBox<Int>()
        var helper = source(russian: nil, english: "unused")
        // The shipping reader refuses anything longer than 35 seconds (SCRIBE_MAX_SAMPLES).
        helper.whisperReaders[.english] = { samples, _ in
            guard samples.count <= 35 * 16_000 else { return nil }
            let start = count.get() ?? 0
            let end = start + samples.count
            count.set(end)
            if start == 0 { return "Close the door" }
            return end == 60 * 16_000 ? "until tomorrow." : "and leave it closed"
        }
        let silent = await heard(helper, seconds: 60)
        XCTAssertEqual(count.get(), 60 * 16_000)
        XCTAssertEqual(silent?.text, "Close the door and leave it closed until tomorrow.")
        count.clear()
        let whisper = await written(helper, seconds: 60)
        XCTAssertEqual(count.get(), 60 * 16_000)
        XCTAssertEqual(whisper, silent?.text)
        let isKnown = await DictationController.isWhispered(
            Array(repeating: 0.1, count: 60 * 16_000), by: source(russian: nil, english: nil)
        )
        XCTAssertTrue(isKnown)
    }

    /// The English one writes English whatever it hears, so a whisper in another
    /// language stays as the first one wrote it.
    func testAWhisperInAnotherLanguageIsNotWrittenInEnglish() async {
        for first in [
            "je voudrais venir demain matin avec toi", "ich komme morgen etwas später nach Hause",
            "mañana llego un poco más tarde", "domani arrivo un po' più tardi",
            // Too short to tell, but English has no such letters.
            "très bien", "schönen Abend", "mañana",
        ] {
            let answer = await written(
                source(russian: nil, english: "I would like to come with you.", isEnglish: { $0.contains("I would") }),
                seconds: 4, text: first
            )
            XCTAssertNil(answer, first)
        }
        // English stays with the English one, also where it is too short to tell.
        for (first, reply) in [("I would come with you to morrow", "I would come with you tomorrow."), ("yes please", "Yes, please.")] {
            let answer = await written(
                source(russian: nil, english: reply, isEnglish: { $0.contains("I would") }), seconds: 4, text: first
            )
            XCTAssertEqual(answer, reply)
        }
    }

    func testEnglishWhisperKeepsTheSignAndLeavesOtherNumbersAlone() async {
        let first = "please call +15550199 today and use code 5678"
        for (reply, wanted) in [
            ("Please call plus 1555 0199 today and use code 5687.", "Please call +1555 0199 today and use code 5687."),
            ("Please call 15550199 today and use code 5678.", "Please call +15550199 today and use code 5678."),
            ("Please call +15550199 today and use code 5678.", "Please call +15550199 today and use code 5678."),
            ("Please call 15550200 today and use code 5678.", "Please call 15550200 today and use code 5678."),
        ] {
            let answer = await written(source(russian: nil, english: reply), seconds: 4, text: first)
            XCTAssertEqual(answer, wanted)
        }
    }

    func testWithoutTimesBothReadersMustSayPlus() async {
        let first = "please call +15550199. after lunch today"
        for (reply, wanted) in [
            ("Please call plus 1555 0199 after lunch today.", "Please call +1555 0199 after lunch today."),
            ("Please call 15550199 after lunch today.", "Please call 15550199 after lunch today."),
            ("Please call plus 15550200 after lunch today.", "Please call plus 15550200 after lunch today."),
        ] {
            let answer = await written(source(russian: nil, english: reply), seconds: 4, text: first, timed: false)
            XCTAssertEqual(answer, wanted)
        }
    }

    /// What the second one writes in place of the first one's words, if it does.
    private func written(
        _ source: SecondEarSource, seconds: Double = 1.6, text: String = "close the door", timed: Bool = true
    ) async -> String? {
        let samples = [Float](repeating: 0.1, count: Int(seconds * 16_000))
        let words = text.split(separator: " ").enumerated().map { place, word in
            ASRResult.Word(text: String(word), start: Double(place) * 0.4, end: Double(place) * 0.4 + 0.3)
        }
        return await DictationController.hearAgain(SecondHearing(
            text: text, words: timed ? words : [], samples: samples,
            stretches: [TakeStretch(range: 0..<samples.count, text: text)], early: nil, source: source,
            isLocked: true, pipeline: TextPipeline(), scorer: nil, displaced: false, cleaning: nil
        )).written?.text
    }

    func testWhisperLeaderCannotRestoreARunawayReadingAfterAnEmptyFirstPass() async {
        let page = (1...80).map { "word\($0)" }.joined(separator: " ")
        let helper = source(russian: nil, english: page)
        let empty = await heard(helper, seconds: 2)
        XCTAssertNil(empty)
        let replacement = await written(helper, seconds: 2, text: "please keep these words")
        XCTAssertNil(replacement)
    }

    func testRussianWhisperInCirclesDoesNotReplaceTheFirstReading() async {
        let circles = String(repeating: "надо вернуться домой сегодня ", count: 6)
        var helper = source(russian: circles, english: nil)
        for taught in [false, true] {
            if taught {
                let voice = wellMatchedWhisper()
                helper.leading = LeadingEarSource(voice: { _ in voice }, read: { _, pieces, _ in
                    pieces.map { _ in circles.split(separator: " ").enumerated().map { index, word in
                        ASRResult.Word(text: String(word), start: Double(index) * 0.4, end: Double(index) * 0.4 + 0.3)
                    } }
                })
            }
            let replacement = await written(helper, seconds: 12, text: "оставьте эти слова на месте")
            XCTAssertNil(replacement)
            let recovery = await heard(helper, seconds: 12)
            XCTAssertNil(recovery)
        }
    }

    /// Few enough words for the time, and the same ones to the end.
    func testAWhisperLeaderThatGoesInCirclesReplacesNothing() async {
        let circles = String(repeating: "please close the door ", count: 6)
        let replacement = await written(source(russian: nil, english: circles), seconds: 12, text: "please keep these words")
        XCTAssertNil(replacement)
    }
}
