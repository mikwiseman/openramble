import Foundation
import XCTest
@testable import DictationCore

final class WhispersAndLipsTests: XCTestCase {
    private let utc = TimeZone.gmt
    private let noon = Date(timeIntervalSince1970: 1_796_904_000)

    private func take(_ words: Int, whispered: Bool = false, lips: Int? = nil, daysAgo: Double = 0) -> CountedSigns {
        CountedSigns(words: words, isWhispered: whispered, lipWords: lips, date: noon.addingTimeInterval(-daysAgo * 86_400))
    }

    // MARK: - What the lips changed

    func testTheSameWordsAreNoChange() {
        XCTAssertEqual(WordsChanged.count(in: "Meet me at the harbour.", since: "meet me, at the Harbour"), 0)
        XCTAssertEqual(WordsChanged.count(in: "", since: "a word"), 0)
        XCTAssertEqual(WordsChanged.count(in: "", since: ""), 0)
    }

    func testWordsThatAreNewOrOtherOnes() {
        XCTAssertEqual(WordsChanged.count(in: "Meet me at the harbour", since: "Meat me at the arbour"), 2)
        XCTAssertEqual(WordsChanged.count(in: "Please meet me at the harbour today", since: "meet me at the harbour"), 2)
        XCTAssertEqual(WordsChanged.count(in: "meet me", since: "meet me at the harbour"), 0, "a word less is no word of the lips")
        XCTAssertEqual(WordsChanged.count(in: "all of this was read", since: ""), 5)
        XCTAssertEqual(WordsChanged.count(in: "one three two four", since: "one two three four"), 1)
    }

    func testAnHourOfWordsTakesNoLongerThanAMoment() {
        let one = (0..<9_000).map { "word\($0)" }.joined(separator: " ")
        let other = (0..<9_000).map { "name\($0)" }.joined(separator: " ")
        XCTAssertEqual(WordsChanged.count(in: one, since: other), 2_000)
        XCTAssertEqual(WordsChanged.count(in: one, since: one), 0)
    }

    func testATakeAsNumbers() {
        let session = DictationSessionID()
        let seen = TakeSigns(session: session, text: "Meet me at the harbour", withoutLips: "Meat me at the arbour", sawLips: true)
        XCTAssertEqual(seen.counted(at: noon), CountedSigns(words: 5, isWhispered: false, lipWords: 2, date: noon))
        let agreed = TakeSigns(session: session, text: "Meet me", sawLips: true, isWhispered: true)
        XCTAssertEqual(agreed.counted(at: noon), CountedSigns(words: 2, isWhispered: true, lipWords: 0, date: noon))
        let revoked = TakeSigns(session: session, text: "Meet me", withoutLips: "Meat me", sawLips: false)
        XCTAssertNil(revoked.counted(at: noon).lipWords, "a camera that was switched off counts nothing")
    }

    func testOnlyAudioTheCounterNeedsIsKeptWhileWaiting() {
        let maximum = VoiceOfferSignal.maximumAnalysisSamples
        var sound = [Float](repeating: 0, count: maximum + 100)
        sound[0] = 0.1
        let signs = TakeSigns(session: DictationSessionID(), text: "One", samples: sound)
        XCTAssertEqual(signs.samples.count, maximum)
        XCTAssertEqual(signs.samples.first, sound.first)
        let known = TakeSigns(session: DictationSessionID(), text: "Two", isWhispered: true, samples: sound)
        XCTAssertTrue(known.samples.isEmpty)
        XCTAssertTrue(known.counted(at: noon).isWhispered)
    }

    func testAWhisperIsHeardInTheSoundAlone() {
        // Noise that comes and goes as breath does has no pitch.
        var state: UInt32 = 3
        let breath: [Float] = (0..<3 * 16_000).map { index in
            state = state &* 1_664_525 &+ 1_013_904_223
            let loud = 0.5 + 0.5 * sin(Float(index) / 16_000 * 2 * .pi * 3)
            return (Float(state >> 8) / Float(1 << 24) - 0.5) * 0.1 * loud
        }
        let heard = VoiceOfferSignal.soundsWhispered(samples: breath)
        let signs = TakeSigns(session: DictationSessionID(), text: "quiet now", samples: breath)
        XCTAssertEqual(signs.counted(at: noon).isWhispered, heard)
        let hum = (0..<3 * 16_000).map { 0.2 * sin(Float($0) / 16_000 * 2 * .pi * 140) }
        XCTAssertFalse(TakeSigns(session: DictationSessionID(), text: "aloud", samples: hum).counted(at: noon).isWhispered)
    }

    // MARK: - The numbers

    func testAnOrdinaryDictationCountsNothing() {
        var numbers = WhispersAndLips()
        XCTAssertFalse(numbers.add(take(12), id: nil, timeZone: utc))
        XCTAssertFalse(numbers.add(take(0, whispered: true, lips: 0), id: nil, timeZone: utc))
        XCTAssertEqual(numbers, WhispersAndLips())
    }

