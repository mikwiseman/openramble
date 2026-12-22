import AVFoundation
@testable import OpenRamble
import XCTest

/// What the iPhone does with a dictation from the watch, and what it says.
@MainActor
final class WatchInboxTests: XCTestCase {
    private typealias Clip = OpenRamble.WatchClip
    private typealias Answer = OpenRamble.WatchAnswer

    private var said: [Answer] = []
    private var defaults: UserDefaults!
    private let suite = "watch-inbox-tests"

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
        said = []
    }

    private func inbox(for rig: Rig) -> WatchInbox {
        let inbox = WatchInbox(defaults: defaults) { self.said.append($0) }
        inbox.open(for: rig.dictation)
        return inbox
    }

    private func arrived(_ clip: Clip) throws -> URL {
        let file = FileManager.default.temporaryDirectory.appending(path: "watch-\(UUID().uuidString)-\(clip.fileName)")
        try writeSpokenAAC(to: file, seconds: 2)
        return file
    }

    func testADictationFromTheWatchIsSavedAndItsWordsGoBack() async throws {
        let rig = await Rig(autoCopy: { _ in XCTFail("the clipboard belongs to what the person does on the iPhone") })
        defer { rig.clean() }
        await rig.engine.say("Milk and bread")
        let clip = Clip(recordedAt: Date(timeIntervalSince1970: 1_800_000_000))
        let file = try arrived(clip)

        await inbox(for: rig).receive(clip, at: file)

        let take = try XCTUnwrap(rig.store.take(clip.id))
        XCTAssertEqual(take.state, .written)
        XCTAssertEqual(take.recordedAt, clip.recordedAt)
        XCTAssertEqual(take.duration, 2, accuracy: 0.2)
        XCTAssertEqual(said, [.kept(clip.id, writing: true), .words(clip.id, take.text)])
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testAClipSentTwiceIsOneDictationAndADeletedOneStaysDeleted() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        await rig.engine.say("Milk and bread")
        let clip = Clip()
        let inbox = inbox(for: rig)
        let first = try arrived(clip), second = try arrived(clip)

        async let one: Void = inbox.receive(clip, at: first)
        async let two: Void = inbox.receive(clip, at: second)
        _ = await (one, two)
        XCTAssertEqual(rig.store.takes.count, 1)

        rig.store.delete(clip.id)
        said = []
        await inbox.receive(clip, at: try arrived(clip))
        XCTAssertTrue(rig.store.takes.isEmpty)
        XCTAssertEqual(said, [.kept(clip.id, writing: false)], "the watch may let it go")
    }

    func testTheWatchKeepsItsCopyWhileTheIPhoneCannotSave() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let clip = Clip()
        let inbox = inbox(for: rig)
        // Nothing arrived where the sound should be.
        await inbox.receive(clip, at: FileManager.default.temporaryDirectory.appending(path: "missing.aac"))
        XCTAssertTrue(said.isEmpty)
        XCTAssertTrue(rig.store.takes.isEmpty)

        await rig.engine.say("Milk and bread")
        await inbox.receive(clip, at: try arrived(clip))
        XCTAssertEqual(said.first, .kept(clip.id, writing: true), "sent again, it is saved")
    }

    /// The sound is safe and can be written again on the iPhone. The watch
    /// says so, and does not promise words any longer.
    func testTheWatchIsToldWhenWritingFails() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        await rig.engine.fail(.inferenceFailed("no memory"))
        let clip = Clip()
        await inbox(for: rig).receive(clip, at: try arrived(clip))
        XCTAssertNotNil(rig.store.take(clip.id))
        XCTAssertEqual(said, [.kept(clip.id, writing: true), .kept(clip.id, writing: false)])
    }

    func testSilenceIsSaidToo() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        await rig.engine.say("")
        let clip = Clip()
        await inbox(for: rig).receive(clip, at: try arrived(clip))
        XCTAssertEqual(said, [.kept(clip.id, writing: true), .noWords(clip.id)])
    }

    /// Dictated a week ago, while the iPhone was away: "Keep dictations for 24
    /// hours" begins when the iPhone has shown it, not when it was spoken.
    func testAnOldClipIsNotGoneBeforeAnybodySawIt() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        app.keepDictations = .twentyFourHours
        await rig.engine.say("Milk and bread")
        let clip = Clip(recordedAt: .now.addingTimeInterval(-7 * 86_400))
        await inbox(for: rig).receive(clip, at: try arrived(clip))
        app.applyRetention(now: .now.addingTimeInterval(30 * 86_400))
        XCTAssertEqual(rig.store.take(clip.id)?.hasWords, true, "nobody has opened the app yet")
        XCTAssertEqual(TakeStore(root: rig.root).take(clip.id)?.countsFrom, .distantFuture, "also after a restart")

        app.hasReader = true
        app.applyRetention()
        XCTAssertNotNil(rig.store.take(clip.id))
        app.applyRetention(now: .now.addingTimeInterval(2 * 86_400))
        XCTAssertNil(rig.store.take(clip.id))
    }

    /// Under "Never" several clips can arrive at once, and all are to be read.
    func testUnderNeverEveryClipStaysUntilItWasSeen() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        app.keepDictations = .never
        await rig.engine.say("Milk and bread")
        let clips = [Clip(), Clip(), Clip()], inbox = inbox(for: rig)
        for clip in clips { await inbox.receive(clip, at: try arrived(clip)) }
        app.applyRetention()
        XCTAssertEqual(rig.store.takes.count, 3)
        XCTAssertNil(app.stageResult)

        app.hasReader = true
        app.applyRetention()
        XCTAssertEqual(rig.store.takes.count, 3, "to go to another app with the first and come back for the second")
        app.applyRetention(now: .now.addingTimeInterval(3601))
        XCTAssert(rig.store.takes.isEmpty)
    }

    /// The app opened its model and found the clip unwritten, just when the
    /// clip itself asked to be written.
    func testAClipAskedForTwiceIsWrittenOnceAndAnEditStays() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        await rig.engine.say("Milk and bread")
        let clip = Clip()
        let kept = await rig.dictation.keep(clip, at: try arrived(clip))
        XCTAssertTrue(kept)
        let edited = Task { @MainActor in
            await rig.dictation.write(clip.id, copies: false)
            var take = try XCTUnwrap(rig.store.take(clip.id))
            take.text = "Milk and butter"
            rig.store.update(take)
        }
        await Task.yield()
        await rig.dictation.write(clip.id, copies: false)
        try await edited.value
        XCTAssertEqual(rig.store.take(clip.id)?.text, "Milk and butter")
    }

    func testTheCardOfARunningDictationIsNotTheClips() async throws {
        let card = LiveActivityController()
        let rig = await Rig(liveActivity: card, autoCopy: { _ in })
        defer { rig.clean() }
        await rig.engine.say("Milk and bread")
        await rig.dictation.start()
        let clip = Clip()
        await inbox(for: rig).receive(clip, at: try arrived(clip))
        XCTAssertEqual(rig.store.take(clip.id)?.state, .written)
        XCTAssertEqual(card.state?.stage, .listening)
        await rig.dictation.finish()
        XCTAssertEqual(card.state?.stage, .written)
    }

    /// The watch lost its power in the middle: the file ends in the middle of
    /// a frame, and everything before it is still there.
    func testARecordingCutOffInTheMiddleIsStillReadable() async throws {
        let whole = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).aac")
        defer { try? FileManager.default.removeItem(at: whole) }
        try writeSpokenAAC(to: whole, seconds: 6)
        let data = try Data(contentsOf: whole)
        try data.prefix(data.count / 2 + 7).write(to: whole)

        let file = try AVAudioFile(forReading: whole)
        let heard = try XCTUnwrap(AVAudioPCMBuffer(
            pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)
        ))
        try file.read(into: heard)
        XCTAssertEqual(Int(heard.frameLength), Int(file.length), "Everything before the cut can be read.")
        // Half of the bytes is only about half of the time.
        XCTAssertGreaterThan(Double(heard.frameLength) / file.processingFormat.sampleRate, 2)
    }
}

/// A tone in the form the watch records: AAC frames, one after another.
private func writeSpokenAAC(to url: URL, seconds: Double) throws {
    let file = try AVAudioFile(forWriting: url, settings: [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 24_000,
        AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32_000,
    ])
    let frames = AVAudioFrameCount(24_000 * seconds)
    let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames))
    buffer.frameLength = frames
    let samples = try XCTUnwrap(buffer.floatChannelData)[0]
    for index in 0 ..< Int(frames) { samples[index] = 0.2 * sin(Float(index) * 2 * .pi * 220 / 24_000) }
    try file.write(from: buffer)
}
