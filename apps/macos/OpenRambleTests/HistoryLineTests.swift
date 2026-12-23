import DictationCore
import SwiftUI
import XCTest

/// The line that a dictation leaves, and the picture of a year.
@MainActor
final class HistoryLineTests: XCTestCase {
    // MARK: The line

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
