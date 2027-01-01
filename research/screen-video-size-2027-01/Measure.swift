import AVFoundation
import Foundation
import VideoToolbox

private enum Failure: Error {
    case unsupported, cannotStart, stalled, noBuffer, append, incomplete, decode, wrongTimestamp
}

private struct Trial {
    let codec: AVVideoCodecType
    let fps: Int
    let gap: Int
    let reorder: Bool
    let rate: Int?
    var cap = false
    var audio = 64_000

    static func candidates(_ codec: AVVideoCodecType) -> [Trial] {
        let small = ScreenVideoQuality.small.settings(width: Screens.width, height: Screens.height)
        var trials: [Trial] = []
        if codec == .h264 {
            trials.append(Trial(codec: codec, fps: 30, gap: 2, reorder: false,
                                rate: Screens.width * Screens.height * 4, audio: 96_000))
            for choice in ScreenVideoQuality.allCases {
                let s = choice.settings(width: Screens.width, height: Screens.height)
                trials.append(Trial(codec: codec, fps: s.framesPerSecond, gap: s.keyFrameSeconds,
                                    reorder: false, rate: s.bitsPerSecond, audio: s.audioBitsPerSecond))
            }
        }
        for fps in [30, 15, 10] {
            trials.append(Trial(codec: codec, fps: fps, gap: 4, reorder: true, rate: small.bitsPerSecond, cap: true))
            trials.append(Trial(codec: codec, fps: fps, gap: 4, reorder: true, rate: nil))
        }
        return trials
    }

    var settings: [String: Any] {
        var properties: [String: Any] = [
            AVVideoExpectedSourceFrameRateKey: fps,
            AVVideoMaxKeyFrameIntervalDurationKey: gap,
            AVVideoAllowFrameReorderingKey: reorder
        ]
        if codec == .h264 { properties[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }
        if let rate {
            properties[AVVideoAverageBitRateKey] = rate
            if cap {
                // Twice the nominal rate for two seconds, in bytes.
                properties[kVTCompressionPropertyKey_DataRateLimits as String] = [rate / 2, 2]
            }
        } else {
            properties[AVVideoQualityKey] = 0.55
        }
        return [
            AVVideoCodecKey: codec, AVVideoWidthKey: Screens.width, AVVideoHeightKey: Screens.height,
            AVVideoEncoderSpecificationKey: [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder as String: true],
            AVVideoCompressionPropertiesKey: properties
        ]
    }

    var label: String {
        let mode = rate.map { String($0) + (cap ? " capped" : "") } ?? "Q 0.55"
        return "| \(codec.rawValue) | \(mode) | \(fps) | \(gap) | \(reorder ? "yes" : "no") |"
    }

    func encode(_ clip: Clip, to url: URL) async throws -> [[UInt8]] {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.movieFragmentInterval = CMTime(value: 1, timescale: 1)
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else { throw Failure.unsupported }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else { throw Failure.unsupported }
        writer.add(input)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Screens.width, kCVPixelBufferHeightKey as String: Screens.height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
        ])
        guard writer.startWriting() else { throw writer.error ?? Failure.cannotStart }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)
        guard let pool = adaptor.pixelBufferPool else { throw Failure.noBuffer }
        var source = Screens(), originals = [[UInt8]]()
        for n in 0..<(fps * Screens.seconds) {
            let deadline = ContinuousClock.now + .seconds(5)
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, ContinuousClock.now < deadline else { throw writer.error ?? Failure.stalled }
                try await Task.sleep(for: .milliseconds(1))
            }
            try autoreleasepool {
                var made: CVPixelBuffer?
                guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) == 0, let frame = made else { throw Failure.noBuffer }
                let time = CMTime(value: Int64(n), timescale: CMTimeScale(fps))
                CVPixelBufferLockBaseAddress(frame, [])
                let base = CVPixelBufferGetBaseAddress(frame)!
                let stride = CVPixelBufferGetBytesPerRow(frame)
                source.paint(base, stride: stride, clip: clip, time: time.seconds)
                originals.append(textLuma(base, stride: stride))
                CVPixelBufferUnlockBaseAddress(frame, [])
                guard adaptor.append(frame, withPresentationTime: time) else { throw writer.error ?? Failure.append }
            }
        }
        guard writer.status == .writing else { throw writer.error ?? Failure.incomplete }
        writer.endSession(atSourceTime: CMTime(value: Int64(Screens.seconds), timescale: 1))
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? Failure.incomplete }
        return originals
    }

    func measure(_ clip: Clip) async throws -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let originals = try await encode(clip, to: url)
        let asset = try LocalRecordingAsset.make(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw Failure.decode }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw Failure.decode }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? Failure.decode }
        var count = 0, error = 0.0
        while let sample = output.copyNextSampleBuffer() {
            let time = CMSampleBufferGetPresentationTimeStamp(sample)
            guard count < originals.count, abs(time.seconds * Double(fps) - Double(count)) < 0.1,
                  let frame = CMSampleBufferGetImageBuffer(sample) else { throw Failure.wrongTimestamp }
            error += squaredError(frame, originals[count])
            count += 1
        }
        guard reader.status == .completed, count == originals.count else { throw reader.error ?? Failure.incomplete }
        let pixels = count * originals[0].count
        let psnr = 10 * log10(255 * 255 * Double(pixels) / error)
        let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize!
        let mb = (Double(bytes) / Double(Screens.seconds) + Double(audio) / 8) * 0.0036
        return String(format: "%.1f | %.2f", mb, psnr)
    }
}

