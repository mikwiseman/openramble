import DictationCore
@testable import OpenRamble
import SwiftUI
import UIKit
import XCTest

/// History with hundreds of dictations: what is drawn again and what is not.
/// The page is the real one, on the lead's made-up library (`SpeedTests`), and
/// `Drawn` counts.
@MainActor
final class StaysFastHomeTests: XCTestCase {
    private var library: Library!
    private var rig: SpeedRig!
    private var stage: Stage!

    /// The page of the test before. It may live a little longer than its test,
    /// and as long as it does it hears the system and draws too.
    private static weak var closed: UIView?

    override func tearDown() async throws { close() }

    private func close() {
        Self.closed = stage?.find(UIScrollView.self)?.window?.rootViewController?.view
        stage?.close()
        library?.clean()
        (library, rig, stage) = (nil, nil, nil)
    }

    private func open(_ count: Int, searching: Bool = false) throws {
        Stage.run(until: { Self.closed == nil })
        XCTAssertNil(Self.closed, "the page before this one is still there")
        library = try Library(count: count)
        rig = SpeedRig(store: TakeStore(root: library.root))
        stage = Stage()
        Drawn.startOver()
        stage.show(rig.dress(HomeView(searching: searching)))
        // A slow machine still sets the page after half a second. What it draws
        // then would be counted for the change that a test makes next.
        rest(atLeast: 0.5)
    }

    /// Waits until the page has drawn nothing for a moment.
    private func rest(atLeast least: TimeInterval = 0, atMost limit: TimeInterval = 20) {
        let began = Date.now
        var last = Drawn.counts, since = began
        Stage.run(until: {
            if Drawn.counts != last { (last, since) = (Drawn.counts, .now) }
            return Date.now.timeIntervalSince(since) > 0.4 && Date.now.timeIntervalSince(began) > least
        }, limit)
    }

    /// On a first page the system may still be learning how to compare
    /// these views. Change a take below the screen until the parent draws
    /// and its unchanged rows stand still. The test opens its own page.
    ///
    /// The system learns only when it has nothing better to do. In a simulator
    /// that has just started that took more than 10 seconds, so a minute is
    /// allowed. Nothing is measured here.
    private func learnToCompare(searching: Bool = false) throws {
        // Without a pool of its own the page lived until the test ended, heard
        // the system beside the page that is measured, and drew too.
        try autoreleasepool { try learnOnAFirstPage(searching: searching) }
    }

    private func learnOnAFirstPage(searching: Bool) throws {
        defer { close() }
        try open(60, searching: searching)
        var other = try XCTUnwrap(rig.store.takes.first { !$0.text.contains("river") })
        let end = Date.now.addingTimeInterval(60)
        func changeBelow(_ parent: String, keeping row: String) {
            guard drawn(row) > 0 else { return XCTFail("No \(row) rows on the first page to compare") }
            while Date.now < end {
                other.duration += 61
                Drawn.startOver()
                rig.store.update(other)
                stage.draw()
                rest(atMost: end.timeIntervalSinceNow)
                if Date.now >= end { break }
                if drawn(parent) > 0 && drawn(row) == 0 && drawn("matches") == 0 { return }
            }
            XCTFail("Could not learn to compare \(row) rows in a minute. Last change drew \(Drawn.counts)")
        }
        changeBelow("history", keeping: "row")
        if searching && Date.now < end {
            try searchField().insertText("river")
            Stage.run(until: { drawn("found") > 0 }, end.timeIntervalSinceNow)
            changeBelow("search", keeping: "found")
        }
    }

    private func searchField() throws -> UITextField {
        try XCTUnwrap(stage.find(UITextField.self), "no search field on the page")
    }

    /// Does something to the page and counts what it draws because of it, until
    /// it has drawn nothing for a moment. What it finds beside the main thread
    /// comes when the machine has the time for it: `shows` waits for that.
    private func after(shows part: String? = nil, _ change: () -> Void) {
        Drawn.startOver()
        change()
        stage.draw()
        if let part { Stage.run(until: { drawn(part) > 0 }) }
        rest()
    }

    private func drawn(_ part: String) -> Int { Drawn.counts[part, default: 0] }

    private func list() throws -> UICollectionView { try XCTUnwrap(stage.find(UICollectionView.self), "no list on the page") }

