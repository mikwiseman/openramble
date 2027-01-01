import AVFoundation
import CoreVideo
import DictationCore
import XCTest

final class ScreenMovieWriterTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appending(path: "screen-movie-writer-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testAlignedAudioAndVideoProduceOneH264AndOneAACTrack() async throws {
        let url = directory.appending(path: MeetingStore.videoFileName)
        let temporary = url.appendingPathExtension("incomplete")
        let writer = try ScreenMovieWriter(url: temporary, width: 320, height: 180)
        let frame = try pixelBuffer(width: 320, height: 180)
        let oneSecond = [Float](repeating: 0.1, count: 16_000)

        XCTAssertTrue(writer.appendVideo(frame, at: CMTime(value: 0, timescale: 16_000)))
        XCTAssertTrue(writer.appendAudio(microphone: oneSecond, system: [], startFrame: 0))
        XCTAssertTrue(writer.appendVideo(frame, at: CMTime(value: 16_000, timescale: 16_000)))
        XCTAssertTrue(writer.appendAudio(microphone: oneSecond, system: [], startFrame: 16_000))
        try await writer.finish()

        try FileManager.default.moveItem(at: writer.outputURL, to: url)
        let asset = try LocalRecordingAsset.make(url: url)
        let playable = try await asset.load(.isPlayable)
        XCTAssertTrue(playable)
        let tracks = try await asset.load(.tracks)
        XCTAssertEqual(tracks.filter { $0.mediaType == .video }.count, 1)
        XCTAssertEqual(tracks.filter { $0.mediaType == .audio }.count, 1)

        let video = try XCTUnwrap(tracks.first { $0.mediaType == .video })
        let videoDescriptions = try await video.load(.formatDescriptions)
        let videoDescription = try XCTUnwrap(videoDescriptions.first)
        XCTAssertEqual(CMFormatDescriptionGetMediaSubType(videoDescription), kCMVideoCodecType_H264)

        let audio = try XCTUnwrap(tracks.first { $0.mediaType == .audio })
        let audioDescriptions = try await audio.load(.formatDescriptions)
        let audioDescription = try XCTUnwrap(audioDescriptions.first)
        XCTAssertEqual(CMFormatDescriptionGetMediaSubType(audioDescription), kAudioFormatMPEG4AAC)

        let format = try XCTUnwrap(CMAudioFormatDescriptionGetStreamBasicDescription(audioDescription))
        XCTAssertEqual(format.pointee.mChannelsPerFrame, 1)
        XCTAssertEqual(format.pointee.mSampleRate, 16_000)

        let duration = try await asset.load(.duration)
        XCTAssertEqual(duration.seconds, 2, accuracy: 0.1)
    }

    /// One setting that the encoder refuses, of the picture or of the sound, and the whole film is lost.
    func testEveryQualityFilmsTheScreensPeopleHave() async throws {
        for (width, height) in [(1_512, 982), (2_160, 3_840), (3_840, 2_160)] {
            let frame = try pixelBuffer(width: width, height: height)
            for quality in ScreenVideoQuality.allCases {
                let url = directory.appending(path: "\(quality)-\(width).mp4")
                let writer = try ScreenMovieWriter(url: url, width: width, height: height, quality: quality)
                for second in 0..<2 {
                    writer.appendVideo(frame, at: CMTime(value: CMTimeValue(second), timescale: 1))
                    writer.appendAudio(microphone: [Float](repeating: 0.1, count: 16_000), system: [], startFrame: second * 16_000)
                }
                try await writer.finish()
                let tracks = try await LocalRecordingAsset.make(url: url).load(.tracks)
                XCTAssertEqual(Set(tracks.map(\.mediaType)), [.video, .audio], "\(quality) at \(width) × \(height)")
            }
        }
    }

    /// Faster than any encoder takes them, as on a Mac that is busy. Nothing of
    /// the sound may be missing, and the film has to end with the last picture:
    /// ScreenCaptureKit sends no other while the screen stands still.
    func testABusyEncoderLosesNeitherTheLastPictureNorSound() async throws {
        let url = directory.appending(path: MeetingStore.videoFileName)
        let writer = try ScreenMovieWriter(url: url, width: 1_920, height: 1_080)
        let dark = try pixelBuffer(width: 1_920, height: 1_080)
        let light = try pixelBuffer(width: 1_920, height: 1_080, shade: 230)
        let blocks = 200
        let tenth = [Float](repeating: 0.1, count: 1_600)
        for index in 0..<blocks {
            if index < 60 { writer.appendVideo(dark, at: CMTime(value: CMTimeValue(index), timescale: 10)) }
            if index == 60 { writer.appendVideo(light, at: CMTime(value: 6, timescale: 1)) }
            writer.appendAudio(microphone: tenth, system: [], startFrame: index * 1_600)
        }
        try await writer.finish()

        let asset = try LocalRecordingAsset.make(url: url)
        let duration = try await asset.load(.duration)
        XCTAssertEqual(duration.seconds, Double(blocks) / 10, accuracy: 0.2)

        let pictures = try await asset.loadTracks(withMediaType: .video)
        let video = try XCTUnwrap(pictures.first)
        let shown = try await video.load(.timeRange)
        XCTAssertEqual(shown.start.seconds, 0, accuracy: 0.05, "no black beginning")
        let generator = AVAssetImageGenerator(asset: asset)
        // Exactly the moment the light picture came: with any tolerance the
        // generator may hand out the dark one before it.
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let last = try await generator.image(at: CMTime(value: 6, timescale: 1)).image
        XCTAssertGreaterThan(try brightness(of: last), 180)

        let sounds = try await asset.loadTracks(withMediaType: .audio)
        let sound = try XCTUnwrap(sounds.first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: sound, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var frames = 0
        while let sample = output.copyNextSampleBuffer() { frames += CMSampleBufferGetNumSamples(sample) }
        XCTAssertEqual(Double(frames), Double(blocks * 1_600), accuracy: 4_096, "every block of sound")
    }

    /// A microphone that doesn't start, or a full disk, ends the film before its
    /// first picture. macOS must not be asked to end what never began.
    func testAFilmThatGotNothingEndsWithoutACrash() async throws {
        let stopped = try ScreenMovieWriter(url: directory.appending(path: "stopped.mp4"), width: 320, height: 180)
        do {
            try await stopped.finish()
            XCTFail("a film without a picture is no film")
        } catch {
            XCTAssertEqual(error.localizedDescription, L10n.tr("The recording has no frames"))
        }

        let cancelled = try ScreenMovieWriter(url: directory.appending(path: "cancelled.mp4"), width: 320, height: 180)
        cancelled.cancel()
        XCTAssertNil(cancelled.writerError)
    }

    private func brightness(of image: CGImage) throws -> UInt8 {
        // The context owns its memory; a pointer to an array would be gone.
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return try XCTUnwrap(context.data).load(as: UInt8.self)
    }

    private func pixelBuffer(width: Int, height: Int, shade: Int32 = 24) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attributes as CFDictionary,
            &buffer
        )
        guard status == kCVReturnSuccess, let buffer else {
            throw NSError(domain: "ScreenMovieWriterTests", code: Int(status))
        }
        CVPixelBufferLockBaseAddress(buffer, [])
        if let base = CVPixelBufferGetBaseAddress(buffer) {
            memset(base, shade, CVPixelBufferGetDataSize(buffer))
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return buffer
    }
}
