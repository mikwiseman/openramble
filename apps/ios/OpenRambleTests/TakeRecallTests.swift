import DictationCore
import XCTest
@testable import OpenRamble

/// The ranking itself is tested in DictationCore.
final class TakeRecallTests: XCTestCase {
    private func take(_ text: String, at seconds: TimeInterval = 0, state: Take.State = .written) -> Take {
        Take(recordedAt: Date(timeIntervalSince1970: 1_700_000_000 + seconds), duration: 5, text: text, state: state)
    }

    func testTheNewestComesFirstAndWhatOnlyComesCloseAfter() async {
        let takes = [
            take("The lease ends in June.", at: 1),
            take("Ask Elena about the lease.", at: 2),
            take("Buy lemons.", at: 3),
        ]
        let recall = TakeRecall()
        let lease = await recall.find("what about the lease", in: takes)
        XCTAssertEqual(lease?.exact.map(\.id), [takes[1].id, takes[0].id])
        let elena = await recall.find("elena lease", in: takes)
        XCTAssertEqual(elena?.exact.map(\.id), [takes[1].id])
        XCTAssertEqual(elena?.related.map(\.id), [takes[0].id])
        let blank = await recall.find("  ", in: takes)
        XCTAssertEqual(blank, RecallResults.none)
    }

    func testTheWordsOfALeftOutSpeakerAndOfAnUnwrittenTakeAreNotFound() async {
        var excluded = take("a private sentence")
        excluded.voiceLockSuppressed = true
        let takes = [excluded, take("private", state: .failed("x")), take("", state: .silent), take("", state: .writing)]
        let found = await TakeRecall().find("private", in: takes)
        XCTAssertEqual(found, RecallResults.none)
    }

    func testASearchSeesWhatChangedSinceTheLastOne() async {
        let recall = TakeRecall()
        var note = take("Buy lemons.")
        func search(_ query: String, _ takes: [Take]) async -> [Take.ID]? {
            await recall.find(query, in: takes)?.exact.map(\.id)
        }
        var found = await search("lemons", [note])
        XCTAssertEqual(found, [note.id])
        note.text = "Buy oranges."
        found = await search("lemons", [note])
        XCTAssertEqual(found, [], "fixed")
        found = await search("oranges", [note])
        XCTAssertEqual(found, [note.id])
        note.voiceLockSuppressed = true
        found = await search("oranges", [note])
        XCTAssertEqual(found, [], "left out since")
        found = await search("oranges", [])
        XCTAssertEqual(found, [], "deleted")
    }
}