    /// Every day and every dictation in the list, also those far below.
    private func lines() throws -> Int {
        let list = try list()
        return (0..<list.numberOfSections).map(list.numberOfItems).reduce(0, +)
    }

    // MARK: - Rows

    func testOpeningHistoryDrawsTheRowsOnTheScreen() throws {
        try open(600)
        XCTAssertGreaterThan(drawn("row"), 2, "there are dictations on the page")
        XCTAssertLessThanOrEqual(drawn("row"), 40, "and not all 600 were worked out for it")
        XCTAssertEqual(try lines(), 600 + TakeList.days(rig.store.takes).count, "each of them is in the list")
    }

    /// Its row was set in two ways to see which one fits, with three times in
    /// it, and all of that again when its line came.
    func testARowThatComesWritesItsTimeOnce() throws {
        try open(600)
        let list = try list()
        after(shows: "row") { list.contentOffset.y += 2_000 }
        XCTAssertGreaterThan(drawn("row"), 5)
        XCTAssertGreaterThan(drawn("time"), 5)
        // And once unseen, to hold the edge at which the lines begin.
        XCTAssertLessThanOrEqual(drawn("time"), 2 * drawn("row"))
    }

    func testAChangedDictationIsDrawnAndItsNeighboursAreNot() throws {
        try learnToCompare()
        try open(60)
        stage.settle()
        var last = try XCTUnwrap(rig.store.takes.last)
        last.duration += 61
        after { rig.store.update(last) }
        XCTAssertGreaterThan(drawn("row"), 0, "the change is on the page")
        XCTAssertLessThanOrEqual(drawn("row"), 3, "drawn: \(Drawn.counts)")
    }

    func testAChangeFarBelowDrawsNoRow() throws {
        try learnToCompare()
        try open(600)
        var first = rig.store.takes[0]
        first.duration += 61
        after { rig.store.update(first) }
        XCTAssertEqual(drawn("row"), 0, "drawn: \(Drawn.counts)")
        XCTAssertEqual(drawn("days"), 1, "the list has changed, so the days are worked out, once")
    }

    func testADeletedDictationLeavesTheListAndTheOthersStand() throws {
        try learnToCompare()
        try open(60)
        let before = try lines()
        // Not the newest: the one after it would be set larger.
        let takes = rig.store.takes
        let days = TakeList.days(takes).count
        let left = takes.filter { $0.id != takes[58].id }
        after { rig.dictation.delete(takes[58].id) }
        XCTAssertEqual(try lines(), before - 1 - (days - TakeList.days(left).count))
        XCTAssertLessThanOrEqual(drawn("row"), 4, "those that came up from below, drawn: \(Drawn.counts)")
    }

    // MARK: - Days

    func testTheDaysAreWorkedOutOnlyWhenTheListChanges() throws {
        try learnToCompare()
        try open(60)
        XCTAssertEqual(drawn("days"), 1)
        after { rig.dictation.coverHistoryText.toggle() }
        XCTAssertGreaterThan(drawn("row"), 0, "the words are covered")
        XCTAssertEqual(drawn("days"), 0, "the days are the same")
    }

    /// The rule in its simplest form: a day for each dictation, and those of
    /// the same day that stand together are one.
    private func simply(_ takes: [Take], _ calendar: Calendar) -> [(day: Date, takes: [Take.ID])] {
        var days: [(day: Date, takes: [Take.ID])] = []
        for take in takes {
            let day = calendar.startOfDay(for: take.recordedAt)
            if days.last?.day == day { days[days.count - 1].takes.append(take.id) } else { days.append((day, [take.id])) }
        }
        return days
    }

