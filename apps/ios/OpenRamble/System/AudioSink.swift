import AVFoundation
import Foundation

enum RecordingError: Error, Equatable {
    case microphoneDenied
    case couldNotStart(String)
}

/// Receives a microphone's sound as it arrives: brings it to 16 kHz mono,
/// writes it to the take's file, and hands it on.
///
/// One path for the app and for its keyboard. The app's microphone calls it
/// from the audio system's thread; the keyboard's (a web view, see
/// `WebMicrophone`) hands it the sound the page heard.
///
/// Not tied to the main actor on purpose. The audio system calls the tap from
/// its own thread, and a closure made by main-actor code would stop the app
/// there.
final class AudioSink: @unchecked Sendable {
    /// What the engine needs: 16 kHz, one channel.
    private let format: AVAudioFormat
    private let lock = NSLock()
    private var writer: WaveFileWriter?
    private var converter: AVAudioConverter?
    private let continuation: AsyncStream<[Float]>.Continuation
    private var loudness: Float = -.infinity
    private var paused: Bool = false

    init(url: URL, continuation: AsyncStream<[Float]>.Continuation) throws {
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: Double(WaveFileWriter.sampleRate), channels: 1, interleaved: false
        ) else {
            throw RecordingError.couldNotStart(String(localized: "the audio format could not be made"))
        }
        self.format = format
        writer = try WaveFileWriter(url: url)
        self.continuation = continuation
    }

    /// How loud it is right now, 0 to 1, for a page to draw.
    var level: Float { Self.normalized(decibels: decibels) }

    /// How loud it is right now, in decibels under the loudest there is. A
    /// whisper can be quieter than the quietest `level` that is not zero.
    var decibels: Float { lock.withLock { paused ? -.infinity : loudness } }

    var isPaused: Bool {
        get { lock.withLock { paused } }
        set {
            lock.withLock {
                paused = newValue
                if newValue { loudness = -.infinity }
            }
        }
    }

    /// Speech sits between about -50 dB (a whisper across the room) and 0 dB;
    /// mapped so ordinary talking fills most of the range.
    static func normalized(decibels: Float) -> Float {
        guard decibels.isFinite else { return 0 }
        let floor: Float = -50
        return max(0, min(1, (decibels - floor) / -floor))
    }

    /// A loudness from `normalized`, as it would be were the sound `gain`
    /// times louder. Nothing heard stays nothing.
    static func lifted(_ level: Float, by gain: Float) -> Float {
        guard level > 0, gain > 1 else { return level }
        return min(1, level + 20 * log10(gain) / 50)
    }

    func attach(to node: AVAudioNode, format: AVAudioFormat) throws {
        try expect(format)
        node.installTap(onBus: 0, bufferSize: 4_096, format: format) { [self] buffer, _ in
            receive(buffer)
        }
    }

    /// Gets ready for sound in `format`: the microphone's own.
    func expect(_ format: AVAudioFormat) throws {
        guard let converter = AVAudioConverter(from: format, to: self.format) else {
            throw RecordingError.couldNotStart(String(localized: "the microphone’s audio could not be converted"))
        }
        // The default takes the first channel; a stereo microphone is mixed.
        converter.downmix = true
        lock.withLock { self.converter = converter }
    }

    /// Sound that did not come through a tap: one channel at `rate`.
    func receive(_ samples: [Float], rate: Double) throws {
        guard !samples.isEmpty else { return }
        let expected = lock.withLock { converter?.inputFormat.sampleRate }
        guard let source = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false
        ), let buffer = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(samples.count)),
           let channel = buffer.floatChannelData?[0] else {
            throw RecordingError.couldNotStart(String(localized: "the microphone’s audio could not be converted"))
        }
        // The rate changes when headphones are put on or taken off.
        if expected != rate { try expect(source) }
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        receive(buffer)
    }

    /// Finishes the file and the stream. Returns the samples recorded.
    func close() -> Int {
        lock.withLock {
            let frames = writer?.frames ?? 0
            writer?.close()
            writer = nil
            converter = nil
            continuation.finish()
            return frames
        }
    }

    private func receive(_ buffer: AVAudioPCMBuffer) {
        lock.withLock {
            guard !paused, let writer, let converter, buffer.frameLength > 0 else { return }
            let ratio = format.sampleRate / buffer.format.sampleRate
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
            guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
            let source = Source(buffer)
            var error: NSError?
            converter.convert(to: output, error: &error) { _, status in
                guard let buffer = source.take() else {
                    status.pointee = .noDataNow
                    return nil
                }
                status.pointee = .haveData
                return buffer
            }
            guard error == nil, output.frameLength > 0, let channel = output.floatChannelData?[0] else { return }
            deliver(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)), to: writer)
        }
    }

    private func deliver(_ samples: UnsafeBufferPointer<Float>, to writer: WaveFileWriter) {
        var stored = [Int16](repeating: 0, count: samples.count)
        var heard = [Float](repeating: 0, count: samples.count)
        var power: Float = 0
        for index in 0..<samples.count {
            stored[index] = WaveFileWriter.stored(samples[index])
            heard[index] = WaveFileWriter.heard(stored[index])
            power += heard[index] * heard[index]
        }
        // A full disk ends the stream of words, never the app: what is in the
        // file so far stays, and the take is written from it.
        guard (try? writer.append(stored)) != nil else { return }
        loudness = 10 * log10(max(power / Float(samples.count), 1e-12))
        continuation.yield(heard)
    }

    /// Hands the converter one buffer, once.
    ///
    /// Unchecked because the converter calls its input block synchronously,
    /// inside `convert`, on the thread that holds the sink's lock; the iOS 26
    /// SDK marks that block `@Sendable` all the same.
    private final class Source: @unchecked Sendable {
        private var buffer: AVAudioPCMBuffer?
        init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }
        func take() -> AVAudioPCMBuffer? {
            defer { buffer = nil }
            return buffer
        }
    }
}
