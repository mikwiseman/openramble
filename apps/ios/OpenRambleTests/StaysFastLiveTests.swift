import DictationCore
import LocalASR
@testable import OpenRamble
import SwiftUI
import UIKit
import XCTest

/// The words that come while the person speaks. There are thousands of them
/// after half an hour and a few more every few seconds, beside reeds that are
/// drawn sixty times a second.
@MainActor
final class StaysFastLiveTests: XCTestCase {
    func testNewWordsCostTheSameAfterAnHour() throws {
        let first = try sixteenUpdates(after: 20)
        let hour = try sixteenUpdates(after: 9_000)
        XCTAssertLessThan(hour, first + 0.4, "seconds of the main thread; at first it is \(first)")
    }

    /// Continues a dictation of so many words, and says what sixteen changes
    /// of the words on the page cost the main thread.
    private func sixteenUpdates(after count: Int) throws -> TimeInterval {
        let library = try Library(count: 1)
        defer { library.clean() }
        let store = TakeStore(root: library.root)
        let engine = FakeEngine()
        let dictation = Dictation(
            store: store, writer: Writer(transcriber: LocalTranscriber(engine: engine)),
            recorder: FakeRecorder(), liveActivity: nil,
            defaults: UserDefaults(suiteName: "live-\(UUID().uuidString)")!,
            keyboardContainer: store.root.appending(path: "group", directoryHint: .isDirectory),
            spotlight: FakeSpotlight().shelf,
            oldVault: store.root.appending(path: "vault", directoryHint: .isDirectory),
            autoCopy: { _ in }
        )
        Stage.wait { await dictation.modelBecameReady(at: store.root) }
        dictation.hasReader = true
        var luck = Library.Luck(seed: 5)
        var take = try XCTUnwrap(store.takes.last)
        take.text = Library.words(count, &luck)
        store.update(take)
        Stage.wait { await dictation.continueRecording(take.id) }
        let live = try XCTUnwrap(dictation.live)
        let page = Stage()
        page.show(ListeningPage().environment(dictation))
        Stage.run(0.5)

        // Five seconds are looked at. With the rest and a pause they are kept.
        let sounds = [speech(seconds: 5), speech(seconds: 11), quiet(seconds: 1)]
        var pieces: [String] = []
        let start = Stage.cpu()
        for round in 0..<8 {
            let said = "morning\(round) river window\(round) letter kitchen\(round)"
            pieces.append(said)
            Stage.wait { await engine.say(said) }
            for sound in sounds {
                live.hear(sound)
                Stage.wait { await live.idle() }
                page.draw()
                Stage.run(0.05)
            }
        }
        let cost = Stage.cpu() - start
        for said in pieces { XCTAssert(live.settled.localizedCaseInsensitiveContains(said), "the words are on the page") }
        page.close()
        Stage.wait { await dictation.finish() }
        return cost
    }
}
