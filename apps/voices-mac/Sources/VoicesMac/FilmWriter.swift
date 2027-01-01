import AVFoundation

/// Writes pictures into an MP4 as they come, each with its own time.
final class FilmWriter {
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let size: CGSize
    private var first: CMTime?
    private var last = CMTime.zero
    private var pictures = 0
    private var looks = 0
    private var faces = 0

    init(file: URL, width: Int, height: Int) throws {
        size = CGSize(width: width, height: height)
        writer = try AVAssetWriter(url: file, fileType: .mp4)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            // Lips are small and quick: more than a film for people needs, and still a third of a megabyte a second.
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 2_500_000, AVVideoMaxKeyFrameIntervalKey: 30],
        ])
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else { throw EyeTrouble.broken }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? EyeTrouble.broken }
    }

    /// `time` is when the picture was taken, by the Mac's own clock. `hasFace` is nil where nobody looked for one.
    /// False where the encoder was still busy and the picture is not in the film.
    @discardableResult
    func add(_ picture: CMSampleBuffer, at time: CMTime, hasFace: Bool?) -> Bool {
        guard input.isReadyForMoreMediaData else { return false }
        // The film counts from here, also if this picture then doesn't get into it.
        if first == nil {
            writer.startSession(atSourceTime: picture.presentationTimeStamp)
            first = time
        }
        guard input.append(picture) else { return false }
        last = time
        pictures += 1
        if let hasFace {
            looks += 1
            faces += hasFace ? 1 : 0
        }
        return true
    }

    func finish() async throws -> Film {
        guard let first, pictures > 0 else { cancel(); throw EyeTrouble.broken }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? EyeTrouble.broken }
        return Film(
            file: writer.outputURL, began: first.seconds, seconds: (last - first).seconds, pictures: pictures,
            width: Int(size.width), height: Int(size.height), faces: looks == 0 ? 0 : Double(faces) / Double(looks)
        )
    }

    func cancel() {
        writer.cancelWriting()
        try? FileManager.default.removeItem(at: writer.outputURL)
    }
}
