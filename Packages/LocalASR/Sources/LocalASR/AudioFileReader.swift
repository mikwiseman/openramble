import AVFoundation
import CoreMedia
import Foundation

/// Converts file audio to mono 16 kHz Float32. The cursor retains converter
/// state across reads, including the resampler's final buffered samples.
public struct AudioFileReader: Sendable {
    public static let targetSampleRate: Double = 16_000
    public init() {}

    public enum Failure: Error, Sendable, Equatable {
        case unreadable(String)
        case emptyFile
        case durationExceeded(actual: TimeInterval, maximum: TimeInterval)
        case conversionFailed(String)
    }

    /// All channels together, or only `channel`: a recorded call has the person
    /// on one and the others on the next.
    public func samples(
        from url: URL, channel: Int? = nil, maximumDuration: TimeInterval? = nil
    ) throws -> [Float] {
        try Task.checkCancellation()
        let cursor = try AudioFileCursor(url: url, channel: channel, maximumDuration: maximumDuration)
        var result: [Float] = []
        while true {
            try Task.checkCancellation()
            let chunk = try cursor.read(frames: 16_384)
            if chunk.isEmpty { return result }
            result.append(contentsOf: chunk)
        }
    }

    /// The app's file-backed dictation path must not block an actor or the UI
    /// while restoring PCM whose in-memory copy was released during capture.
    public func samplesOnDiskQueue(from url: URL, maximumDuration: TimeInterval? = nil) async throws -> [Float] {
        try Task.checkCancellation()
        let stream = try await AudioFileStream(url: url, maximumDuration: maximumDuration)
        var result: [Float] = []
        while true {
            try Task.checkCancellation()
            let chunk = try await stream.read(frames: 16_384)
            if chunk.isEmpty { return result }
            result.append(contentsOf: chunk)
        }
    }

    protocol SampleCursor: AnyObject, Sendable {
        var duration: TimeInterval { get }
        func read(frames: Int) throws -> [Float]
    }

    /// Either local to one synchronous call or owned by AudioFileStream and
    /// accessed exclusively on LocalTranscriber's serial disk queue.
    final class AudioFileCursor: SampleCursor, @unchecked Sendable {
        let duration: TimeInterval
        private let file: AVAudioFile
        private let outputFormat: AVAudioFormat
        private let converter: AVAudioConverter?
        private let input: AVAudioPCMBuffer
        private var ended = false
        private var didReadFrames = false
        private var readError: Error?

