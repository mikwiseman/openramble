import DictationAudio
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

    /// A row of the list. Its line is known already where there is a sound.
    private func row(app: String?, isTextCovered: Bool, hasSound: Bool) async throws -> some View {
        let harness = try AppHarness()
        addTeardownBlock { @MainActor in harness.tearDown() }
        var sound: URL?
        if hasSound {
            let file = harness.root.appending(path: "said.wav")
            let writer = WAVWriter(url: file)
            try writer.open()
            try writer.append(MadeUpVoice.samples(seconds: 8, seed: 7))
            _ = try writer.close()
            sound = file
        }
        let folder = try AppPaths(root: harness.root).support().appending(path: "History", directoryHint: .isDirectory)
        let entries = try DictationHistoryStore(directory: folder).record(
            text: "The train leaves at nine.", audio: sound, limit: 5,
            date: Date(timeIntervalSince1970: 1_800_000_000), durationSeconds: 8, appName: app
        )
        let entry = try XCTUnwrap(entries.first)
        let state = harness.makeState()
        state.coverHistoryText = isTextCovered
        if hasSound {
            let file = try XCTUnwrap(state.historyAudioURL(for: entry))
            _ = await VoiceWinds.shared.wind(of: SaidVoice(id: entry.id, sound: file, seconds: 8))
        }
        return ListRow(item: .dictation(entry), state: state, window: WindowModel(), player: RecordingPlayer(), list: ListModel())
    }

    /// How tall a row of this width is, and where on it lines are drawn.
    private func laidOut(_ row: some View, width: Double = ListRow.width + 2 * ListRow.inset) -> (height: Double, lines: [CGRect]) {
        let host = NSHostingView(rootView: row.frame(width: width))
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        func drawn(_ view: NSView) -> [NSView] { (view is FieldLayer ? [view] : []) + view.subviews.flatMap(drawn) }
        return (host.fittingSize.height, drawn(host).map { $0.convert($0.bounds, to: host) })
    }

    /// Nothing in the list moves when a line arrives.
    func testTheLineAddsNoHeightToARow() async throws {
        for isTextCovered in [false, true] {
            let without = laidOut(try await row(app: "Mail", isTextCovered: isTextCovered, hasSound: false))
            let with = laidOut(try await row(app: "Mail", isTextCovered: isTextCovered, hasSound: true))
            XCTAssertEqual(without.height, with.height, accuracy: 0.01, "covered: \(isTextCovered)")
            XCTAssertEqual(without.lines, [])
            XCTAssertEqual(with.lines.count, 1, "covered: \(isTextCovered)")
        }
    }

    /// Whatever the app is called, and from the right in Hebrew.
    func testAllLinesBeginAtOneEdge() async throws {
        let width = ListRow.width + 2 * ListRow.inset
        var starts: [Double] = []
        for app in ["Mail", "Visual Studio Code", nil] {
            let row = try await row(app: app, isTextCovered: false, hasSound: true)
            let start = try XCTUnwrap(laidOut(row).lines.first).minX
            let mirrored = laidOut(row.environment(\.layoutDirection, .rightToLeft))
            XCTAssertEqual(width - (try XCTUnwrap(mirrored.lines.first).maxX), start, accuracy: 0.6, app ?? "no app")
            starts.append(start)
        }
        XCTAssertEqual(try XCTUnwrap(starts.max()), try XCTUnwrap(starts.min()), accuracy: 0.6)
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
