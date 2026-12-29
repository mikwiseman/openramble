import CoreGraphics
import DictationCore
import XCTest

/// The pages of what was said: the line at the top, the ways to read it, the
/// words and when each was said, and the line of the voice.
@MainActor
final class WindowSaidTests: XCTestCase {
    private var language = AppLanguage.english

    override func setUp() async throws {
        language = L10n.shared.language
        L10n.shared.language = .english
    }

    override func tearDown() async throws { L10n.shared.language = language }

    // MARK: - The line at the top

    func testADictationSaysWhenHowLongAndWhere() {
        let now = Date()
        let entry = HistoryEntry(date: now, text: "Hello.", audioFileName: nil, durationSeconds: 21.4, appName: "Claude")
        let line = SaidLine.dictation(entry)
        XCTAssertTrue(line.hasPrefix("Today"), line)
        XCTAssertTrue(line.hasSuffix(" · 21 s · Claude"), line)
        XCTAssertEqual(SaidLine.dictation(HistoryEntry(date: now, text: "Hello.", audioFileName: nil)), SaidLine.when(now))
    }

    func testOnlyANameThatWasWrittenIsKept() {
        XCTAssertNil(NameDraft("Plans").written, "a name from elsewhere stays")
        XCTAssertNil(NameDraft(nil).written)
        var draft = NameDraft("Plans")
        draft.text = "New plans"
        XCTAssertEqual(draft.written, "New plans")
        draft.text = ""
        XCTAssertEqual(draft.written, "", "an emptied name goes")
        draft.text = "Plans"
        XCTAssertNil(draft.written)
    }

    func testARecordingWithoutANameDoesNotSayItsDateTwice() {
        let plain = recording(duration: 125)
        XCTAssertEqual(SaidLine.recording(plain, people: nil, isNote: false), "2 min · Voice note")
        XCTAssertTrue(SaidLine.recording(plain, people: nil, isNote: true).hasSuffix(" · 2 min · Voice note"))
        let named = recording(title: "Pricing", duration: 125)
        XCTAssertTrue(SaidLine.recording(named, people: 3, isNote: false).hasSuffix(" · 2 min · 3 people"))
    }

    // MARK: - The same words another way

    func testOnlyALongTextHasTabs() {
        let short = Array(repeating: "word", count: 25).joined(separator: " ")
        XCTAssertEqual(SaidTab.offered(for: short, shaped: nil, hasLanguageModel: true), [])
        XCTAssertEqual(SaidTab.offered(for: short + " more", shaped: nil, hasLanguageModel: true).first, .said)
        XCTAssertEqual(
            SaidTab.offered(for: short + "\nmore", shaped: nil, hasLanguageModel: false).compactMap(\.recipe),
            [.bullets, .email]
        )
        // A shape must not hide the way back to the words.
        XCTAssertEqual(SaidTab.offered(for: "Two words", shaped: .bullets, hasLanguageModel: false).first, .said)
        XCTAssertEqual(SaidTab.said.title, "Original")
        XCTAssertEqual(SaidTab(.shorten).title, "Shorter")
        XCTAssertEqual(SaidTab(nil), .said)
    }

    /// Eight tabs did not fit on one line in German or Greek. What has no tab
    /// is in the menu beside them, and nothing is in both or in neither.
    func testEveryShapeHasATabOrAPlaceInTheMenu() {
        for hasModel in [true, false] {
            let all = ShapeRecipe.offered(withLanguageModel: hasModel)
            for shaped in all {
                let tabs = SaidTab.offered(for: "Two words", shaped: shaped, hasLanguageModel: hasModel)
                    .compactMap(\.recipe)
                let more = SaidTab.more(shaped: shaped, hasLanguageModel: hasModel)
                XCTAssertEqual(Set((tabs + more).map(\.recipeID)), Set(all.map(\.recipeID)))
                XCTAssertEqual(tabs.count + more.count, all.count)
            }
        }
        XCTAssertEqual(SaidTab.more(shaped: nil, hasLanguageModel: true).map(SaidTab.name), ["Tasks", "Spec", "Post"])
    }