// The measured rectangle contains only neutral greys. Convert to video-range Y.
private func textLuma(_ base: UnsafeRawPointer, stride: Int) -> [UInt8] {
    let rect = Screens.text
    var result = [UInt8]()
    result.reserveCapacity(Int(rect.width * rect.height))
    for y in Int(rect.minY)..<Int(rect.maxY) {
        let row = base.advanced(by: y * stride).assumingMemoryBound(to: UInt8.self)
        for x in Int(rect.minX)..<Int(rect.maxX) {
            result.append(UInt8(16 + (219 * Int(row[x * 4 + 1]) + 127) / 255))
        }
    }
    return result
}

private func squaredError(_ frame: CVPixelBuffer, _ original: [UInt8]) -> Double {
    CVPixelBufferLockBaseAddress(frame, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
    let yPlane = CVPixelBufferGetBaseAddressOfPlane(frame, 0)!
    let stride = CVPixelBufferGetBytesPerRowOfPlane(frame, 0)
    let rect = Screens.text
    var i = 0, sum = 0
    for y in Int(rect.minY)..<Int(rect.maxY) {
        let row = yPlane.advanced(by: y * stride).assumingMemoryBound(to: UInt8.self)
        for x in Int(rect.minX)..<Int(rect.maxX) {
            let delta = Int(row[x]) - Int(original[i])
            sum += delta * delta
            i += 1
        }
    }
    return Double(sum)
}

@main
struct Measure {
    // Stream the same 30 fps source to an independent encoder for comparison.
    static func export(_ clip: Clip) {
        var source = Screens()
        let stride = Screens.width * 4
        var bytes = Data(count: stride * Screens.height)
        for n in 0..<(Screens.seconds * 30) {
            autoreleasepool {
                bytes.withUnsafeMutableBytes { pixels in
                    source.paint(pixels.baseAddress!, stride: stride, clip: clip, time: Double(n) / 30)
                }
                FileHandle.standardOutput.write(bytes)
            }
        }
    }

    static func main() async {
        let args = CommandLine.arguments
        if args.count > 1 {
            guard args.count == 3, args[1] == "--frames", let clip = Clip(rawValue: args[2]),
                  isatty(STDOUT_FILENO) == 0 else {
                print("Pipe --frames work or --frames film to a raw BGRA reader.")
                exit(2)
            }
            export(clip)
            return
        }
        print("| Codec | Rate | fps | Key s | Reorder | Clip | MB/h incl. audio budget | Text dB |")
        print("|---|---|---:|---:|---|---|---:|---:|")
        var completed = 0
        for codec in [AVVideoCodecType.h264, .hevc] {
            trials: for trial in Trial.candidates(codec) {
                for clip in Clip.allCases {
                    do {
                        let result = try await trial.measure(clip)
                        print("\(trial.label) \(clip.rawValue) | \(result) |")
                        completed += 1
                    } catch {
                        let failure = error as NSError
                        print("\(trial.label) \(clip.rawValue) | failed | \(failure.domain) \(failure.code) \(error.localizedDescription) |")
                        if failure.domain == AVFoundationErrorDomain && failure.code == AVError.encoderNotFound.rawValue {
                            break trials
                        }
                    }
                }
            }
        }
        if completed == 0 { exit(1) }
    }
}
