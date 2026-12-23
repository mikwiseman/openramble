import DictationCore
import SwiftUI
import XCTest

/// The line of a dictation that can be listened along, and the picture of a year.
@MainActor
final class HistoryLineTests: XCTestCase {
    private final class FakeSound: HeardSound {
        var duration: TimeInterval = 40
        var currentTime: TimeInterval = 0
        var ended: (@MainActor () -> Void)?
        private(set) var isPlaying = false
        func play() -> Bool { isPlaying = true; return true }
        func pause() { isPlaying = false }
        func stop() { isPlaying = false }
    }

    private let one = UUID(), other = UUID()
    private let file = URL(fileURLWithPath: "/one.wav"), otherFile = URL(fileURLWithPath: "/other.wav")
    private var sounds: [URL: FakeSound] = [:]
    private var opened: [URL] = []
    private lazy var player = HistoryAudioPlayer { [unowned self] url in
        opened.append(url)
        return sounds[url]
    }

    override func setUp() async throws { sounds = [file: FakeSound(), otherFile: FakeSound()] }

    private func sound(_ url: URL) throws -> FakeSound { try XCTUnwrap(sounds[url]) }

    // MARK: Listening

    func testAPauseKeepsItsPlace() throws {
        player.toggle(one, url: file)
        XCTAssertEqual(player.playingID, one)
        try sound(file).currentTime = 10
        XCTAssertEqual(player.heard(one), 0.25)

        player.toggle(one, url: file)
        XCTAssertNil(player.playingID)
        XCTAssertFalse(try sound(file).isPlaying)
        XCTAssertEqual(player.heard(one), 0.25, "a line that is paused stands where it was")

        player.toggle(one, url: file)
        XCTAssertEqual(player.playingID, one)
        XCTAssertEqual(try sound(file).currentTime, 10)
        XCTAssertEqual(opened, [file], "the same sound goes on, it is not opened again")
    }

    func testAClickInTheLinePlaysFromThere() throws {
        player.play(one, url: file, from: 0.5)
        XCTAssertEqual(try sound(file).currentTime, 20)
        XCTAssertEqual(player.playingID, one)
        player.play(one, url: file, from: 0.1)
        XCTAssertEqual(try sound(file).currentTime, 4)
        player.play(one, url: file, from: 7)
        XCTAssertEqual(player.heard(one), 1, "never beyond its end")
    }

    func testOneDictationIsHeardAtATime() throws {
        player.play(one, url: file)
        player.play(other, url: otherFile)
        XCTAssertFalse(try sound(file).isPlaying)
        XCTAssertNil(player.heard(one))
        XCTAssertEqual(player.playingID, other)
        XCTAssertEqual(player.heard(other), 0)
    }

    func testAtItsEndTheLineRests() throws {
        player.play(one, url: file)
        try sound(file).ended?()
        XCTAssertNil(player.playingID)
        XCTAssertNil(player.heard(one))
    }

    func testTheEndOfAnOldSoundSaysNothingAboutTheNewOne() throws {
        player.play(one, url: file)
        let late = try sound(file).ended
        player.play(other, url: otherFile)
        XCTAssertNil(try sound(file).ended)
        XCTAssertNotNil(late)
        XCTAssertEqual(player.playingID, other)
    }

    func testALeftPageForgetsItsPause() {
        player.play(one, url: file)
        player.pause()
        player.stopIfPlaying(other)
        XCTAssertNotNil(player.heard(one))
        player.stopIfPlaying(one)
        XCTAssertNil(player.heard(one))
    }

    func testASoundThatDoesNotOpenIsSaid() {
        sounds[file] = nil
        player.play(one, url: file)
        XCTAssertEqual(player.unreadableID, one)
        XCTAssertNil(player.playingID)
        XCTAssertNil(player.heard(one))
    }

    func testAWordIsPlayedAloneAndThenItStops() async throws {
        player.playSlice(one, url: file, range: 5..<5.1)
        XCTAssertEqual(try sound(file).currentTime, 5)
        XCTAssertEqual(player.playingID, one)
        for _ in 0..<200 where player.playingID != nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNil(player.playingID)
        XCTAssertNil(player.heard(one))
    }

