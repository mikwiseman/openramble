import AVFoundation
import DictationAudio
import DictationCore
import XCTest

/// A recording that leaves the Mac as one file: what it says, that the whole
/// sound is in it, and that it never takes another file's place.
@MainActor
final class RecordingPageTests: XCTestCase {
    private func scratch() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "page-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    private func recording(_ title: String? = "Plans: spring", state: MeetingTranscriptionState = .complete) -> MeetingRecordingMetadata {
        MeetingRecordingMetadata(
            startedAt: Date(timeIntervalSince1970: 1_756_900_000), duration: 125, title: title,
            systemAudio: SystemAudioSummary(wasRequested: true, everDeliveredBuffers: true, everDeliveredAudio: true),
            endReason: .stoppedByUser, transcriptionState: state
        )
    }

    private func said(_ text: String, _ channel: MeetingChannel = .microphone, at start: TimeInterval = 0, by speaker: String? = nil, failed: Bool = false) -> MeetingUtterance {
        MeetingUtterance(channel: channel, start: start, end: start + 4, text: text, isFailed: failed, speakerID: speaker)
    }

    /// A recording on disk as the app leaves it, with a tone on one side only.
    private func stored(_ meta: MeetingRecordingMetadata, _ utterances: [MeetingUtterance], in root: URL, seconds: Int = 3) throws -> MeetingStore {
        let store = MeetingStore(root: root)
        try store.write(meta)
        try store.write(MeetingTranscript(utterances: utterances), for: meta.id)
        let writer = MeetingWriter(directory: store.directory(for: meta.id))
        try writer.open()
        let tone = (0..<seconds * 16_000).map { Float(sin(Double($0) * 0.05)) * 0.4 }
        try writer.append(microphone: tone, system: [Float](repeating: 0, count: tone.count))
        try writer.finish()
        return store
    }

    func testTheReaderIsSomebodyElseSoYouBecomesMe() {
        let page = RecordingPage(recording(), utterances: [
            said("Good, at two.", at: 9), said("The lease stays.", .system, at: 3), said("  ", at: 6), said("", .system, at: 12, failed: true),
        ])
        XCTAssertEqual(page.lines.map(\.speaker), ["Others", "Me", "Others"])
        XCTAssertEqual(page.lines.map(\.text), ["The lease stays.", "Good, at two.", ""], "in order, without silence, and a hole stays visible")
        XCTAssertEqual(page.title, "Plans: spring")
        XCTAssertTrue(page.when.hasSuffix(" · 2 min"), page.when)
    }

    func testVoicesKeepTheNamesThePersonGaveThem() {
        var meeting = recording()
        meeting.speakerNames = ["Speaker 1": "Anna"]
        let page = RecordingPage(meeting, utterances: [said("Hello.", by: "Speaker 1"), said("Hi.", at: 5, by: "Speaker 2")])
        XCTAssertEqual(page.lines.map(\.speaker), ["Anna", "Speaker 2"])

        let before = L10n.shared.language
        defer { L10n.shared.language = before }
        L10n.shared.language = .german
        XCTAssertEqual(RecordingPage(meeting, utterances: [said("Hallo.", by: "Speaker 1"), said("Hi.", at: 5, by: "Speaker 2")]).lines.last?.speaker, "Sprecher 2")
    }

    func testOneVoiceNeedsNoNameBesideEveryParagraph() {
        XCTAssertEqual(RecordingPage(recording(), utterances: [said("One."), said("Two.", at: 5)]).lines.map(\.speaker), ["", ""])
        var file = recording()
        file.importLanguage = .automatic
        XCTAssertEqual(RecordingPage(file, utterances: [said("One."), said("Two.", at: 5)]).lines.map(\.speaker), ["", ""])
    }

    func testARecordingWithoutANameIsCalledByItsMoment() {
        let page = RecordingPage(recording(nil), utterances: [said("One.")])
        XCTAssertEqual(page.title, RecordingTime.moment(Date(timeIntervalSince1970: 1_756_900_000)))
        XCTAssertEqual(page.when, "2 min", "the moment is not said twice")
    }

    func testTheSummaryOpensThePageUnlessNotesWereWritten() {
        var meeting = recording()
        meeting.summary = MeetingSummary(overview: "The shop opens in spring.", actionItems: ["Anna calls the printer."])
        let before = L10n.shared.language
        defer { L10n.shared.language = before }
        L10n.shared.language = .russian
        XCTAssertEqual(
            RecordingPage(meeting, utterances: [said("Да.")]).notes,
            "The shop opens in spring.\n\n## Сделать\n\n- [ ] Anna calls the printer."
        )
        XCTAssertEqual(RecordingPage(meeting, utterances: [said("Да.")], notes: "Mine").notes, "Mine")
        XCTAssertNil(RecordingPage(recording(), utterances: [said("Да.")]).notes)
    }

    func testAnUnfinishedRecordingSaysSo() {
        XCTAssertEqual(RecordingPage(recording(state: .partial), utterances: [said("One.")]).words.unfinished, "Partial transcript")
        XCTAssertNil(RecordingPage(recording(), utterances: [said("One.")]).words.unfinished)
    }

    func testTheWholeSoundIsInTheFile() throws {
        let folder = try scratch()
        let meta = recording()
        let store = try stored(meta, [said("We open in spring.")], in: folder.appending(path: "Recordings"), seconds: 40)
        let file = try RecordingPage.make(meta, from: store, at: .folder(folder))

        let html = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(html.contains("We open in spring."))
        XCTAssertTrue(html.hasSuffix("</html>\n") || html.hasSuffix("</html>"), "the page is whole")
        let longest = try XCTUnwrap(html.matches(of: /[A-Za-z0-9+\/]{20000,}={0,2}/).map(\.output).first { $0.hasPrefix("AAAA") })
        let sound = folder.appending(path: "back.m4a")
        try XCTUnwrap(Data(base64Encoded: String(longest)), "the pieces join without a seam").write(to: sound)
        let heard = try AVAudioFile(forReading: sound)
        XCTAssertEqual(Double(heard.length) / heard.processingFormat.sampleRate, 40, accuracy: 0.2)
        XCTAssertEqual(heard.processingFormat.channelCount, 1, "both sides play in both ears")
        XCTAssertFalse(try RecordingPage(meta, utterances: [said("One.")], peaks: Data(contentsOf: XCTUnwrap(store.peaksURL(for: meta.id)))).loudness.isEmpty)
        let left = try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path).filter { $0.hasPrefix("ramble-page-") }
        XCTAssertEqual(left, [], "the small copy of the sound is gone")
    }

    func testAPageStandsBesideTheOneBeforeIt() throws {
        let folder = try scratch()
        let meta = recording()
        let store = try stored(meta, [said("One.")], in: folder.appending(path: "Recordings"))
        let first = try RecordingPage.make(meta, from: store, withSound: false, at: .folder(folder))
        let bytes = try Data(contentsOf: first)
        let second = try RecordingPage.make(meta, from: store, at: .folder(folder))
        XCTAssertEqual(try Data(contentsOf: first), bytes)
        XCTAssertFalse(first.lastPathComponent.contains(":"))
        XCTAssertEqual(second.lastPathComponent, first.deletingPathExtension().lastPathComponent + " 2.html")

        let exact = folder.appending(path: "page.html")
        try Data("old".utf8).write(to: exact)
        XCTAssertEqual(try RecordingPage.make(meta, from: store, withSound: false, at: .file(exact)), exact)
        XCTAssertTrue(try String(contentsOf: exact, encoding: .utf8).contains("One."), "an exact place is written anew")
    }

    func testAPageThatFailsLeavesNothingBehind() throws {
        let folder = try scratch()
        let pages = folder.appending(path: "Pages", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: pages, withIntermediateDirectories: true)
        let page = RecordingPage(recording(), utterances: [said("One.")], hasSound: true)
        XCTAssertThrowsError(try page.write(sound: folder.appending(path: "missing.m4a"), to: .folder(pages)))
        let kept = pages.appending(path: "kept.html")
        try Data("old".utf8).write(to: kept)
        XCTAssertThrowsError(try page.write(sound: folder.appending(path: "missing.m4a"), to: .file(kept)))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: pages.path), ["kept.html"])
        XCTAssertEqual(try String(contentsOf: kept, encoding: .utf8), "old")

        let meta = recording()
        let empty = try stored(meta, [], in: folder.appending(path: "Recordings"))
        XCTAssertThrowsError(try RecordingPage.make(meta, from: empty, at: .folder(pages))) {
            XCTAssertEqual($0 as? RecordingPage.Failure, .noWords)
        }
    }

    func testTheAppMakesThePageOpensItAndSaysWhatFailed() async throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        let meta = recording()
        _ = try stored(meta, [said("One.")], in: AppPaths(root: harness.root).recordings())
        let state = harness.makeState()
        state.reloadRecordings()
        XCTAssertFalse(state.canMakePage(of: meta.id), "its words are not read yet")
        state.loadTranscript(meta.id)
        let folder = try scratch()
        state.pagesFolder = folder

        state.makePage(of: meta.id)
        XCTAssertEqual(state.pageStep(for: meta.id), .making)
        state.forgetPage(of: meta.id)
        XCTAssertEqual(state.pageStep(for: meta.id), .making, "leaving the recording does not stop it")
        for _ in 0..<1_000 where state.pageStep(for: meta.id) == .making { try await Task.sleep(for: .milliseconds(10)) }
        guard case .made(let page) = state.pageStep(for: meta.id) else { return XCTFail("\(String(describing: state.recordingPage))") }
        XCTAssertEqual(harness.openedPages, [page])
        state.forgetPage(of: meta.id)
        XCTAssertNil(state.pageStep(for: meta.id))

        state.pagesFolder = folder.appending(path: "nowhere", directoryHint: .isDirectory)
        state.makePage(of: meta.id)
        for _ in 0..<1_000 where state.pageStep(for: meta.id) == .making { try await Task.sleep(for: .milliseconds(10)) }
        guard case .failed(let why) = state.pageStep(for: meta.id) else { return XCTFail("a missing folder is not a page") }
        XCTAssertFalse(why.isEmpty)
        XCTAssertEqual(harness.openedPages, [page], "nothing opens")
    }
}
