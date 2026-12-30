import AVFoundation
import DictationCore
import XCTest

/// The pictures an agent gets with the words of a screen recording.
@MainActor
final class FilmPicturesTests: XCTestCase {
    private func scratch() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "film-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    /// Dark on the left and light on the right, or the other way round.
    private func frame(lightLeft: Bool) throws -> CVPixelBuffer {
        var made: CVPixelBuffer?
        let attributes: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]]
        CVPixelBufferCreate(kCFAllocatorDefault, 640, 360, kCVPixelFormatType_32BGRA, attributes as CFDictionary, &made)
        let buffer = try XCTUnwrap(made)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer))
        for row in 0..<360 {
            let line = base + row * CVPixelBufferGetBytesPerRow(buffer)
            memset(line, lightLeft ? 220 : 30, 320 * 4)
            memset(line + 320 * 4, lightLeft ? 30 : 220, 320 * 4)
        }
        return buffer
    }

    /// Eight seconds of sound. The screen turns round after four, and as
    /// nothing moves after that, no more frames come.
    private func film(at url: URL) async throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let writer = try ScreenMovieWriter(url: url, width: 640, height: 360)
        let second = [Float](repeating: 0.1, count: 16_000)
        for index in 0..<8 {
            if index < 6 {
                // Made for a live screen, the writer says no while it is busy.
                let picture = try frame(lightLeft: index < 4)
                let time = CMTime(value: CMTimeValue(index), timescale: 1)
                var taken = writer.appendVideo(picture, at: time)
                for _ in 0..<6_000 where !taken {
                    try await Task.sleep(for: .milliseconds(10))
                    taken = writer.appendVideo(picture, at: time)
                }
                XCTAssertTrue(taken)
            }
            XCTAssertTrue(writer.appendAudio(microphone: second, system: [], startFrame: index * 16_000))
        }
        try await writer.finish()
    }

    private let said = [
        MeetingUtterance(channel: .microphone, start: 0.5, end: 3, text: "It is light here."),
        MeetingUtterance(channel: .microphone, start: 5, end: 7.8, text: "And now it is not."),
    ]

    private func isLightLeft(_ path: String) throws -> Bool {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(URL(filePath: path) as CFURL, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(image.width, 640)
        var dots = [UInt8](repeating: 0, count: image.width * image.height)
        let context = try XCTUnwrap(CGContext(
            data: &dots, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let middle = image.height / 2 * image.width
        return dots[middle + image.width / 4] > dots[middle + image.width * 3 / 4]
    }

    func testEachSentenceShowsTheScreenItWasSaidAbout() async throws {
        let folder = try scratch()
        let url = folder.appending(path: "film.mp4")
        try await film(at: url)
        let place = folder.appending(path: FilmPictures.folderName, directoryHint: .isDirectory)

        let pictures = try await FilmPictures.make(from: url, for: said, in: place)
        let before = try XCTUnwrap(pictures[said[0].id]?.last)
        let after = try XCTUnwrap(pictures[said[1].id]?.last)
        XCTAssertTrue(try isLightLeft(before.path))
        XCTAssertFalse(try isLightLeft(after.path), "the film ends before the sound, and its last picture still stands")

        let files = try FileManager.default.contentsOfDirectory(atPath: place.path).sorted()
        XCTAssertEqual(files, pictures.values.flatMap { $0 }.map { FilmPictures.name(at: $0.time) }.sorted(), "nothing half made is left")
        let again = try await FilmPictures.make(from: url, for: said, in: place)
        XCTAssertEqual(again, pictures)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: place.path).sorted(), files)
    }

    func testTheNameSaysTheMoment() {
        XCTAssertEqual(FilmPictures.name(at: 64.25), "1-04-25.jpg")
        XCTAssertEqual(FilmPictures.name(at: 0.75), "0-00-75.jpg")
        XCTAssertEqual(FilmPictures.name(at: 3_725), "62-05-00.jpg")
    }

    func testForAnAIAppTheWordsComeAtOnceAndThePicturesJoinThem() async throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        let store = try MeetingStore(root: AppPaths(root: harness.root).recordings())
        let screen = MeetingRecordingMetadata(
            startedAt: Date(timeIntervalSince1970: 1_756_900_000), duration: 8,
            systemAudio: SystemAudioSummary(wasRequested: false, everDeliveredBuffers: false, everDeliveredAudio: false),
            endReason: .stoppedByUser, transcriptionState: .complete, captureKind: .screen,
            videoFileName: MeetingStore.videoFileName
        )
        try store.write(screen)
        try store.write(MeetingTranscript(utterances: said), for: screen.id)
        try await film(at: store.directory(for: screen.id).appending(path: MeetingStore.videoFileName))
        let state = harness.makeState()
        state.reloadRecordings()
        state.loadTranscript(screen.id)

        state.copyForAgent(screen.id)
        XCTAssertEqual(harness.copied.count, 1)
        let folder = store.directory(for: screen.id).appending(path: FilmPictures.folderName).path
        XCTAssertFalse(harness.copied[0].contains("![Screen at"))
        XCTAssertTrue(harness.copied[0].contains("being saved in <\(folder)>"), "pasted at once, it still says where to look: \(harness.copied[0])")
        for _ in 0..<6_000 where harness.copied.count == 1 { try await Task.sleep(for: .milliseconds(10)) }
        let text = try XCTUnwrap(harness.copied.last)
        XCTAssertTrue(text.contains("And now it is not.\n![Screen at"), text)
        XCTAssertTrue(text.contains("(<\(folder)/"), "in the recording's own folder, so they are deleted with it: \(text)")
        XCTAssertFalse(text.contains("being saved"), text)
    }
}
