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

    func testAScreenThatNeverChangesIsShownOnce() {
        let moments = RecordingPictures.moments(in: hold(screen(), 20), sentences: [1...5, 6...12, 13...19])
        XCTAssertEqual(moments, [.init(sentence: 0, time: 5)])
    }

    func testEachChangeIsShownWithTheSentenceItBelongsTo() {
        let film = hold(screen(), 4) + hold(screen([(30, 20, 12)]), 4) + hold(screen(), 4)
        let moments = RecordingPictures.moments(in: film, sentences: [0...3, 5...7, 9...11.5])
        XCTAssertEqual(moments, [.init(sentence: 0, time: 3), .init(sentence: 1, time: 7), .init(sentence: 2, time: 11.5)])
    }

    /// An error that flashes while nobody speaks is what the next sentence is about.
    func testWhatHappensBetweenTwoSentencesBelongsToTheLaterOne() {
        let film = hold(screen(), 5) + hold(screen([(10, 40, 9)]), 2) + hold(screen(), 5)
        let moments = RecordingPictures.moments(in: film, sentences: [0...4, 8...11])
        XCTAssertTrue(moments.contains { $0.sentence == 1 && (5..<7).contains($0.time) }, "\(moments)")
    }

    /// Two screens in one long sentence are two pictures.
    func testALongSentenceShowsEveryScreen() {
        let film = hold(screen(), 5) + hold(screen([(10, 10, 20)]), 5) + hold(screen([(60, 20, 20)]), 5)
        XCTAssertEqual(RecordingPictures.moments(in: film, sentences: [0...14.5]).count, 3)
    }

    /// People point: only the arrow moved, and "this one" is where it is.
    func testAPointerThatMovedIsShownWhereTheSentenceEnds() {
        let film = hold(screen([(6, 6, 2)]), 4) + hold(screen([(60, 30, 2)]), 4)
        let moments = RecordingPictures.moments(in: film, sentences: [0...3.5, 4...7.5])
        XCTAssertEqual(moments.map(\.sentence), [0, 1])
        XCTAssertGreaterThanOrEqual(moments.last?.time ?? 0, 7)
    }

    /// The camera picture in the corner moves all the time and says nothing.
    func testAMovingCameraPictureIsNotAChange() {
        var film: [[UInt8]] = []
        for index in 0..<80 { film.append(screen([(78, 36, 18)], light: index.isMultiple(of: 2) ? 200 : 60)) }
        let moments = RecordingPictures.moments(in: film, sentences: [0...6, 7...12, 13...19])
        XCTAssertEqual(moments.count, 1, "\(moments)")
    }

    func testAnHourOfChangesStaysAtTheLimit() {
        var film: [[UInt8]] = []
        for index in 0..<200 { film += hold(screen([(index % 13 * 6, index % 7 * 6, 6 + index % 5)]), 3) }
        let sentences = (0..<200).map { Double($0 * 3)...Double($0 * 3) + 2.5 }
        let moments = RecordingPictures.moments(in: film, sentences: sentences)
        XCTAssertLessThanOrEqual(moments.count, RecordingPictures.most)
        XCTAssertGreaterThan(moments.count, 0)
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