    func testPlayAfterAWordGoesOnToTheEnd() async throws {
        player.playSlice(one, url: file, range: 5..<5.1)
        player.play(one, url: file)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(player.playingID, one, "the end of the word no longer stops it")
    }

    // MARK: The line

    func testTheReedsStandAsFarApartAsTheyHaveRoom() {
        func gap(_ reeds: Int, _ room: Double) -> Double { LinePlayer.gap(reeds, in: room, height: 30, 3...4.5) }
        XCTAssertEqual(gap(100, 421), 4)
        XCTAssertEqual(gap(100, 2_000), 4.5, "a short line does not become a fence")
        XCTAssertEqual(gap(12, 640), 4.5)
        XCTAssertEqual(gap(100, 200), 3, "then the line has fewer reeds")
        XCTAssertEqual(LinePlayer.gap(100, in: 864.4, height: 92, 3...9), 8, accuracy: 1e-9)
    }

    func testAPlaceInTheLineIsAPlaceInTheSound() {
        let line = LineView(wind: Array(repeating: 90, count: 60), height: 28, gap: 4.5)
        XCTAssertEqual(line.length(in: line.width), 270)
        XCTAssertLessThan(line.length(in: 200), 200)
        XCTAssertEqual(line.length(in: 200).truncatingRemainder(dividingBy: 4.5), 0)
    }

    func testOnlyADictationOfThisMomentGrows() {
        XCTAssertTrue(HistoryEntry(date: .now, text: "a", audioFileName: nil).isJustMade)
        XCTAssertFalse(HistoryEntry(date: .now.addingTimeInterval(-60), text: "a", audioFileName: nil).isJustMade)
    }

    // MARK: The picture of a year

    private var stats: RambleStatsSnapshot {
        var stats = RambleStatsSnapshot()
        for ago in 0..<70 where ago % 6 != 1 {
            stats.add(.init(wordCount: 300 + ago * 37 % 900, audioSeconds: 200, recordedAt: .now.addingTimeInterval(Double(-ago) * 86_400)))
        }
        return stats
    }

    func testNothingSaidIsNoPicture() {
        XCTAssertNil(SpokenYear(RambleNumbers(RambleStatsSnapshot())))
    }

    func testThePictureIsSavedLargeAndNamedAfterItsLastYear() throws {
        let year = try XCTUnwrap(SpokenYear(RambleNumbers(stats)))
        let place = FileManager.default.temporaryDirectory.appending(path: "year-\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: place) }
        try year.write(to: place, in: EnvironmentValues())
        let image = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: place)))
        XCTAssertEqual([image.pixelsWide, image.pixelsHigh], [2160, 2700])
        XCTAssertEqual(YearPicture.fileName(year.days), "Ramble \(Calendar(identifier: .gregorian).component(.year, from: .now)).png")
        XCTAssertGreaterThan(Set((0..<270).map { image.colorAt(x: 1080, y: $0 * 10)?.brightnessComponent ?? 0 }).count, 4, "there is a drawing on it")
    }

    func testThePictureCanBeDraggedOutAsAFile() async throws {
        let year = try XCTUnwrap(SpokenYear(RambleNumbers(stats)))
        let provider = year.dragged(in: EnvironmentValues())
        XCTAssertTrue(provider.hasItemConformingToTypeIdentifier("public.png"))
        XCTAssertEqual(provider.suggestedName.map { ($0 as NSString).deletingPathExtension }, (YearPicture.fileName(year.days) as NSString).deletingPathExtension)
    }

    func testAPictureThatCannotBeWrittenIsSaid() throws {
        let year = try XCTUnwrap(SpokenYear(RambleNumbers(stats)))
        XCTAssertThrowsError(try year.write(to: URL(fileURLWithPath: "/no such folder/Ramble.png"), in: EnvironmentValues()))
    }
}
