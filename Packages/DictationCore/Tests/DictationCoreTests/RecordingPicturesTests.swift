import DictationCore
import XCTest

/// Which moments of a screen recording an agent gets to see.
final class RecordingPicturesTests: XCTestCase {
    private let perSecond = RecordingPictures.perSecond

    /// A gray screen with light squares of `side` dots at these places.
    private func screen(_ squares: [(x: Int, y: Int, side: Int)] = [], light: UInt8 = 230) -> [UInt8] {
        var dots = [UInt8](repeating: 90, count: RecordingPictures.width * RecordingPictures.height)
        for square in squares {
            for y in square.y..<square.y + square.side {
                for x in square.x..<square.x + square.side { dots[y * RecordingPictures.width + x] = light }
            }
        }
        return dots
    }

    private func hold(_ picture: [UInt8], _ seconds: Double) -> [[UInt8]] {
        Array(repeating: picture, count: Int(seconds * Double(perSecond)))
    }

    /// The camera picture in the corner moves all the time and says nothing.
    func testAMovingCameraPictureIsNotAChange() {
        var film: [[UInt8]] = []
        for index in 0..<80 { film.append(screen([(78, 36, 18)], light: index.isMultiple(of: 2) ? 200 : 60)) }
        let moments = RecordingPictures.moments(in: film, sentences: [0...6, 7...12, 13...19])
        XCTAssertEqual(moments.count, 1, "\(moments)")
    }

    func testNothingToLookAtGivesNothing() {
        XCTAssertEqual(RecordingPictures.moments(in: [], sentences: [0...1]), [])
        XCTAssertEqual(RecordingPictures.moments(in: hold(screen(), 4), sentences: []), [])
        XCTAssertEqual(RecordingPictures.moments(in: [[1, 2], [3]], sentences: [0...1]), [], "not a picture")
        XCTAssertEqual(RecordingPictures.moments(in: hold(screen(), 2), sentences: [5...9]), [
            .init(sentence: 0, time: 1.75),
        ], "said after the film ended")
    }

    func testTheTextNamesEachPictureUnderItsSentence() {
        let first = MeetingUtterance(channel: .microphone, start: 0, end: 4, text: "I open the menu.")
        let second = MeetingUtterance(channel: .microphone, start: 5, end: 9, text: "This one jumps away.")
        let metadata = MeetingRecordingMetadata(startedAt: Date(timeIntervalSince1970: 0), duration: 9, systemAudio: SystemAudioSummary(wasRequested: false, everDeliveredBuffers: false, everDeliveredAudio: false), captureKind: .screen)
        let markdown = MeetingTranscriptFormatter.agentMarkdown(
            metadata: metadata, utterances: [first, second],
            pictures: [second.id: [.init(time: 7, path: "/Users/a/Application Support/7.jpg")]]
        )
        XCTAssertTrue(markdown.contains("This one jumps away.\n![Screen at 00:00:07](</Users/a/Application Support/7.jpg>)\n"), markdown)
        XCTAssertTrue(markdown.contains("show the screen while this was said"))
        XCTAssertFalse(markdown.contains("being saved"))
        XCTAssertTrue(
            MeetingTranscriptFormatter.agentMarkdown(
                metadata: metadata, utterances: [first, second], picturesOnTheirWayTo: "/Users/a/Application Support/Pictures"
            ).contains("being saved in </Users/a/Application Support/Pictures>"),
            "pasted before they are ready, the text says where they will be"
        )
        XCTAssertFalse(
            MeetingTranscriptFormatter.agentMarkdown(metadata: metadata, utterances: [first, second]).localizedCaseInsensitiveContains("pictures"),
            "words alone promise no pictures"
        )
    }
}
