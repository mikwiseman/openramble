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

    /// The page as it was, one text, beside the one that keeps its lines:
    /// while words come, are cleaned up anew, and while the person reads back.
    func testTheWordsLookAsOneText() throws {
        let words = StaysFastTakeTests.made("the a we it is about river forest morning because however together", 1_400)
        func said(_ range: Range<Int>) -> String { words[range].joined(separator: " ") }
        let hebrew = StaysFastTakeTests.texts[2].1.joined(separator: " ")
        let russian = StaysFastTakeTests.texts[1].1.joined(separator: " ")
        let changes: [(settled: String, tentative: String)] = [
            ("", said(0..<9)), (said(0..<30), ""), (said(0..<30), said(30..<44)), (said(0..<200), said(200..<230)),
            (said(0..<700), said(700..<760)), (said(0..<760), said(760..<764)),
            // An earlier word is written another way.
            (said(0..<300) + " changed " + said(301..<800), said(800..<820)), (said(0..<150), ""),
            (russian + "\n\n" + hebrew + "\n" + said(0..<250) + "\n\n\nShort.\n\n" + said(300..<500), said(500..<520)),
            (hebrew + " " + said(0..<40) + " " + hebrew, said(40..<50)), (" two  spaces " + said(0..<300) + "\n", said(300..<310)),
            (russian + "\n\n", ""),
        ]
        for size in [DynamicTypeSize.large, .accessibility1] {
            let old = Stage(), new = Stage()
            let live = Live()
            for (stage, keeps) in [(old, false), (new, true)] {
                stage.show(LivePageHost(live: live, keepsLines: keeps).environment(\.dynamicTypeSize, size))
            }
            for (index, change) in changes.enumerated() {
                live.settled = change.settled
                live.tentative = change.tentative
                // In the fifth the person has scrolled back to read.
                let back = index == 5
                var pictures: [CGImage] = []
                var places: [CGPoint] = []
                for stage in [old, new] {
                    stage.bringForward()
                    Stage.run(0.2)
                    let scroll = try XCTUnwrap(stage.find(UIScrollView.self))
                    if index == 4 { scroll.contentOffset.y -= 700; stage.draw(); Stage.run(0.1) }
                    places.append(scroll.contentOffset)
                    pictures.append(try XCTUnwrap(stage.picture()))
                }
                XCTAssertEqual(places[0], places[1], "\(size), change \(index)\(back ? ", reading back" : "")")
                XCTAssertNil(StaysFastTakeTests.difference(pictures[0], pictures[1]), "\(size), change \(index)")
            }
            old.close()
            new.close()
        }
    }

    /// The draft of a long file, grey and set smaller.
    func testADraftLooksAsOneText() throws {
        let made = StaysFastTakeTests.made("the a we it is about river тишина утро forest", 1_000)
        for (words, width) in [(made, 353), (made, 300), (Array(made.prefix(140)), 353), (made.map { $0 + "\n" }, 353)] as [([String], CGFloat)] {
            let draft = words.joined(separator: " ")
            let old = Text(draft).foregroundStyle(Bauspiel.Palette.grey)
            let new = LiveWords(settled: draft, tentative: "", width: width, ink: Bauspiel.Palette.grey)
            let pictures = try [AnyView(old), AnyView(new)].map { view in
                let renderer = ImageRenderer(content: view.typeset(Bauspiel.Typography.wordsSmall).frame(width: width, alignment: .leading))
                renderer.scale = 2
                return try XCTUnwrap(renderer.cgImage)
            }
            XCTAssertNil(StaysFastTakeTests.difference(pictures[0], pictures[1]), "\(words.count) words, \(width) wide")
        }
    }

    func testSettledWordsAreNotDrawnAgain() throws {
        let words = StaysFastTakeTests.made("the a we it is about river forest morning because", 3_000)
        let live = Live(), page = Stage()
        defer { page.close() }
        live.settled = words[0..<2_000].joined(separator: " ")
        page.show(LivePageHost(live: live, keepsLines: true))
        Stage.run(0.3)
        for end in [2_005, 2_010, 2_030] {
            live.tentative = words[2_000..<end].joined(separator: " ")
            Drawn.startOver()
            page.draw(); Stage.run(0.1)
            XCTAssertNil(Drawn.counts["settled"], "only the end is laid out for words still heard")
        }
        live.settled = words[0..<2_100].joined(separator: " ")
        live.tentative = ""
        Drawn.startOver()
        page.draw(); Stage.run(0.1)
        XCTAssertLessThanOrEqual(Drawn.counts["settled", default: 0], 3, "and what is new, once it is settled")
    }

    func testTheSettledPiecesAreTheWholeText() {
        let setting = SettledLines.Setting(
            font: CTFontCreateWithName("Onest-Regular" as CFString, 20, nil), lineSpacing: 3, width: 349, direction: .leftToRight
        )
        let lines = SettledLines()
        let words = StaysFastTakeTests.made("the a we it is about river forest", 2_000).joined(separator: " ")
        for text in [
            "", "a", "\n", "a\n\n", String(words.prefix(3_000)), words, String(words.prefix(5_000)) + "X" + String(words.dropFirst(5_000)),
            words + "\n\n" + words, "a  b\n" + words + "\r\n" + words + "\n\nend", words + "\n",
        ] {
            let kept = lines.kept(of: text, as: setting)
            XCTAssertEqual(kept.map(\.source).joined() + lines.end, text, "every letter, once")
            if text == words { XCTAssertLessThan(lines.end.count, 1_500, "of ten thousand") }
            XCTAssertEqual(kept.map(\.id), Array(kept.indices))
        }
    }
}

@MainActor
@Observable
private final class Live {
    var settled = ""
    var tentative = ""
}

/// The words as `ListeningPage` sets them, and as it set them before.
private struct LivePageHost: View {
    let live: Live
    let keepsLines: Bool

    var body: some View {
        GeometryReader { page in
            ScrollView {
                Group {
                    if keepsLines {
                        LiveWords(settled: live.settled, tentative: live.tentative, width: page.size.width - 44)
                    } else {
                        Text(LivePage.words(settled: live.settled, tentative: live.tentative))
                    }
                }
                .typeset(Bauspiel.Typography.words)
                .inItsOwnDirection(live.settled + live.tentative)
                .privacySensitive()
                .padding(.vertical, 20)
            }
            .defaultScrollAnchor(.bottom)
            .defaultScrollAnchor(.center, for: .alignment)
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.hidden)
            .padding(.horizontal, 22)
        }
    }
}
