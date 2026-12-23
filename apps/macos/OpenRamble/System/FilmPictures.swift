import Accelerate
import AVFoundation
import DictationCore
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Pictures out of a screen recording, for an agent that reads its words.
///
/// They lie in the recording's own folder and go to the Trash with it. The same
/// recording gives the same names, so asking twice makes nothing twice, and a
/// text that was pasted earlier still finds its pictures.
enum FilmPictures {
    static let folderName = "Pictures"
    /// The longer side. Small letters stay readable, and an agent makes a
    /// larger picture smaller anyway.
    private static let longestSide = 1_920.0

    /// - Returns: what the screen showed, by the utterance it belongs to.
    static func make(
        from film: URL, for utterances: [MeetingUtterance], in folder: URL
    ) async throws -> [MeetingUtterance.ID: [RecordingPictures.Picture]] {
        let said = utterances.filter { $0.end > $0.start }.sorted { $0.start < $1.start }
        guard !said.isEmpty else { return [:] }
        let asset = try LocalRecordingAsset.make(url: film)
        let frames = try await frames(of: asset)
        let moments = RecordingPictures.moments(in: frames.map(\.dots), sentences: said.map { $0.start...$0.end })
        guard !moments.isEmpty else { return [:] }

        if !FileManager.default.fileExists(atPath: folder.path) {
            // Only this one: a recording that was deleted meanwhile stays deleted.
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.maximumSize = CGSize(width: longestSide, height: longestSide)

        var pictures: [MeetingUtterance.ID: [RecordingPictures.Picture]] = [:]
        for moment in moments {
            try Task.checkCancellation()
            let file = folder.appending(path: name(at: moment.time), directoryHint: .notDirectory)
            if !FileManager.default.fileExists(atPath: file.path) {
                // The time of the frame itself: where the film ends before the
                // sound, there is nothing to ask for any later.
                let frame = frames[Int((moment.time * Double(RecordingPictures.perSecond)).rounded())]
                try write(try await generator.image(at: frame.time).image, to: file)
            }
            pictures[said[moment.sentence].id, default: []].append(.init(time: moment.time, path: file.path))
        }
        return pictures
    }

    /// `1-04-25.jpg` is one minute and 4.25 seconds into the film.
    static func name(at time: TimeInterval) -> String {
        let hundredths = Int((time * 100).rounded())
        return String(format: "%d-%02d-%02d.jpg", hundredths / 6_000, hundredths / 100 % 60, hundredths % 100)
    }

    /// What the screen showed at a moment, small and gray, and since when.
    private struct Frame {
        var dots: [UInt8]
        var time: CMTime
    }

    /// The film evenly in time. A screen that stands still sends no frames, so
    /// each moment shows the last one before it.
    private static func frames(of asset: AVURLAsset) async throws -> [Frame] {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { return [] }
        let seconds = try await asset.load(.duration).seconds
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return [] }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }

        var frames: [Frame] = []
        var newest: (picture: CVPixelBuffer, time: CMTime)?
        func fill(until time: TimeInterval) {
            while Double(frames.count) / Double(RecordingPictures.perSecond) < time {
                if let shown = newest {
                    frames.append(Frame(dots: small(shown.picture), time: shown.time))
                    newest = nil
                } else if let last = frames.last {
                    frames.append(last)
                } else {
                    return
                }
            }
        }
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let picture = CMSampleBufferGetImageBuffer(sample) else { continue }
            let time = CMSampleBufferGetPresentationTimeStamp(sample)
            fill(until: time.seconds)
            newest = (picture, time)
        }
        if reader.status == .failed { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
        fill(until: seconds)
        return frames
    }

    /// Only how light it is, `RecordingPictures.width` by `height`.
    private static func small(_ frame: CVPixelBuffer) -> [UInt8] {
        let width = RecordingPictures.width
        let height = RecordingPictures.height
        var dots = [UInt8](repeating: 0, count: width * height)
        CVPixelBufferLockBaseAddress(frame, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        guard let light = CVPixelBufferGetBaseAddressOfPlane(frame, 0) else { return dots }
        var source = vImage_Buffer(
            data: light,
            height: vImagePixelCount(CVPixelBufferGetHeightOfPlane(frame, 0)),
            width: vImagePixelCount(CVPixelBufferGetWidthOfPlane(frame, 0)),
            rowBytes: CVPixelBufferGetBytesPerRowOfPlane(frame, 0)
        )
        dots.withUnsafeMutableBytes { bytes in
            var target = vImage_Buffer(
                data: bytes.baseAddress, height: vImagePixelCount(height),
                width: vImagePixelCount(width), rowBytes: width
            )
            _ = vImageScale_Planar8(&source, &target, nil, vImage_Flags(kvImageHighQualityResampling))
        }
        return dots
    }

    private static func write(_ image: CGImage, to file: URL) throws {
        // Whole or not at all: a half written picture would be taken for a
        // finished one the next time. Its own name, because the same pictures
        // can be asked for twice at once.
        let draft = file.appendingPathExtension(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: draft) }
        guard let place = CGImageDestinationCreateWithURL(draft as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(place, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(place) else { throw CocoaError(.fileWriteUnknown) }
        _ = try FileManager.default.replaceItemAt(file, withItemAt: draft)
    }
}
