import RambleCore
import XCTest

/// Reed aloud across the boundary: that Swift gets the texts, that a story
/// begins, and that the noise comes out. What the game decides is tested in
/// `core/ramble-game`.
final class GameTests: XCTestCase {
    func testBothLanguagesHaveStoriesAndWords() {
        for language in ["en", "ru"] {
            let stories = gameStories(language: language)
            XCTAssertEqual(stories.count, 6)
            XCTAssertTrue(stories.allSatisfy { $0.pages.count == 12 })
            XCTAssertNotNil(gameWords(language: language)["lost.goose"])
        }
        XCTAssertTrue(gameStories(language: "he").isEmpty)
    }

    func testAStoryBeginsOnceTheRoomIsKnown() {
        let game = FfiGame(pages: gameStories(language: "en")[0].pages, language: "en")
        XCTAssertEqual(game.view().scene, .room)
        var effects: [FfiGameEffect] = []
        for _ in 0..<60 where game.view().scene == .room {
            effects += game.step(event: .frame(level: -60, clipped: 0, played: -120))
        }
        XCTAssertEqual(game.view().scene, .page)
        XCTAssertTrue(effects.contains(.begin(page: 0)))

        // A dictation goes first, and the open page begins again afterwards.
        XCTAssertTrue(game.step(event: .halt).contains(.drop(page: 0)))
        XCTAssertEqual(game.view().scene, .paused)
        effects = game.step(event: .resume)
        for _ in 0..<60 where !effects.contains(.begin(page: 0)) {
            effects += game.step(event: .frame(level: -60, clipped: 0, played: -120))
        }
        XCTAssertTrue(effects.contains(.begin(page: 0)))
        XCTAssertEqual(game.view().scene, .page)
    }

    func testTheNoiseIsAsLoudAsItSays() {
        let crowd = FfiCrowd(rate: 48_000)
        crowd.lend(guest: .goose, sound: (0..<24_000).map { $0 % 2 == 0 ? 0.14 : -0.14 }, rate: 48_000)
        XCTAssertEqual(crowd.next(count: 2_400).samples, Array(repeating: 0, count: 2_400))

        crowd.guests(shares: [FfiGuestShare(guest: .goose, share: 1)], seconds: 0.05)
        crowd.volume(volume: 1, seconds: 0.05)
        _ = crowd.next(count: 4_800)
        let noise = crowd.next(count: 2_400)
        XCTAssertEqual(noise.samples.count, 2_400)
        XCTAssertEqual(noise.played, -17, accuracy: 1)
    }
}