    /// Days of 23, 24, 24½ and 25 hours, and days that begin at one o'clock
    /// because midnight is left out.
    func testTheDaysAreThoseOfTheCalendarAlsoWhenTheClockChanges() throws {
        let changes: [(zone: String, near: TimeInterval)] = [
            ("Europe/Moscow", 1_798_000_000), ("Pacific/Kiritimati", 1_798_000_000),
            ("America/New_York", 1_772_953_200), ("America/New_York", 1_793_512_800),
            ("Europe/Berlin", 1_774_746_000), ("Australia/Lord_Howe", 1_775_314_800),
            ("America/Sao_Paulo", 1_541_300_400), ("Africa/Cairo", 1_777_000_000),
            ("Africa/Cairo", 1_793_000_000), ("Asia/Beirut", 1_774_735_200),
        ]
        for (zone, near) in changes {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
            let takes = (0..<900).map { index in
                Take(recordedAt: Date(timeIntervalSince1970: near + Double(index - 450) * 1_807), duration: 1)
            }
            // In order, and as no list ever is.
            for takes in [takes, takes.reversed(), Array(takes[400...]) + takes[..<400]] {
                let days = TakeList.days(takes, calendar: calendar), simple = simply(takes, calendar)
                XCTAssertEqual(days.map(\.day), simple.map(\.day), "\(zone) at \(near)")
                XCTAssertEqual(days.map { $0.takes.map(\.id) }, simple.map(\.takes), "\(zone) at \(near)")
            }
        }
    }

    func testThousandsOfDictationsOnOneDayTakeNoTime() {
        let start = Date(timeIntervalSince1970: 1_798_000_000)
        let takes = (0..<20_000).map { Take(recordedAt: start.addingTimeInterval(Double($0) * 17), duration: 1, text: "Words.") }
        let before = Stage.cpu()
        let days = TakeList.days(takes)
        XCTAssertLessThan(Stage.cpu() - before, 0.5)
        XCTAssertEqual(days.reduce(0) { $0 + $1.takes.count }, 20_000)
    }

    /// The app is open at midnight, or the person lands somewhere else.
    func testTheDaysAreCutAnewInAnotherTimeZone() throws {
        let home = NSTimeZone.default
        defer { NSTimeZone.default = home }
        try learnToCompare()
        try open(60)
        func theSystemSays() {
            NotificationCenter.default.post(name: UIApplication.significantTimeChangeNotification, object: nil)
        }
        after { theSystemSays() }
        XCTAssertEqual(drawn("days"), 0, "it is the same day in the same place")
        XCTAssertEqual(drawn("row"), 0)

        NSTimeZone.default = try XCTUnwrap(TimeZone(identifier: "Pacific/Kiritimati"))
        after { theSystemSays() }
        // The app's own page stands behind this one where a voice model is
        // installed, and it hears the system too.
        let pages = AppModel.shared.keys.isHome ? 2 : 1
        XCTAssertEqual(drawn("days"), pages, "once for each page: \(Drawn.counts)")
        XCTAssertGreaterThan(drawn("row"), 2, "each of them was said at another time of the day")
        XCTAssertEqual(try lines(), 60 + TakeList.days(rig.store.takes).count)
    }

