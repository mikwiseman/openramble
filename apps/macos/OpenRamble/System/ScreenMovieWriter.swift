import AVFoundation
import CoreMedia
import CoreVideo
import DictationCore
import Foundation
import VideoToolbox

enum ScreenRecordingError: LocalizedError, Sendable {
    case noDisplay
    case notPrepared
    case alreadyRecording
    case notRecording
    case permissionDenied(String)
    case cameraRestricted
    case cameraUnavailable
    case writerUnavailable
    case writerFailed(String)

    var errorDescription: String? {
        switch self {
        case .noDisplay: return L10n.tr("No display found for recording")
        case .notPrepared: return L10n.tr("Screen recording is not prepared yet")
        case .alreadyRecording: return L10n.tr("A recording is already running")
        case .notRecording: return L10n.tr("No recording is running")
        case let .permissionDenied(name): return L10n.tr("Access denied: %@", name)
        case .cameraRestricted: return L10n.tr("Camera access is restricted on this Mac.")
        case .cameraUnavailable: return L10n.tr("Camera is unavailable")
        case .writerUnavailable: return L10n.tr("Could not prepare the recording file")
        case let .writerFailed(message): return message
        }
    }
}

/// A small AVAssetWriter boundary. All calls happen on ScreenMediaState's
/// serial media queue, except `finish`, which is called after that queue is
/// drained. Audio is deliberately one AAC track: the aligned microphone and
/// system channels are mixed before encoding.
final class ScreenMovieWriter: @unchecked Sendable {
    let outputURL: URL
    let width: Int
    let height: Int
    let frameInterval: CMTime

    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let audioInput: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let audioFormat: CMAudioFormatDescription
    private var started = false
    private var finished = false
    private var lastVideoTime = CMTime.invalid
    private var error: Error?

    /// What the encoder had no room for yet. Of the pictures only the newest
    /// matters, but it must not be lost: a screen that stands still sends no
    /// other, and the film would go on showing what was there before it.
    private var waitingPicture: (buffer: CVPixelBuffer, time: CMTime)?
    /// Of the sound, all of it, in order.
    private var waitingSound: [CMSampleBuffer] = []

    init(url: URL, width: Int, height: Int, quality: ScreenVideoQuality = .small) throws {
        let settings = quality.settings(width: width, height: height)
        frameInterval = CMTime(value: 1, timescale: CMTimeScale(settings.framesPerSecond))
        outputURL = url
        self.width = width
        self.height = height
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = false
        if #available(macOS 14.0, *) {
            writer.movieFragmentInterval = CMTime(seconds: 1, preferredTimescale: 600)
        }