        init(url: URL, channel: Int? = nil, maximumDuration: TimeInterval? = nil) throws {
            do { file = try AVAudioFile(forReading: url) }
            catch { throw Failure.unreadable(error.localizedDescription) }
            guard file.length > 0 else { throw Failure.emptyFile }
            let source = file.processingFormat
            guard source.sampleRate > 0 else { throw Failure.conversionFailed("invalid sample rate") }
            duration = Double(file.length) / source.sampleRate
            if let maximumDuration, duration > maximumDuration {
                throw Failure.durationExceeded(actual: duration, maximum: maximumDuration)
            }
            guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                sampleRate: targetSampleRate, channels: 1, interleaved: false),
                  let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: 16_384) else {
                throw Failure.conversionFailed("couldn't allocate conversion buffers")
            }
            self.input = input
            outputFormat = target
            if source == target {
                converter = nil
            } else {
                guard let converter = AVAudioConverter(from: source, to: target) else {
                    throw Failure.conversionFailed("couldn't create an audio converter")
                }
                if let channel, channel < source.channelCount {
                    converter.channelMap = [NSNumber(value: channel)]
                } else {
                    // The default remaps channel zero; it does not mix stereo.
                    // Meeting files can carry the other speaker only on the right.
                    converter.downmix = true
                }
                self.converter = converter
            }
        }

        func read(frames: Int) throws -> [Float] {
            guard frames > 0, frames <= Int(UInt32.max) else {
                throw Failure.conversionFailed("invalid read size")
            }
            if ended { return [] }
            guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: AVAudioFrameCount(frames)) else {
                throw Failure.conversionFailed("couldn't allocate the read buffer")
            }
            if let converter {
                // Compressed formats can take a priming pass that produces 0 output
                // frames before the first PCM arrives; returning [] early would look
                // like EOF to callers.
                for _ in 0..<16 {
                    output.frameLength = 0
                    var error: NSError?
                    let status = converter.convert(to: output, error: &error) { [self] requested, state in
                        guard requested > 0 else {
                            state.pointee = .noDataNow
                            return nil
                        }
                        guard file.framePosition < file.length else {
                            state.pointee = .endOfStream
                            return nil
                        }
                        do {
                            let remaining = file.length - file.framePosition
                            let count = min(AVAudioFrameCount(requested), input.frameCapacity,
                                            AVAudioFrameCount(min(remaining, Int64(UInt32.max))))
                            guard count > 0 else {
                                state.pointee = .endOfStream
                                return nil
                            }
                            try file.read(into: input, frameCount: count)
                            if input.frameLength == 0 {
                                state.pointee = .endOfStream
                                return nil
                            }
                            didReadFrames = true
                            state.pointee = .haveData
                            return input
                        } catch {
                            let ns = error as NSError
                            // Compressed VBR/AAC files can overestimate `file.length` by a few
                            // frames and report EOF on the final packet.
                            if didReadFrames, ns.domain == NSOSStatusErrorDomain,
                               ns.code == Int(kAudioFileEndOfFileError) {
                                state.pointee = .endOfStream
                                return nil
                            }
                            readError = error
                            state.pointee = .endOfStream
                            return nil
                        }
                    }
                    if let readError { throw Failure.unreadable(readError.localizedDescription) }
                    if let error { throw Failure.conversionFailed(error.localizedDescription) }
                    guard status != .error else { throw Failure.conversionFailed("audio conversion failed") }
                    if status == .endOfStream { ended = true }
                    if output.frameLength > 0 {
                        guard let channel = output.floatChannelData?[0] else {
                            throw Failure.conversionFailed("no channel data")
                        }
                        return Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
                    }
                    if ended || status != .haveData { return [] }
                }
                ended = true
                return []
            } else {
                if file.framePosition >= file.length { ended = true; return [] }
                let count = AVAudioFrameCount(min(Int64(frames), file.length - file.framePosition))
                do { try file.read(into: output, frameCount: count) }
                catch {
                    let ns = error as NSError
                    if didReadFrames, ns.domain == NSOSStatusErrorDomain,
                       ns.code == Int(kAudioFileEndOfFileError) {
                        ended = true
                        return []
                    }
                    throw Failure.unreadable(error.localizedDescription)
                }
                if output.frameLength == 0 { ended = true; return [] }
                didReadFrames = true
                guard let channel = output.floatChannelData?[0] else {
                    throw Failure.conversionFailed("no channel data")
                }
                return Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
            }
        }
    }

    /// Streams audio through `AVAssetReader` + `AVAssetReaderAudioMixOutput`.
    ///
    /// Covers containers and codecs `AVAudioFile` cannot decode or only reads
    /// track one of: `.mov` on iOS, Opus in `.mp4`, Spatial/APAC audio, and
    /// multi-track recordings such as layered Voice Memos (`.qta`/`.m4a`).
    final class AssetCursor: SampleCursor, @unchecked Sendable {
        let duration: TimeInterval
        private let reader: AVAssetReader
        private let output: AVAssetReaderAudioMixOutput
        private var stash: [Float] = []
        private var stashOffset = 0
        private var ended = false

        private init(duration: TimeInterval, reader: AVAssetReader, output: AVAssetReaderAudioMixOutput) {
            self.duration = duration
            self.reader = reader
            self.output = output
        }

        deinit {
            if reader.status == .reading {
                reader.cancelReading()
            }
        }

        static func open(url: URL, maximumDuration: TimeInterval? = nil) async throws -> AssetCursor {
            let asset: AVURLAsset
            do { asset = try LocalAudioAsset.make(url: url) }
            catch { throw Failure.unreadable(error.localizedDescription) }

            let tracks: [AVAssetTrack]
            let assetDuration: CMTime
            do {
                tracks = try await asset.loadTracks(withMediaType: .audio)
                assetDuration = try await asset.load(.duration)
            } catch {
                throw Failure.unreadable(error.localizedDescription)
            }
            guard !tracks.isEmpty else { throw Failure.emptyFile }

            var seconds = assetDuration.isNumeric ? assetDuration.seconds : 0
            if !(seconds.isFinite && seconds > 0) {
                var maxTrack = 0.0
                for track in tracks {
                    if let range = try? await track.load(.timeRange), range.duration.isNumeric {
                        maxTrack = max(maxTrack, range.duration.seconds)
                    }
                }
                seconds = maxTrack
            }
            guard seconds.isFinite, seconds > 0 else { throw Failure.emptyFile }
            if let maximumDuration, seconds > maximumDuration {
                throw Failure.durationExceeded(actual: seconds, maximum: maximumDuration)
            }

            let reader: AVAssetReader
            do { reader = try AVAssetReader(asset: asset) }
            catch { throw Failure.unreadable(error.localizedDescription) }

            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: targetSampleRate,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsNonInterleaved: false,
            ]
            let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: settings)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else {
                throw Failure.conversionFailed("couldn't configure asset audio output")
            }
            reader.add(output)
            guard reader.startReading() else {
                throw Failure.unreadable(reader.error?.localizedDescription ?? "couldn't start reading audio")
            }
            return AssetCursor(duration: seconds, reader: reader, output: output)
        }

        func read(frames: Int) throws -> [Float] {
            guard frames > 0, frames <= Int(UInt32.max) else {
                throw Failure.conversionFailed("invalid read size")
            }
            while stash.count - stashOffset < frames && !ended {
                if stashOffset > 0 && stashOffset >= stash.count {
                    stash.removeAll(keepingCapacity: true)
                    stashOffset = 0
                }
                guard let sampleBuffer = output.copyNextSampleBuffer() else {
                    if reader.status == .failed {
                        throw Failure.unreadable(reader.error?.localizedDescription ?? "audio decoding failed")
                    }
                    ended = true
                    break
                }
                guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
                let bytes = CMBlockBufferGetDataLength(block)
                let count = bytes / MemoryLayout<Float>.size
                guard count > 0 else { continue }
                let start = stash.count
                stash.append(contentsOf: repeatElement(0, count: count))
                let copyStatus = stash.withUnsafeMutableBytes { raw -> OSStatus in
                    guard let base = raw.baseAddress else { return -1 }
                    return CMBlockBufferCopyDataBytes(
                        block,
                        atOffset: 0,
                        dataLength: count * MemoryLayout<Float>.size,
                        destination: base.advanced(by: start * MemoryLayout<Float>.size)
                    )
                }
                guard copyStatus == kCMBlockBufferNoErr else {
                    throw Failure.conversionFailed("couldn't copy decoded audio bytes (\(copyStatus))")
                }
            }
            let available = stash.count - stashOffset
            guard available > 0 else { return [] }
            let take = min(frames, available)
            let result = Array(stash[stashOffset..<(stashOffset + take)])
            stashOffset += take
            if stashOffset >= stash.count {
                stash.removeAll(keepingCapacity: true)
                stashOffset = 0
            } else if stashOffset >= 65_536 {
                stash.removeFirst(stashOffset)
                stashOffset = 0
            }
            return result
        }
    }

    /// Video and QuickTime containers where `AVAssetReader` handles multi-track
    /// audio and codecs (such as MOV on iOS, Opus in MP4, and layered QTA) that
    /// `AVAudioFile` either rejects or only reads track one of.
    static let assetFirstExtensions: Set<String> = ["mov", "mp4", "m4v", "3gp", "qta"]
}

