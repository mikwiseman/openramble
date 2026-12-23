import DictationCore
@testable import OpenRamble
import SwiftUI
import UIKit
import XCTest

/// What must never become slow again on the page of a dictation. An hour of
/// speech is nine thousand words, and the page is told where the playback is
/// twenty times a second.
///
/// Each test counts what is drawn or how long the main thread is held, and
/// compares what the person sees with the simple way it was drawn before.
@MainActor
final class StaysFastTakeTests: XCTestCase {
    // MARK: The clock

    func testThePageIsNotWorkedOutByTheClock() throws {
        let open = try Opened(\.hourInParagraphs) { rig, id in
            // The bar of flags shows where the playback is.
            _ = rig.dictation.addMomentFlag(to: id, at: 300, label: nil)
        }
        defer { open.close() }
        try open.play(from: 600)
        Drawn.startOver()
        Stage.run(2)
        XCTAssertLessThanOrEqual(Drawn.counts["take", default: 0], 2, "the page, in two seconds of playing")
        // Five words are spoken in two seconds, and each draws its paragraph.
        XCTAssertGreaterThanOrEqual(Drawn.counts["line", default: 0], 3, "the words still light up")
        XCTAssertLessThanOrEqual(Drawn.counts["line", default: 0], 10)
    }

    /// An hour without a pause is one paragraph. It held the main thread for a
    /// second to open and for every second it played.
    func testALongParagraphIsNotDrawnWhole() throws {
        let open = try Opened(\.hour)
        defer { open.close() }
        XCTAssertLessThan(open.firstPicture, 0.5, "seconds to the first picture")
        try open.play(from: 600)
        Stage.run(1)
        let start = Stage.cpu()
        Stage.run(2)
        XCTAssertLessThan(Stage.cpu() - start, 0.4, "seconds, in two of playing")
    }
}

// MARK: - A page and what it was before

/// A made-up hour on its own page, as in the app.
@MainActor
private struct Opened {
    let library: Library
    let rig: SpeedRig
    let page = Stage()
    let player = AudioPlayer()
    let id: UUID
    /// Seconds of the main thread.
    let firstPicture: TimeInterval

    init(_ which: KeyPath<Library, UUID>, waits: Bool = true, before: (SpeedRig, UUID) -> Void = { _, _ in }) throws {
        library = try Library(count: 2, withTheHour: true)
        rig = SpeedRig(store: TakeStore(root: library.root))
        id = library[keyPath: which]
        before(rig, id)
        let start = Stage.cpu()
        page.show(rig.dress(NavigationStack { TakeView(id: id, player: player) }))
        firstPicture = Stage.cpu() - start
        if waits { Stage.run(1) }
    }

    func play(from start: TimeInterval) throws {
        player.play(try XCTUnwrap(rig.store.take(id).flatMap(rig.store.audioURL)), from: start)
        Stage.run(until: { player.position != nil }, 5)
        Stage.run(0.5)
    }

    func close() {
        player.stop()
        page.close()
        library.clean()
    }
}
