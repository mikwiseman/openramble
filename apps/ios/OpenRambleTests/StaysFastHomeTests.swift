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

    override func tearDown() async throws {
        stage?.close()
        library?.clean()
        (library, rig, stage) = (nil, nil, nil)
    }

    private func open(_ count: Int, searching: Bool = false) throws {
        library = try Library(count: count)
        rig = SpeedRig(store: TakeStore(root: library.root))
        stage = Stage()
        Drawn.startOver()
        stage.show(rig.dress(HomeView(searching: searching)))
        Stage.run(0.5)
    }

    /// Does something to the page and counts what it draws because of it.
    private func after(_ change: () -> Void) {
        Drawn.startOver()
        change()
        stage.draw()
        Stage.run(0.4)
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

    func testAChangedDictationIsDrawnAndItsNeighboursAreNot() throws {
        try open(60)
        var last = try XCTUnwrap(rig.store.takes.last)
        last.duration += 61
        after { rig.store.update(last) }
        XCTAssertGreaterThan(drawn("row"), 0, "the change is on the page")
        XCTAssertLessThanOrEqual(drawn("row"), 3)
    }

    func testAChangeFarBelowDrawsNoRow() throws {
        try open(600)
        var first = rig.store.takes[0]
        first.duration += 61
        after { rig.store.update(first) }
        XCTAssertEqual(drawn("row"), 0)
        XCTAssertEqual(drawn("days"), 1, "the list has changed, so the days are worked out, once")
    }

    func testADeletedDictationLeavesTheListAndTheOthersStand() throws {
        try open(60)
        let before = try lines()
        // Not the newest: the one after it would be set larger.
        let takes = rig.store.takes
        let days = TakeList.days(takes).count
        let left = takes.filter { $0.id != takes[58].id }
        after { rig.dictation.delete(takes[58].id) }
        XCTAssertEqual(try lines(), before - 1 - (days - TakeList.days(left).count))
        XCTAssertLessThanOrEqual(drawn("row"), 4, "those that came up from below")
    }

    // MARK: - Days

    func testTheDaysAreWorkedOutOnlyWhenTheListChanges() throws {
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
        try open(60)
        func theSystemSays() {
            NotificationCenter.default.post(name: UIApplication.significantTimeChangeNotification, object: nil)
        }
        after { theSystemSays() }
        XCTAssertEqual(drawn("days"), 0, "it is the same day in the same place")
        XCTAssertEqual(drawn("row"), 0)

        NSTimeZone.default = try XCTUnwrap(TimeZone(identifier: "Pacific/Kiritimati"))
        after { theSystemSays() }
        XCTAssertEqual(drawn("days"), 1)
        XCTAssertGreaterThan(drawn("row"), 2, "each of them was said at another time of the day")
        XCTAssertEqual(try lines(), 60 + TakeList.days(rig.store.takes).count)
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
        try open(600, searching: true)
        let field = try XCTUnwrap(stage.find(UITextField.self), "no search field on the page")
        for letter in "river" {
            after { field.insertText(String(letter)) }
            XCTAssertEqual(drawn("home"), 0, "the page is not worked out for a letter")
            XCTAssertEqual(drawn("row"), 0)
            XCTAssertEqual(drawn("days"), 0)
        }
        XCTAssertGreaterThan(drawn("found"), 0, "what was found is on the page")
        XCTAssertLessThanOrEqual(drawn("found"), 40)

        after { for _ in "river" { field.deleteBackward() } }
        XCTAssertGreaterThan(drawn("row"), 2, "History is back")
        XCTAssertEqual(try lines(), 600 + TakeList.days(rig.store.takes).count)
    }

    func testAChangeElsewhereDoesNotDrawWhatWasFound() throws {
        try open(600, searching: true)
        let field = try XCTUnwrap(stage.find(UITextField.self), "no search field on the page")
        after { field.insertText("river") }
        XCTAssertGreaterThan(drawn("found"), 0)
        var other = try XCTUnwrap(rig.store.takes.first { !$0.text.contains("river") })
        other.duration += 61
        after { rig.store.update(other) }
        XCTAssertEqual(drawn("found"), 0)
        var shown = try XCTUnwrap(rig.store.takes.last { $0.text.contains("river") })
        shown.duration += 61
        after { rig.store.update(shown) }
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
