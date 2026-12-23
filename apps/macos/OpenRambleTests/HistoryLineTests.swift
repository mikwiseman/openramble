import DictationAudio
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

    func testAShortDictationFillsARowThatAsksForIt() {
        let most = 4.5
        for room in [180.0, 298, 460] {
            let reeds = LinePlayer.reeds(across: room, height: 28, 2.4...most)
            let gap = LinePlayer.gap(reeds, in: room, height: 28, 2.4...most)
            let line = LineView(wind: Array(repeating: 90, count: reeds), height: 28, gap: gap)
            XCTAssertEqual(line.width, room, accuracy: 1e-6)
            XCTAssertEqual(line.length(in: room), Double(reeds) * gap, accuracy: 1e-6, "no reed is left out of it")
            XCTAssertGreaterThan(gap, 4, "and they do not stand closer than they have to")
        }
        XCTAssertEqual(LinePlayer.reeds(across: 10, height: 28, 2.4...4.5), ReedLine.short)
    }

    /// In Hebrew the line begins at the right.
    func testWhereAHandIsOnTheLine() {
        func share(_ x: Double, _ isMirrored: Bool) -> Double { LinePlayer.share(at: x, of: 200, in: 220, isMirrored: isMirrored) }
        XCTAssertEqual(share(0, false), 0)
        XCTAssertEqual(share(50, false), 0.25)
        XCTAssertEqual(share(210, false), 1, "the last reed bends beyond the end")
        XCTAssertEqual(share(-30, false), 0)
        XCTAssertEqual(share(220, true), 0)
        XCTAssertEqual(share(170, true), 0.25)
        XCTAssertEqual(share(5, true), 1)
        XCTAssertEqual(LinePlayer.share(at: 4, of: 0, in: 0, isMirrored: false), 1, "a line of no length is no fault")
    }

    /// The middle of a mark is the place it stands for, except at the two ends.
    func testAMarkStandsWhereAPressPlaysItsMoment() {
        for place in [0.1, 0.25, 0.5, 0.9] {
            let middle = LineMarks.start(of: place, on: 200) + LineMarks.width / 2
            XCTAssertEqual(LinePlayer.share(at: middle, of: 200, in: 220, isMirrored: false), place, accuracy: 1e-9)
            XCTAssertEqual(LinePlayer.share(at: 220 - middle, of: 200, in: 220, isMirrored: true), place, accuracy: 1e-9)
        }
        XCTAssertEqual(LineMarks.start(of: 0, on: 200), 0)
        XCTAssertEqual(LineMarks.start(of: 1, on: 200), 196)
        XCTAssertEqual(LineMarks.start(of: 3, on: 200), 196)
        XCTAssertEqual(LineMarks.start(of: 0.5, on: 0), 0)
    }

    func testTheMarksAreDrawnFromTheRightInHebrew() throws {
        /// The columns of a row of 220 points in which something is drawn.
        func columns(_ direction: LayoutDirection) throws -> ClosedRange<Int> {
            let marks = LineMarks(places: [0.25], length: 200, ground: .white)
                .frame(width: 220, height: 28, alignment: .leading)
                .environment(\.layoutDirection, direction)
                .environment(\.colorScheme, .light)
            let image = NSBitmapImageRep(cgImage: try XCTUnwrap(ImageRenderer(content: marks.background(.white)).cgImage))
            let dark = (0..<image.pixelsWide).filter { (image.colorAt(x: $0, y: 14)?.brightnessComponent ?? 1) < 0.5 }
            return try XCTUnwrap(dark.first)...XCTUnwrap(dark.last)
        }
        XCTAssertEqual(try columns(.leftToRight), 48...51)
        XCTAssertEqual(try columns(.rightToLeft), 168...171)
    }

    // MARK: The line in the list

    /// A row of the list with a sound whose line is known already.
    private func row(app: String?, isTextCovered: Bool, hasSound: Bool) async throws -> some View {
        let entry = HistoryEntry(date: Date(timeIntervalSince1970: 1_800_000_000), text: "The train leaves at nine.", audioFileName: "a.wav", durationSeconds: 8, appName: app)
        guard hasSound else { return DictationRow(entry: entry, isTextCovered: isTextCovered) }
        let file = FileManager.default.temporaryDirectory.appending(path: "row-\(UUID()).wav")
        let samples = (0..<128_000).map { at in Float(at / 16_000 % 2 == 0 ? 0.4 : 0.02) * sin(Float(at) * 0.09) }
        let writer = WAVWriter(url: file)
        try writer.open()
        try writer.append(samples)
        _ = try writer.close()
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        let wind = await LineShelf.shared.wind(of: entry.id, in: file)
        XCTAssertNotNil(wind)
        return DictationRow(entry: entry, isTextCovered: isTextCovered, sound: { file })
    }

    private func image(_ row: some View, width: Double) throws -> NSBitmapImageRep {
        let picture = ImageRenderer(content: row.frame(width: width).background(.white).environment(\.colorScheme, .light))
        return NSBitmapImageRep(cgImage: try XCTUnwrap(picture.cgImage))
    }

    /// The columns in which something is drawn between two heights of a row.
    private func columns(_ image: NSBitmapImageRep, _ rows: Range<Int>) -> [Int] {
        (0..<image.pixelsWide).filter { x in rows.contains { (image.colorAt(x: x, y: $0)?.brightnessComponent ?? 1) < 0.9 } }
    }

    func testTheLineAddsNoHeightToARow() async throws {
        for isTextCovered in [false, true] {
            let without = try image(try await row(app: "Mail", isTextCovered: isTextCovered, hasSound: false), width: 280)
            let with = try image(try await row(app: "Mail", isTextCovered: isTextCovered, hasSound: true), width: 280)
            XCTAssertEqual(without.pixelsHigh, with.pixelsHigh, "covered: \(isTextCovered)")
        }
    }

    func testTheLineBeginsAtOneEdgeAndGivesWayToTheNameOfTheApp() async throws {
        /// Where the line begins in the lower half of a row, if there is one.
        func start(_ app: String?, _ width: Double) async throws -> Int? {
            let image = try image(try await row(app: app, isTextCovered: false, hasSound: true), width: width)
            let without = try self.image(try await row(app: app, isTextCovered: false, hasSound: false), width: width)
            let lower = image.pixelsHigh / 2..<image.pixelsHigh
            let edge = image.pixelsWide - 2 - Int(DictationRow.lineWidth)
            guard columns(without, lower).allSatisfy({ $0 < edge }) else { return nil }
            return columns(image, lower).first { $0 >= edge }
        }
        let short = try await start("Mail", 280), longer = try await start("Messages", 280), none = try await start(nil, 280)
        XCTAssertNotNil(short)
        XCTAssertEqual(short, longer)
        XCTAssertEqual(short, none)
        let narrow = try image(try await row(app: "Visual Studio Code", isTextCovered: false, hasSound: true), width: 220)
        let alone = try image(try await row(app: "Visual Studio Code", isTextCovered: false, hasSound: false), width: 220)
        XCTAssertEqual(columns(narrow, 0..<narrow.pixelsHigh), columns(alone, 0..<alone.pixelsHigh), "the name is whole and there is no line")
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