    /// The shape that is read is always a tab: a page shows where it is.
    func testTheShapeThatIsShownHasATab() {
        for shape in [ShapeRecipe.actionItems, .spec, .post] {
            XCTAssertTrue(
                SaidTab.offered(for: "Two words", shaped: shape, hasLanguageModel: false).contains(.shape(shape))
            )
            XCTAssertFalse(SaidTab.more(shaped: shape, hasLanguageModel: false).contains(shape))
        }
    }

    func testARecordingHasOnlyTheTabsThatShowSomething() {
        func tabs(words: Bool = true, summary: Bool = false, can: Bool = false, moments: Int = 0) -> [RecordingTab] {
            RecordingTab.offered(hasWords: words, hasSummary: summary, canSummarize: can, moments: moments, hasNotes: false)
        }
        XCTAssertEqual(tabs(), [])
        XCTAssertEqual(tabs(can: true), [.said, .summary])
        XCTAssertEqual(tabs(words: false, can: true), [])
        XCTAssertEqual(tabs(summary: true, moments: 2), [.said, .summary, .moments])
        XCTAssertEqual(RecordingTab.moments.title(moments: 2), "Bookmarks, 2")
    }

    // MARK: - The words and when each was said

    func testTheWordsOfALineKeepTheirPlaceInTheText() {
        let lines = SpokenLine.all(in: "One  two\n\nthree")
        XCTAssertEqual(lines.map { $0.words.map(\.text) }, [["One", "two"], [], ["three"]])
        XCTAssertEqual(lines.flatMap(\.words).map(\.id), [0, 1, 2])
        XCTAssertEqual(lines.map(\.id), [0, 1, 2])
        // The same count as the one that corrects a word uses.
        for text in ["", "a", " a b\n c  d\n\n", "שלום, לכולם", "tabs\there"] {
            XCTAssertEqual(
                SpokenLine.all(in: text).flatMap(\.words).map(\.text), WordFix.tokens(in: text).map { String($0.text) }
            )
        }
    }

    func testALongParagraphIsCutWhereItsLinesEnd() {
        let paragraphs = SpokenLine.all(in: "aa bbb c\n\ndddddddd ee")
        let widths = paragraphs.flatMap(\.words).map { CGFloat($0.text.count * 10) }
        func lines(_ width: CGFloat) -> [SpokenLine] { SpokenLine.broken(paragraphs, to: width, widths: widths) }
        // What fits exactly stays, and a word wider than the page stands alone.
        XCTAssertEqual(lines(60).map { $0.words.map(\.text) }, [["aa", "bbb", "c"], [], ["dddddddd"], ["ee"]])
        XCTAssertEqual(lines(50).map { $0.words.map(\.text) }, [["aa", "bbb"], ["c"], [], ["dddddddd"], ["ee"]])
        XCTAssertEqual(lines(1_000).map(\.words), paragraphs.map(\.words))
        // Every word keeps its place in the text.
        XCTAssertEqual(lines(50).flatMap(\.words).map(\.id), [0, 1, 2, 3, 4])
        XCTAssertEqual(lines(50).map(\.id), [0, 1, 2, 3, 4])
    }

    func testWordsTakeTheTimesTheyWereHeardAt() {
        let stored = [word("Hello", 0.5, 0.9), word("big", 1, 1.2), word("world", 1.5, 2)]
        let clock = WordClock(text: "Hello, big world.", stored: stored, duration: 3)
        XCTAssertEqual(clock.spans.map(\.lowerBound), [0.5, 1, 1.5])
        XCTAssertEqual(clock.spans.map(\.upperBound), [0.9, 1.2, 2])
    }

    func testACorrectedWordTakesTheTimeBetweenItsNeighbours() {
        let stored = [word("ask", 0, 0.4), word("clod", 0.5, 0.9), word("now", 1, 1.3)]
        let clock = WordClock(text: "Ask Claude now", stored: stored, duration: 2)
        XCTAssertEqual(clock.spans[1], 0.4..<1)
        // Words that were taken out leave no gap in what is counted.
        let shorter = WordClock(text: "Ask now", stored: stored, duration: 2)
        XCTAssertEqual(shorter.spans, [0..<0.4, 1..<1.3])
    }