    func testTodayIsAnotherOneAfterMidnightAndInAnotherPlace() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Moscow"))
        let morning = Date(timeIntervalSince1970: 1_798_009_200)
        let start = calendar.startOfDay(for: morning)
        XCTAssertEqual(Today(calendar: calendar, now: morning), Today(calendar: calendar, now: start))
        XCTAssertEqual(Today(calendar: calendar, now: morning), Today(calendar: calendar, now: start + 86_399))
        XCTAssertNotEqual(Today(calendar: calendar, now: morning), Today(calendar: calendar, now: start + 86_400))
        var other = calendar
        other.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        XCTAssertNotEqual(Today(calendar: calendar, now: morning), Today(calendar: other, now: morning))
    }

    // MARK: - The same History

    /// Line for line what the sections of the list held before.
    func testTheLinesAreThoseOfASectionForEachDay() {
        var takes = (0..<200).map { index in
            Take(recordedAt: Date(timeIntervalSince1970: 1_798_000_000 + Double(index) * 10_007), duration: 1,
                 text: "Words.", state: .written)
        }
        takes[3].voiceLockSuppressed = true
        takes[7].momentFlags = [MomentFlag(offsetSeconds: 1)]
        takes[90].momentFlags = [MomentFlag(offsetSeconds: 2)]
        let recording = takes[199].id
        for flaggedOnly in [false, true] {
            let all = takes.filter { $0.id != recording && $0.voiceLockSuppressed != true }
            let shown = flaggedOnly ? TakeList.flagged(all) : all
            let days = TakeList.days(shown)
            var before: [HistoryEntry] = []
            for group in days.reversed() {
                before.append(.day(group.day, isNewest: group.takes.last?.id == shown.last?.id))
                before += group.takes.reversed().map(HistoryEntry.take)
            }
            let history = History.of(takes, recording: recording, flaggedOnly: flaggedOnly, calendar: .current)
            XCTAssertEqual(history.lines, before)
            XCTAssertEqual(history.newestDay, days.last?.day)
            XCTAssertEqual(history.latest, shown.last)
            XCTAssertTrue(history.hasFlags)
        }
        XCTAssertEqual(History.of([], recording: nil, flaggedOnly: false, calendar: .current), History())
        XCTAssertEqual(
            History.of([takes[199], takes[3]], recording: recording, flaggedOnly: false, calendar: .current), History(),
            "neither what is being recorded nor what Voice Lock left out"
        )
    }

    func testTheShelfForgetsWhatChanged() {
        let shelf = HistoryShelf()
        var takes = [Take(recordedAt: .now, duration: 1, text: "One.", state: .written)]
        func words() -> [String] {
            shelf.history(of: takes, recording: nil, flaggedOnly: false, calendar: .current).lines.compactMap {
                if case let .take(take) = $0 { take.text } else { nil }
            }
        }
        XCTAssertEqual(words(), ["One."])
        takes[0].text = "Two."
        XCTAssertEqual(words(), ["Two."], "words that were written again")
        takes.append(Take(recordedAt: .now, duration: 1, text: "Three.", state: .written))
        XCTAssertEqual(words(), ["Three.", "Two."])
        XCTAssertTrue(shelf.history(of: takes, recording: nil, flaggedOnly: true, calendar: .current).lines.isEmpty)
        XCTAssertEqual(words().count, 2)
    }

    /// The list had a section for each day and gave each line an identity of
    /// its own. The lines stand where they stood, and hold the same gestures.
    func testTheListLooksAsItDidWithASectionForEachDay() throws {
        library = try Library(count: 0)
        rig = SpeedRig(store: TakeStore(root: library.root))
        let hour = 3_600.0
        for (ago, text) in [(1.0, "The newest one."), (26, "Yesterday."), (27, "Before that."), (75, "Days ago.")] {
            rig.store.insert(Take(recordedAt: .now.addingTimeInterval(-ago * hour), duration: 4, text: text, state: .written))
        }
        let actions = HistoryActions(
            open: { _ in }, share: { _ in }, delete: { _ in }, openNumbers: {}, showFlaggedOnly: { _ in }, newestLine: NewestLine()
        )
        let takes = rig.store.takes

        func look(_ view: some View) throws -> (frames: [CGRect], gestures: [[String]], picture: Data) {
            stage?.close()
            stage = Stage()
            stage.show(rig.dress(view))
            Stage.run(0.5)
            let list = try list()
            let cells = list.visibleCells.sorted { $0.frame.minY < $1.frame.minY }
            let picture = UIGraphicsImageRenderer(bounds: list.bounds).pngData { list.layer.render(in: $0.cgContext) }
            return (cells.map(\.frame), cells.map(gestures), picture)
        }
        let before = try look(ListOfSections(takes: takes, actions: actions))
        let now = try look(
            HistoryList(
                history: History.of(takes, recording: nil, flaggedOnly: false, calendar: .current), today: Today(),
                covered: false, flaggedOnly: false, selected: nil, featured: takes.last?.id, newest: takes.last?.id,
                newestIsFromWatch: false, actions: actions
            ).equatable()
        )
        XCTAssertEqual(before.frames.count, 4 + TakeList.days(takes).count, "all lines are on the screen")
        XCTAssertEqual(now.frames, before.frames)
        XCTAssertEqual(now.gestures, before.gestures)
        XCTAssertTrue(now.picture == before.picture, "also the lines between them, or that there are none")
    }

    /// What answers a long press, a drag or a tap in a cell, and how large it is.
    private func gestures(_ view: UIView) -> [String] {
        let own = view.interactions.map { "\(type(of: $0)) \(view.bounds.size)" }
        return (own + view.subviews.flatMap(gestures)).sorted()
    }

    // MARK: - Where the list stands

    func testTheListGoesUpToANewDictationAndStaysForOneFromTheWatch() throws {
        try open(60)
        let list = try list()
        let top = list.contentOffset.y
        list.contentOffset.y = top + 2_000
        after {}
        XCTAssertGreaterThan(list.contentOffset.y, top + 1_500, "the list is long enough to be scrolled")

        after { rig.dictation.delete(rig.store.takes[2].id) }
        XCTAssertGreaterThan(list.contentOffset.y, top + 1_000, "a deleted one does not move the page that is read")

        var watch = Take(recordedAt: .now, duration: 3, text: "From the watch.", state: .written)
        watch.fromWatch = true
        after { rig.store.insert(watch) }
        XCTAssertGreaterThan(list.contentOffset.y, top + 1_000)

        after { rig.store.insert(Take(recordedAt: .now, duration: 3, text: "From here.", state: .written)) }
        XCTAssertEqual(list.contentOffset.y, top, accuracy: 2, "up to the heading of the day")
    }

    // MARK: - Search

    func testALetterInTheSearchFieldDrawsNeitherThePageNorItsRows() throws {
        try learnToCompare(searching: true)
        try open(600, searching: true)
        let field = try searchField()
        for typed in ["r", "ri", "riv", "rive", "river"] {
            after(shows: typed == "river" ? "found" : nil) { field.insertText(String(typed.suffix(1))) }
            XCTAssertEqual(drawn("home"), 0, "the page is not worked out for a letter")
            XCTAssertEqual(drawn("row"), 0)
            XCTAssertEqual(drawn("days"), 0)
        }
        XCTAssertGreaterThan(drawn("found"), 0, "what was found is on the page")
        XCTAssertLessThanOrEqual(drawn("found"), 40)

        after(shows: "row") { for _ in "river" { field.deleteBackward() } }
        XCTAssertGreaterThan(drawn("row"), 2, "History is back")
        XCTAssertEqual(try lines(), 600 + TakeList.days(rig.store.takes).count)
    }

    func testAChangeElsewhereDoesNotDrawWhatWasFound() throws {
        try learnToCompare(searching: true)
        try open(600, searching: true)
        let field = try searchField()
        after(shows: "found") { field.insertText("river") }
        XCTAssertGreaterThan(drawn("found"), 0)
        XCTAssertGreaterThan(drawn("matches"), 0)
        // A first answer can arrive before the keyboard and the lazy list
        // have finished changing the visible rows. Settle only the setup.
        stage.settle()
        var other = try XCTUnwrap(rig.store.takes.first { !$0.text.contains("river") })
        other.duration += 61
        after { rig.store.update(other) }
        XCTAssertGreaterThan(drawn("search"), 0, "the search saw the edit")
        XCTAssertEqual(drawn("matches"), 0, "the same matches need no new captions or actions")
        XCTAssertEqual(drawn("found"), 0, "drawn: \(Drawn.counts)")
        var shown = try XCTUnwrap(rig.store.takes.last { $0.text.contains("river") })
        shown.duration += 61
        after(shows: "found") { rig.store.update(shown) }
        XCTAssertGreaterThan(drawn("found"), 0, "its length stands over its words")
    }

    // MARK: - Small rules every page asks

    func testHowLargeWordsAreSetIsKnownFromTheirBeginning() {
        let edges: [(count: Int, size: WordsSize)] = [
            (0, .large), (140, .large), (141, .medium), (600, .medium), (601, .small), (5_000, .small),
        ]
        for letter in ["a", "ж", "e\u{301}", "👨‍👩‍👧"] {
            for (count, size) in edges {
                XCTAssertEqual(WordsSize.for(String(repeating: letter, count: count)), size, "\(count) of \(letter)")
            }
        }
        let long = String(repeating: "тишина morning ", count: 40_000)
        let before = Stage.cpu()
        for _ in 0..<200 { XCTAssertEqual(WordsSize.for(long), .small) }
        XCTAssertLessThan(Stage.cpu() - before, 0.05)
    }
}

/// History as it was drawn before: a section for each day.
private struct ListOfSections: View {
    let takes: [Take]
    let actions: HistoryActions

    var body: some View {
        List {
            ForEach(TakeList.days(takes).reversed(), id: \.day) { group in
                Section {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        DayHeading(day: group.day, today: group.day)
                        Spacer(minLength: 0)
                    }
                    .id(group.day)
                    .listRowInsets(EdgeInsets(top: 28, leading: 16, bottom: 4, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    ForEach(group.takes.reversed()) { take in
                        HistoryRow(take: take, covered: false, featured: take.id == takes.last?.id, actions: actions)
                            .id(take.id)
                            .listRowInsets(EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }
}