        func videoSettings(evenQuality: Bool) -> [String: Any] {
            var compression: [String: Any] = [
                AVVideoAverageBitRateKey: settings.bitsPerSecond,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoExpectedSourceFrameRateKey: settings.framesPerSecond,
                // A last picture may have no successor for minutes. Keep
                // it available to the fragment writer in display order.
                AVVideoAllowFrameReorderingKey: false,
                AVVideoMaxKeyFrameIntervalDurationKey: settings.keyFrameSeconds,
            ]
            // With both, an encoder that knows the quality goes by it.
            if evenQuality { compression[kVTCompressionPropertyKey_Quality as String] = settings.quality }
            return [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoCompressionPropertiesKey: compression,
            ]
        }
        let even = videoSettings(evenQuality: true)
        let takesQuality = writer.canApply(outputSettings: even, forMediaType: .video)
        let video = AVAssetWriterInput(
            mediaType: .video, outputSettings: takesQuality ? even : videoSettings(evenQuality: false)
        )
        video.expectsMediaDataInRealTime = true
        guard writer.canAdd(video) else { throw ScreenRecordingError.writerUnavailable }
        writer.add(video)

        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: settings.audioBitsPerSecond,
        ]
        let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
        audio.expectsMediaDataInRealTime = true
        guard writer.canAdd(audio) else { throw ScreenRecordingError.writerUnavailable }
        writer.add(audio)

        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        ]
        guard let description = Self.makeAudioFormatDescription() else {
            throw ScreenRecordingError.writerUnavailable
        }
        self.writer = writer
        videoInput = video
        audioInput = audio
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video,
                                                        sourcePixelBufferAttributes: attributes)
        audioFormat = description
    }

    var writerError: Error? { error ?? writer.error }

    /// - Returns: whether the picture is in the film. One that isn't waits, for
    ///   the next sound, a newer picture, or the end.
    @discardableResult
    func appendVideo(_ pixelBuffer: CVPixelBuffer, at presentationTime: CMTime) -> Bool {
        guard !finished, presentationTime.isValid, startIfNeeded() else { return false }
        // The first picture opens the film. One that takes its place while it
        // waits opens it too, instead of leaving a black beginning.
        let opens = lastVideoTime.isValid ? nil : waitingPicture?.time
        waitingPicture = (pixelBuffer, opens ?? presentationTime)
        return writeWaitingPicture()
    }

    @discardableResult
    private func writeWaitingPicture() -> Bool {
        guard let waiting = waitingPicture, writer.status == .writing, videoInput.isReadyForMoreMediaData else { return false }
        let time = lastVideoTime.isValid && waiting.time <= lastVideoTime
            ? lastVideoTime + frameInterval
            : waiting.time
        waitingPicture = nil
        guard adaptor.append(waiting.buffer, withPresentationTime: time) else {
            error = writer.error ?? ScreenRecordingError.writerFailed(L10n.tr("Could not write a screen frame"))
            return false
        }
        lastVideoTime = time
        return true
    }

    /// - Returns: whether no sound is left waiting.
    @discardableResult
    private func writeWaitingSound() -> Bool {
        while let sample = waitingSound.first {
            guard writer.status == .writing, audioInput.isReadyForMoreMediaData else { return false }
            waitingSound.removeFirst()
            guard audioInput.append(sample) else {
                error = writer.error ?? ScreenRecordingError.writerFailed(L10n.tr("Could not write audio"))
                return false
            }
        }
        return true
    }

    @discardableResult
    func appendAudio(microphone: [Float], system: [Float], startFrame: Int) -> Bool {
        guard !finished else { return false }
        let count = max(microphone.count, system.count)
        guard count > 0 else { return true }
        var mono = [Int16](repeating: 0, count: count)
        for index in 0..<count {
            let mic = index < microphone.count ? microphone[index] : 0
            let other = index < system.count ? system[index] : 0
            let mixed = max(-1, min(1, mic + other))
            mono[index] = Int16(mixed * 32_767)
        }
        guard let sample = Self.makeSampleBuffer(mono, startFrame: startFrame, format: audioFormat) else {
            return false
        }
        // A film that has failed takes nothing more, so nothing piles up.
        guard startIfNeeded() else {
            waitingSound = []
            return false
        }
        waitingSound.append(sample)
        let written = writeWaitingSound()
        writeWaitingPicture()
        return written
    }

    func finish() async throws {
        guard !finished else {
            if let error = writerError { throw error }
            return
        }
        finished = true
        guard started else {
            throw writerError ?? ScreenRecordingError.writerFailed(L10n.tr("The recording has no frames"))
        }
        await write(until: { self.waitingPicture == nil })
        // A finished track takes nothing more, and asking it to is a crash.
        waitingPicture = nil
        try checkIsWriting()
        videoInput.markAsFinished()
        await write(until: { self.waitingSound.isEmpty })
        try checkIsWriting()
        audioInput.markAsFinished()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            writer.finishWriting { [weak self] in
                guard let self else { continuation.resume(); return }
                if self.writer.status == .completed {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: self.writerError ?? ScreenRecordingError.writerFailed(L10n.tr("Could not finish the video")))
                }
            }
        }
    }

    /// Gives the encoder the rest, a second at most.
    private func write(until done: () -> Bool) async {
        for _ in 0..<100 {
            writeWaitingSound()
            writeWaitingPicture()
            guard !done(), writer.status == .writing else { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    func cancel() {
        guard !finished else { return }
        finished = true
        if writer.status == .writing { writer.cancelWriting() }
    }

    /// A writer that never began or has failed, as on a full disk, answers a
    /// call with an exception that Swift can't catch.
    private func checkIsWriting() throws {
        guard writer.status == .writing else {
            throw writerError ?? ScreenRecordingError.writerFailed(L10n.tr("Could not finish the video"))
        }
    }

    private func startIfNeeded() -> Bool {
        if started { return writer.status == .writing }
        guard writer.startWriting() else {
            error = writer.error ?? ScreenRecordingError.writerFailed(L10n.tr("Could not start recording"))
            return false
        }
        // Both tracks use the recording timeline (the first audio block is
        // allowed to arrive after the first display frame because the meeting
        // aligner deliberately holds a jitter window). Starting at zero keeps
        // that normal ordering valid; starting at the first video PTS would
        // make a perfectly valid audio block at frame zero look like a
        // backwards timestamp and silently discard it.
        writer.startSession(atSourceTime: .zero)
        started = true
        return true
    }

    private static func makeAudioFormatDescription() -> CMAudioFormatDescription? {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: 16_000,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagsNativeEndian | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 2,
            mFramesPerPacket: 1,
            mBytesPerFrame: 2,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 16,
            mReserved: 0
        )
        var result: CMAudioFormatDescription?
        guard CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault,
                                              asbd: &asbd,
                                              layoutSize: 0,
                                              layout: nil,
                                              magicCookieSize: 0,
                                              magicCookie: nil,
                                              extensions: nil,
                                              formatDescriptionOut: &result) == noErr else { return nil }
        return result
    }

    private static func makeSampleBuffer(_ samples: [Int16], startFrame: Int,
                                         format: CMAudioFormatDescription) -> CMSampleBuffer? {
        let byteCount = samples.count * MemoryLayout<Int16>.stride
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault,
                                                 memoryBlock: nil,
                                                 blockLength: byteCount,
                                                 blockAllocator: kCFAllocatorDefault,
                                                 customBlockSource: nil,
                                                 offsetToData: 0,
                                                 dataLength: byteCount,
                                                 flags: 0,
                                                 blockBufferOut: &block) == kCMBlockBufferNoErr,
              let block else { return nil }
        let writeStatus = samples.withUnsafeBytes { bytes in
            CMBlockBufferReplaceDataBytes(with: bytes.baseAddress!,
                                           blockBuffer: block,
                                           offsetIntoDestination: 0,
                                           dataLength: byteCount)
        }
        guard writeStatus == kCMBlockBufferNoErr else { return nil }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 16_000),
                                        presentationTimeStamp: CMTime(value: CMTimeValue(max(0, startFrame)), timescale: 16_000),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault,
                                        dataBuffer: block,
                                        formatDescription: format,
                                        sampleCount: samples.count,
                                        sampleTimingEntryCount: 1,
                                        sampleTimingArray: &timing,
                                        sampleSizeEntryCount: 1,
                                        sampleSizeArray: [MemoryLayout<Int16>.stride],
                                        sampleBufferOut: &sample) == noErr else { return nil }
        return sample
    }
}
