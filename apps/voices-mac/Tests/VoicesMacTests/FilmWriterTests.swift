import AVFoundation
import XCTest
@testable import VoicesMac

/// The film as it is written, from made-up pictures.
final class FilmWriterTests: XCTestCase {
    private let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mp4")

    override func tearDown() { try? FileManager.default.removeItem(at: file) }

    func testEveryPictureKeepsItsTime() async throws {
        let writer = try FilmWriter(file: file, width: 640, height: 480)
        // A camera in a dim room: thirty pictures, a little unevenly.
        let times: [Double] = (0 ..< 30).map { turn in
            let late: Double = turn % 2 == 0 ? 0 : 0.004
            return 100 + Double(turn) / 25 + late
        }
        for (turn, time) in times.enumerated() {
            // The camera counts by a clock of its own, half a second behind the Mac's.
            let hasFace: Bool? = turn % 10 == 0 ? turn < 15 : nil
            let picture = try picture(at: time - 0.5)
            // An encoder on a slow machine needs a moment now and then, and a camera would lose
            // the picture. Here every one goes in: this is about their times.
            let end = ContinuousClock.now + .seconds(30)
            while !writer.add(picture, at: CMTime(seconds: time, preferredTimescale: 600_000), hasFace: hasFace) {
                guard ContinuousClock.now < end else { return XCTFail("the writer took no more pictures") }
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        let film = try await writer.finish()
        XCTAssertEqual([film.pictures, film.width, film.height], [30, 640, 480])
        XCTAssertEqual(film.began, 100, accuracy: 0.0001)
        XCTAssertEqual(film.seconds, times[29] - times[0], accuracy: 0.0001)
        XCTAssertEqual(film.faces, 2.0 / 3, accuracy: 0.0001)

        let made = AVURLAsset(url: film.file)
        let pictures = try await made.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(pictures.first)
        let sound = try await made.loadTracks(withMediaType: .audio)
        XCTAssertTrue(sound.isEmpty)
        let reader = try AVAssetReader(asset: made)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        reader.startReading()
        var shown: [Double] = []
        while let one = output.copyNextSampleBuffer() { if one.numSamples > 0 { shown.append(one.presentationTimeStamp.seconds) } }
        shown.sort()
        XCTAssertEqual(shown.count, 30)
        for (one, time) in zip(shown, times) { XCTAssertEqual(one - shown[0], time - times[0], accuracy: 0.002) }
    }

    func testAFilmWithoutAPictureIsNone() async throws {
        let writer = try FilmWriter(file: file, width: 640, height: 480)
        do {
            _ = try await writer.finish()
            XCTFail("an empty film was called one")
        } catch { XCTAssertEqual(error as? EyeTrouble, .broken) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    private func picture(at seconds: Double) throws -> CMSampleBuffer {
        var pixels: CVPixelBuffer?
        CVPixelBufferCreate(nil, 640, 480, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pixels)
        let made = try XCTUnwrap(pixels)
        CVPixelBufferLockBaseAddress(made, [])
        memset(CVPixelBufferGetBaseAddress(made), Int32(seconds * 1_000) % 200, CVPixelBufferGetDataSize(made))
        CVPixelBufferUnlockBaseAddress(made, [])
        let time = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(seconds: seconds, preferredTimescale: 600_000), decodeTimeStamp: .invalid)
        return try CMSampleBuffer(imageBuffer: made, formatDescription: CMVideoFormatDescription(imageBuffer: made), sampleTiming: time)
    }
}
