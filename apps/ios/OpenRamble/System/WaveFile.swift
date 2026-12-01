import Foundation

/// A take's audio file, written as it is heard and whole at every moment.
///
/// 16 kHz, one channel, 16 bits: the rate the engine needs, so nothing is
/// resampled when the take is written again. The sizes in the header are
/// brought up to date every second, so if the app is ended in the middle of a
/// sentence the file still opens and holds all but the last second.
final class WaveFileWriter {
    static let sampleRate = 16_000
    private static let headerLength = 44

    private let handle: FileHandle
    /// Samples written so far.
    private(set) var frames = 0
    private var framesInHeader = 0

    init(url: URL) throws {
        let manager = FileManager.default
        try? manager.removeItem(at: url)
        // Readable after the first unlock, so a take started on the Lock
        // Screen can be recorded and written while the iPhone stays locked.
        guard manager.createFile(atPath: url.path, contents: Self.header(frames: 0), attributes: [
            .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication,
        ]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
    }

    func append(_ samples: [Int16]) throws {
        guard !samples.isEmpty else { return }
        let data = samples.withUnsafeBufferPointer { Data(buffer: $0) }
        try handle.write(contentsOf: data)
        frames += samples.count
        if frames - framesInHeader >= Self.sampleRate {
            try writeSizes()
        }
    }

    /// Finishes the file. Safe to call twice.
    func close() {
        try? writeSizes()
        try? handle.close()
    }

    private func writeSizes() throws {
        let header = Self.header(frames: frames)
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: header)
        try handle.seekToEnd()
        framesInHeader = frames
    }

    /// The 44 bytes that say what follows: little-endian PCM.
    static func header(frames: Int) -> Data {
        let bytesPerFrame = 2
        let dataBytes = UInt32(clamping: frames * bytesPerFrame)
        var data = Data(capacity: headerLength)
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: Array("RIFF".utf8))
        append(UInt32(clamping: Int(dataBytes) + headerLength - 8))
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        append(UInt32(16))                                  // length of this chunk
        append(UInt16(1))                                   // PCM
        append(UInt16(1))                                   // one channel
        append(UInt32(sampleRate))
        append(UInt32(sampleRate * bytesPerFrame))          // bytes a second
        append(UInt16(bytesPerFrame))
        append(UInt16(16))                                  // bits a sample
        data.append(contentsOf: Array("data".utf8))
        append(dataBytes)
        return data
    }

    /// A sample as the file holds it, and as the file gives it back: the page
    /// that is written while the person speaks and a take written again from
    /// its file hear exactly the same audio.
    static func stored(_ sample: Float) -> Int16 {
        Int16((max(-1, min(1, sample)) * 32_767).rounded())
    }

    static func heard(_ stored: Int16) -> Float {
        Float(stored) / 32_768
    }
}