    func testWithoutTimesTheWordsShareTheSoundByTheirLength() {
        let clock = WordClock(text: "a abc", stored: [], duration: 4)
        XCTAssertEqual(clock.spans, [0..<1, 1..<4])
        XCTAssertEqual(WordClock(text: "", stored: [], duration: 4).spans, [])
        // An unknown length must not trap.
        XCTAssertEqual(WordClock(text: "a b", stored: [], duration: 0).spans, [0..<0, 0..<0])
    }

    func testTheTimesNeverGoBack() {
        let stored = [word("one", 2, 1), word("two", 0.5, 0.6), word("three", 9, 9.5)]
        let clock = WordClock(text: "one two and three four", stored: stored, duration: 5)
        XCTAssertEqual(clock.spans.count, 5)
        for (span, next) in zip(clock.spans, clock.spans.dropFirst()) {
            XCTAssertLessThanOrEqual(span.upperBound, next.lowerBound)
        }
    }

    func testTheWordsThatWereHeardAreCounted() {
        let stored = [word("one", 0, 1), word("two", 1, 2), word("three", 2, 3)]
        let clock = WordClock(text: "one two three", stored: stored, duration: 3)
        XCTAssertEqual(clock.heard(at: -1), 0)
        XCTAssertEqual(clock.heard(at: 0), 1)
        XCTAssertEqual(clock.heard(at: 1.5), 2)
        XCTAssertEqual(clock.heard(at: 60), 3)
        XCTAssertNil(clock.slice(of: 3, duration: 3))
        XCTAssertNotNil(clock.slice(of: 2, duration: 3))
    }

    // MARK: - A conversation

    func testANameStandsOnlyWhereTheVoiceChanges() {
        let talk = Talk([
            said("Hello.", 0, by: .microphone), said("How are you?", 2, by: .microphone), said("Fine.", 4, by: .system),
        ])
        XCTAssertEqual(talk.turns.map { $0.name != nil }, [true, false, true])
        XCTAssertEqual(talk.turns.map(\.isFirst), [true, false, true])
        XCTAssertEqual(talk.turns.map(\.isLast), [false, true, true])
        XCTAssertNil(talk.people, "Nobody knows how many the others are")
        XCTAssertGreaterThanOrEqual(talk.names, 76)
    }

    func testOneVoiceNeedsNoName() {
        let alone = Talk([said("Hello.", 0, by: .microphone), said("Me again.", 3, by: .microphone)])
        XCTAssertEqual(alone.turns.map(\.name), [nil, nil])
        XCTAssertEqual(alone.names, 0)
    }

    func testNobodyIsNamedInAFileUntilItsVoicesAreToldApart() {
        let plain = Talk([said("Hello.", 0, by: .system)], isImported: true)
        XCTAssertEqual(plain.turns.map(\.name), [nil])
        XCTAssertEqual(plain.names, 0)
        let apart = Talk(
            [said("Hello.", 0, by: .system, voice: "speaker_0"), said("Hi.", 2, by: .system, voice: "speaker_1")],
            speakerNames: ["speaker_0": "Dana"], isImported: true
        )
        XCTAssertEqual(apart.turns.first?.name, "Dana")
        XCTAssertEqual(apart.people, 2)
    }

    func testYouAreCountedInACall() {
        let call = [
            said("Hello.", 0, by: .microphone), said("Hi.", 1, by: .system, voice: "a"), said("Hey.", 2, by: .system, voice: "b"),
        ]
        XCTAssertEqual(Talk.people(in: call), 3)
        XCTAssertNil(Talk.people(in: [said("Alone.", 0, by: .microphone, voice: "a")]))
        XCTAssertNil(Talk.people(in: []))
    }

    func testTheWordsThatPlayAreFound() {
        let turns = [said("One.", 0, by: .microphone), said("Two.", 3, by: .system), said("Three.", 10, by: .microphone)]
        let talk = Talk(turns)
        XCTAssertEqual(talk.turn(at: 1), turns[0].id)
        XCTAssertNil(talk.turn(at: 2.5), "Nobody speaks there")
        XCTAssertEqual(talk.turn(at: 3), turns[1].id)
        XCTAssertNil(talk.turn(at: 60))
        XCTAssertNil(Talk().turn(at: 0))
    }