/// Bounded reads on a disk queue, independently of the inference queue. One
/// pending read can prepare the next batch while the current batch computes.
public final class AudioFileStream: Sendable {
    public let duration: TimeInterval
    private let cursor: any AudioFileReader.SampleCursor

    public init(url: URL, maximumDuration: TimeInterval? = nil) async throws {
        let cursor = try await Self.openCursor(url: url, maximumDuration: maximumDuration)
        self.cursor = cursor
        duration = cursor.duration
    }

    private static func openCursor(
        url: URL,
        maximumDuration: TimeInterval?
    ) async throws -> any AudioFileReader.SampleCursor {
        let ext = url.pathExtension.lowercased()
        let preferAsset: Bool
        if AudioFileReader.assetFirstExtensions.contains(ext) {
            preferAsset = true
        } else if ext == "m4a",
                  let asset = try? LocalAudioAsset.make(url: url),
                  let tracks = try? await asset.loadTracks(withMediaType: .audio),
                  tracks.count > 1 {
            preferAsset = true
        } else {
            preferAsset = false
        }

        if preferAsset {
            do {
                return try await AudioFileReader.AssetCursor.open(url: url, maximumDuration: maximumDuration)
            } catch let error as AudioFileReader.Failure {
                if case .durationExceeded = error { throw error }
                // Fall back to AVAudioFile in case the extension misled AVAssetReader.
                if let fallback = try? await LocalTranscriber.onDisk({
                    try AudioFileReader.AudioFileCursor(url: url, maximumDuration: maximumDuration)
                }) {
                    return fallback
                }
                throw error
            }
        }

        do {
            return try await LocalTranscriber.onDisk {
                try AudioFileReader.AudioFileCursor(url: url, maximumDuration: maximumDuration)
            }
        } catch let primaryError as AudioFileReader.Failure {
            if case .durationExceeded = primaryError { throw primaryError }
            // Fall back to AVAssetReader for codecs/containers AVAudioFile cannot open.
            do {
                return try await AudioFileReader.AssetCursor.open(url: url, maximumDuration: maximumDuration)
            } catch let fallbackError as AudioFileReader.Failure {
                if case .durationExceeded = fallbackError { throw fallbackError }
                // Keep the original AVAudioFile error (e.g. .emptyFile on a 0-frame WAV).
                throw primaryError
            } catch {
                throw primaryError
            }
        }
    }

    public func read(frames: Int = 16_384) async throws -> [Float] {
        try Task.checkCancellation()
        let cursor = cursor
        let result = try await LocalTranscriber.onDisk { try cursor.read(frames: frames) }
        try Task.checkCancellation()
        return result
    }
}
