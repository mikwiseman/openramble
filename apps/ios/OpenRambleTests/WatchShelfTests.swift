import Foundation
import XCTest

// The watch's own files are compiled into this bundle, so what a watch does
// with a recording is tested without a watch.

final class WatchShelfTests: XCTestCase {
    private var folder: URL!

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    func testAClipIsKnownFromTheNameOfItsFile() throws {
        let clip = WatchClip(recordedAt: Date(timeIntervalSince1970: 1_800_000_000.1234))
        XCTAssertEqual(WatchClip(fileName: clip.fileName), clip)
        XCTAssertEqual(WatchClip(metadata: clip.metadata), clip)
        for other in ["", ".DS_Store", "note.aac", "1_2.aac", "1800000000123_\(clip.id).wav"] {
            XCTAssertNil(WatchClip(fileName: other), other)
        }
        XCTAssertNil(WatchClip(metadata: nil))
        // What iPhone 1.10 reads: without these a clip that comes twice is
        // two dictations there.
        XCTAssertEqual(clip.metadata["clipID"] as? String, clip.id.uuidString)
        XCTAssertEqual(clip.metadata["recordedAt"] as? TimeInterval, clip.recordedAt.timeIntervalSince1970)
        XCTAssertTrue(PropertyListSerialization.propertyList(clip.metadata, isValidFor: .binary), "the system sends nothing else")
    }

    func testEveryRecordingWaitsUntilTheIPhoneHasIt() throws {
        let later = WatchClip(recordedAt: Date(timeIntervalSince1970: 2_000))
        let earlier = WatchClip(recordedAt: Date(timeIntervalSince1970: 1_000))
        let now = WatchClip(recordedAt: Date(timeIntervalSince1970: 3_000))
        do {
            let shelf = try WatchShelf(folder: folder)
            for clip in [later, earlier, now] { try Data([1]).write(to: shelf.url(of: clip)) }
            XCTAssertEqual(shelf.clips(except: now.id), [earlier, later], "oldest first, without the open one")
        }
        // The watch was restarted in the middle of the third one.
        let shelf = try WatchShelf(folder: folder)
        XCTAssertEqual(shelf.clips(), [earlier, later, now])
        shelf.remove(earlier.id)
        XCTAssertEqual(shelf.clips(), [later, now])
    }

    /// The watch stopped right at the start: nothing was heard, so there is
    /// nothing to send. The one being recorded has not written its first frame.
    func testAFileWithoutASoundIsNotSent() throws {
        let empty = WatchClip(recordedAt: Date(timeIntervalSince1970: 1_000))
        let whole = WatchClip(recordedAt: Date(timeIntervalSince1970: 2_000))
        let now = WatchClip(recordedAt: Date(timeIntervalSince1970: 3_000))
        let shelf = try WatchShelf(folder: folder)
        try Data().write(to: shelf.url(of: empty))
        try Data([1]).write(to: shelf.url(of: whole))
        try Data().write(to: shelf.url(of: now))
        shelf.removeEmpty(except: now.id)
        XCTAssertEqual(shelf.clips(), [whole, now])
    }

    func testAnAnswerArrivesAsItWasSaid() {
        let id = UUID()
        for answer in [WatchAnswer.kept(id, writing: true), .kept(id, writing: false), .words(id, "Milk, bread"), .noWords(id), .notYourVoice(id)] {
            XCTAssertEqual(WatchAnswer(userInfo: answer.userInfo), answer)
        }
        XCTAssertNil(WatchAnswer(userInfo: [:]))
        guard case let .words(_, text)? = WatchAnswer(userInfo: WatchAnswer.words(id, String(repeating: "word ", count: 9_000)).userInfo)
        else { return XCTFail("a long dictation has words, too") }
        XCTAssertEqual(text.count, WatchAnswer.longestText + 1)
        XCTAssertTrue(text.hasSuffix("…"))
    }

    /// The watch has its own copy of five colours: it cannot read the
    /// iPhone's, which change with light and dark.
    func testTheWatchHasTheDarkColoursOfTheIPhone() throws {
        let tokens = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../OpenRamble/UI/Tokens.swift")
        let lines = try String(contentsOf: tokens, encoding: .utf8).split(separator: "\n")
        for (name, hex) in [("ink", WatchPalette.inkHex), ("caption", WatchPalette.captionHex),
                            ("raised", WatchPalette.raisedHex), ("live", WatchPalette.liveHex)] {
            let line = try XCTUnwrap(lines.first { $0.contains("static var \(name): UIColor") }, name)
            XCTAssertTrue(line.contains("dark: rgb(0x\(String(format: "%06X", hex)))"), String(line))
        }
        let dot = try XCTUnwrap(lines.first { $0.contains("static let dot = Color") })
        XCTAssertTrue(dot.contains("0x\(String(format: "%06X", WatchPalette.dotHex))"), String(dot))
    }
}