    func testOnlySomethingShortFromOneVoiceIsANote() {
        let note = recording(duration: 3)
        XCTAssertTrue(Talk.isNote(note, people: nil, letters: 60, moments: 0))
        XCTAssertFalse(Talk.isNote(recording(duration: 1_800), people: nil, letters: 0, moments: 0), "Its words are still coming")
        XCTAssertFalse(Talk.isNote(note, people: 2, letters: 60, moments: 0))
        XCTAssertFalse(Talk.isNote(note, people: nil, letters: 5_000, moments: 0))
        XCTAssertFalse(Talk.isNote(note, people: nil, letters: 60, moments: 1))
        XCTAssertFalse(Talk.isNote(recording(title: "Idea", duration: 3), people: nil, letters: 60, moments: 0))
    }

    func testAMomentSaysWhatWasSaidThere() {
        let talk = Talk([said("Ship it on Monday.", 10, by: .microphone)])
        let moments = SaidMoment.all([MomentFlag(offsetSeconds: 11)], in: talk, speakerNames: [:])
        XCTAssertEqual(moments.map(\.words), ["Ship it on Monday."])
        XCTAssertEqual(moments.map(\.time), [11])
        XCTAssertEqual(moments.map(\.line), ["0:11 Ship it on Monday."])
        XCTAssertNil(moments[0].speaker, "There is one voice")
        XCTAssertEqual(SaidMoment.all([MomentFlag(offsetSeconds: 11)], in: Talk(), speakerNames: [:]).map(\.words), [nil])
    }

    // MARK: - The line of a voice

    func testALineIsNeverWiderThanItsRoom() {
        for room in [120.0, 344, 700, 1_600] as [CGFloat] {
            for fills in [true, false] {
                for parts in [1, 12, 60, LineMeasure.across] {
                    let measure = LineMeasure(parts: parts, room: room, fills: fills)
                    XCTAssertLessThanOrEqual(measure.width, room + 0.5)
                    XCTAssertGreaterThan(measure.scale, 0)
                    XCTAssertGreaterThan(measure.count, 0)
                    if fills, parts == LineMeasure.across { XCTAssertEqual(measure.width, room, accuracy: 0.5) }
                    let wind = [UInt8](repeating: 40, count: measure.count)
                    let line = measure.line(of: wind)
                    XCTAssertEqual(line.reeds.count, measure.count)
                    XCTAssertEqual(CGFloat(line.height) * measure.scale, LineMeasure.height, accuracy: 0.5)
                }
            }
        }
    }

    func testAShortDictationIsAShortLine() {
        let measure = LineMeasure(parts: 14, room: 700, fills: false)
        XCTAssertEqual(measure.width, 14 * 9, accuracy: 0.01)
    }

    func testTheLineIsWholeAtRestAndTheClockSaysItsLength() {
        XCTAssertNil(VoicePlace.heard(0, of: 20, isPlaying: false))
        XCTAssertNil(VoicePlace.heard(20, of: 20, isPlaying: false))
        XCTAssertNil(VoicePlace.heard(3, of: 0, isPlaying: true))
        XCTAssertEqual(VoicePlace.heard(0, of: 20, isPlaying: true), 0)
        XCTAssertEqual(VoicePlace.heard(5, of: 20, isPlaying: false), 0.25)
        XCTAssertEqual(VoicePlace.clock(0, of: 20, isPlaying: false), 20)
        XCTAssertEqual(VoicePlace.clock(5, of: 20, isPlaying: false), 5)
        XCTAssertEqual(VoicePlace.clock(25, of: 20, isPlaying: true), 20)
    }

    func testAHandOnTheLineFollowsTheReadingDirection() {
        XCTAssertEqual(VoicePlace.share(at: 25, of: 100, isMirrored: false), 0.25)
        XCTAssertEqual(VoicePlace.share(at: 25, of: 100, isMirrored: true), 0.75)
        XCTAssertEqual(VoicePlace.share(at: -5, of: 100, isMirrored: false), 0)
        XCTAssertEqual(VoicePlace.share(at: 500, of: 100, isMirrored: false), 1)
        XCTAssertEqual(VoicePlace.share(at: 5, of: 0, isMirrored: false), 0)
    }