    func testWhispersByDay() {
        var numbers = WhispersAndLips()
        XCTAssertTrue(numbers.add(take(7, whispered: true), id: UUID(), timeZone: utc))
        XCTAssertTrue(numbers.add(take(5, whispered: true), id: UUID(), timeZone: utc))
        XCTAssertTrue(numbers.add(take(9, whispered: true, daysAgo: 2), id: UUID(), timeZone: utc))
        XCTAssertTrue(numbers.add(take(4, whispered: true, daysAgo: 90), id: UUID(), timeZone: utc))
        XCTAssertEqual(numbers.whisperedTakes, 4)
        XCTAssertEqual(numbers.whisperedWords, 25)
        let days = numbers.whisperedDays(today: noon, timeZone: utc)
        XCTAssertEqual(days.count, SpokenFacts.most)
        XCTAssertEqual(days[55], 12)
        XCTAssertEqual(days[53], 9)
        XCTAssertEqual(days.reduce(0, +), 21, "the one long ago is counted and has no reed")
        XCTAssertEqual(numbers.looks, 0)
    }

    func testCountedSinceIsTheEarliestLocalDayEvenAfterTurningBackTheClock() {
        var numbers = WhispersAndLips()
        for ago in [0.0, 3.0, 1.0] {
            numbers.add(take(7, whispered: true, lips: 1, daysAgo: ago), id: nil, timeZone: utc)
        }
        XCTAssertEqual(numbers.firstLook, "2026-12-07")
        XCTAssertEqual(numbers.firstLook, numbers.whispers.first?.dayKey)
        XCTAssertEqual(numbers.lastLooks.map(\.dayKey), ["2026-12-10", "2026-12-07", "2026-12-09"])
    }

    func testLipsCountTheirWordsAndNoMoreThanThereAre() {
        var numbers = WhispersAndLips()
        let id = UUID()
        numbers.add(take(10, lips: 3), id: id, timeZone: utc)
        numbers.add(take(10, lips: 0), id: nil, timeZone: utc)
        numbers.add(take(2, lips: 9), id: nil, timeZone: utc)
        XCTAssertEqual(numbers.looks, 3)
        XCTAssertEqual(numbers.changedLooks, 2)
        XCTAssertEqual(numbers.changedWords, 5)
        XCTAssertEqual(numbers.lastLooks.map(\.changed), [3, 0, 2])
        XCTAssertEqual(numbers.lastLooks.first?.id, id)
        for _ in 0..<80 { numbers.add(take(6, lips: 1), id: nil, timeZone: utc) }
        XCTAssertEqual(numbers.lastLooks.count, SpokenFacts.most)
        XCTAssertEqual(numbers.changedWords, 85, "what has no reed any more still counts")
    }

    // MARK: - The file

    private func withFile(_ test: (WhispersAndLipsStore) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try test(WhispersAndLipsStore(fileURL: folder.appendingPathComponent(WhispersAndLipsStore.fileName)))
    }

    func testTheNumbersComeBack() throws {
        try withFile { store in
            var numbers = try XCTUnwrap(store.load(), "no file is nothing yet")
            XCTAssertEqual(numbers, WhispersAndLips())
            numbers.add(take(8, whispered: true, lips: 2), id: UUID(), timeZone: utc)
            try store.save(numbers)
            XCTAssertEqual(store.load(), numbers)
            let mode = try FileManager.default.attributesOfItem(atPath: store.fileURL.path)[.posixPermissions] as? Int
            XCTAssertEqual(mode, 0o600)
        }
    }

    func testTheFileHoldsNumbersAndNoWords() throws {
        try withFile { store in
            var numbers = WhispersAndLips()
            let signs = TakeSigns(
                session: DictationSessionID(), text: "lighthouse keeper", withoutLips: "light keeper", sawLips: true,
                isWhispered: true, samples: [0.1, 0.2]
            )
            numbers.add(signs.counted(at: noon), id: UUID(), timeZone: utc)
            try store.save(numbers)
            let text = try String(contentsOf: store.fileURL, encoding: .utf8)
            XCTAssertFalse(text.contains("light"))
            XCTAssertFalse(text.contains("keeper"))
            XCTAssertFalse(text.contains(":\(Int(noon.timeIntervalSince1970))"), "the day is enough, not the minute")
        }
    }

    func testUnsafeCountersAreLeftAlone() throws {
        try withFile { store in
            try store.save(WhispersAndLips())
            for json in [
                #"{"looks":9223372036854775807}"#,
                #"{"changedWords":-1}"#,
                #"{"whispers":[{"dayKey":"2026-12-10","takes":1,"words":9223372036854775807}]}"#,
                #"{"lastLooks":[{"dayKey":"2026-12-10","words":4,"changed":5}]}"#,
            ] {
                let bytes = Data(json.utf8)
                try bytes.write(to: store.fileURL)
                XCTAssertNil(store.load())
                XCTAssertEqual(try LocalFile.read(store.fileURL), bytes)
            }
        }
    }

    func testABrokenFileIsNotTakenForAnEmptyOne() throws {
        try withFile { store in
            try store.save(WhispersAndLips())
            try Data("{\"looks\":".utf8).write(to: store.fileURL)
            XCTAssertNil(store.load())
            try Data("{\"looks\":4}".utf8).write(to: store.fileURL)
            XCTAssertEqual(store.load()?.looks, 4)
        }
    }

    /// The person's own spellings are not what the lips changed.
    func testOnlyTheSentencesWithAndWithoutTheLipsAreCompared() {
        let signs = TakeSigns(
            session: DictationSessionID(), text: "Send it to Lindqvist.", withLips: "send it to lind quist",
            withoutLips: "sent it to lind quist", sawLips: true
        )
        XCTAssertEqual(signs.counted(at: .now).lipWords, 1)
        let unknown = TakeSigns(session: DictationSessionID(), text: "Send it", withLips: "send it", sawLips: true)
        XCTAssertEqual(unknown.counted(at: .now).lipWords, 0)
    }
}