    func testALongVoiceIsDrawnSeldom() {
        XCTAssertEqual(VoicePlace.pictures(reeds: 170, length: 3_600), 4)
        XCTAssertEqual(VoicePlace.pictures(reeds: 60, length: 10), 30)
        XCTAssertEqual(VoicePlace.pictures(reeds: 60, length: 0), 0)
    }

    func testAVoiceThatIsGoneIsToldFromOneThatIsSilentNow() {
        XCTAssertNil(VoiceTrouble.of(hasFailed: false, length: 0, hasFilm: false))
        XCTAssertEqual(VoiceTrouble.of(hasFailed: true, length: 0, hasFilm: false), .gone)
        XCTAssertEqual(VoiceTrouble.of(hasFailed: true, length: 9, hasFilm: false), .silent)
        XCTAssertNil(VoiceTrouble.of(hasFailed: true, length: 0, hasFilm: true), "The film has the sound")
    }

    func testPeaksBecomeWind() {
        XCTAssertEqual(PeakWind.wind(of: [[1, 1, 0, 0]], parts: 2), [0, 255])
        // The louder side is heard, and -20 dB is forty half decibels.
        XCTAssertEqual(PeakWind.wind(of: [[0.1, 0.1], [0, 0]], parts: 1), [40])
        XCTAssertEqual(PeakWind.wind(of: [[0.5]], parts: 170).count, 1)
        XCTAssertEqual(PeakWind.wind(of: [], parts: 170), [])
        XCTAssertEqual(PeakWind.wind(of: [[], [1]], parts: 170), [])
    }

    // MARK: - Deleting, and words on their way

    func testTheButtonSaysWhatIsDeleted() {
        XCTAssertEqual(SaidDelete.title(dictations: 1, of: 1), "Delete this dictation")
        XCTAssertEqual(SaidDelete.title(dictations: 3, of: 3), "Delete selected dictations")
        XCTAssertEqual(SaidDelete.title(dictations: 0, of: 1), "Move recording to Trash")
        XCTAssertEqual(SaidDelete.title(dictations: 0, of: 2), "Move selected recordings to Trash")
        XCTAssertEqual(SaidDelete.title(dictations: 1, of: 2), "Delete selected items")
    }

    func testARecordingSaysWhyItsWordsAreNotThereYet() {
        let id = UUID()
        func words(
            transcribing: UUID? = nil, delay: LiveDelay? = nil, activity: RecordingImporter.Activity = .init()
        ) -> WordsOnTheWay? {
            WordsOnTheWay.of(id, transcribing: transcribing, delay: delay, activity: activity, isDictating: false)
        }
        XCTAssertNil(words())
        XCTAssertNil(words(transcribing: UUID()))
        XCTAssertNotNil(words(transcribing: id))
        XCTAssertEqual(words(transcribing: id, delay: .stopped)?.canGoOn, true)
        XCTAssertEqual(words(transcribing: id, delay: .speechModel)?.canGoOn, false)
        XCTAssertEqual(words(activity: .init(transcribing: id, fraction: 0.4))?.share, 0.4)
        let waiting = words(activity: .init(waiting: [id]))
        XCTAssertNotNil(waiting)
        XCTAssertNil(waiting?.share)
    }

    func testAThingIsMadeAgainOnlyWhenItChanged() {
        let kept = Kept<String, Int>()
        var made = 0
        for text in ["a", "a", "bb", "bb", "a"] {
            XCTAssertEqual(kept.of(text) { made += 1; return $0.count }, text.count)
        }
        XCTAssertEqual(made, 3)
    }

    // MARK: -

    private func word(_ text: String, _ start: TimeInterval, _ end: TimeInterval) -> WordTimestamp {
        WordTimestamp(text: text, start: start, end: end)
    }

    private func said(
        _ text: String, _ start: TimeInterval, by channel: MeetingChannel, voice: String? = nil
    ) -> MeetingUtterance {
        MeetingUtterance(channel: channel, start: start, end: start + 2, text: text, speakerID: voice)
    }

    private func recording(title: String? = nil, duration: TimeInterval) -> MeetingRecordingMetadata {
        MeetingRecordingMetadata(
            startedAt: Date(timeIntervalSince1970: 1_800_000_000), duration: duration, title: title,
            systemAudio: SystemAudioSummary(wasRequested: false), transcriptionState: .complete
        )
    }
}
