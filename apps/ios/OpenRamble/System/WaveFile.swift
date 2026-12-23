import AVFoundation
import Foundation
import LocalASR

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
        try appendPCMBytes(data)
    }

    /// Appends little-endian 16 kHz mono Int16 PCM bytes directly.
    func appendPCMBytes(_ data: Data) throws {
        let usable = data.count - (data.count % 2)
        guard usable > 0 else { return }
        let slice = usable == data.count ? data : data.prefix(usable)
        try handle.write(contentsOf: slice)
        frames += usable / 2
        if frames - framesInHeader >= Self.sampleRate {
            try writeSizes()
        }
    }

    /// Finishes the file. Safe to call twice.
    func close() {
        try? writeSizes()
        try? handle.close()
    }

    /// Finishes the file, or says that the disk did not take all of it.
    func finish() throws {
        defer { try? handle.close() }
        try writeSizes()
        try handle.synchronize()
    }

    /// Brings the sizes in a recording's header up to what its file holds.
    ///
    /// A recording whose writer was ended in the middle of a sentence says it
    /// is up to a second shorter than it is. The sound is all there.
    static func mend(_ url: URL) throws {
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        let size = Int(try handle.seekToEnd())
        guard size >= headerLength else { return }
        let whole = header(frames: (size - headerLength) / 2)
        try handle.seek(toOffset: 0)
        // Only a file this writer began, and only when it says less.
        guard let found = try handle.read(upToCount: headerLength), found.count == headerLength,
              found[8..<40] == whole[8..<40], found != whole else { return }
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: whole)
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

    /// Cut a finished take's file to its first `seconds`: the audio after is
    /// dropped and the header says so. Used when a take stops itself after a
    /// silence nobody answered for. Finds the data chunk rather than assuming
    /// where it starts, so a file another writer made cuts the same. A cut
    /// past the end leaves the file alone. Returns the seconds it now holds.
    @discardableResult
    static func cut(_ url: URL, keepingSeconds seconds: TimeInterval) throws -> TimeInterval {
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        let size = Int(try handle.seekToEnd())
        try handle.seek(toOffset: 0)
        let head = try handle.read(upToCount: min(size, 16_384)) ?? Data()
        func uint32(_ offset: Int) -> Int {
            Int(head[offset]) | Int(head[offset + 1]) << 8 | Int(head[offset + 2]) << 16 | Int(head[offset + 3]) << 24
        }
        guard head.count >= 12, head.prefix(4) == Data("RIFF".utf8) else { throw CocoaError(.fileReadCorruptFile) }
        var offset = 12
        var dataStart: Int?
        while offset + 8 <= head.count {
            if head[offset..<offset + 4] == Data("data".utf8) {
                dataStart = offset + 8
                break
            }
            offset += 8 + uint32(offset + 4) + (uint32(offset + 4) & 1)
        }
        guard let dataStart else { throw CocoaError(.fileReadCorruptFile) }
        let frames = max(0, size - dataStart) / 2
        let kept = max(0, min(frames, Int((seconds * Double(sampleRate)).rounded())))
        if kept < frames {
            let dataBytes = kept * 2
            try handle.truncate(atOffset: UInt64(dataStart + dataBytes))
            try handle.seek(toOffset: 4)
            try handle.write(contentsOf: withUnsafeBytes(of: UInt32(dataStart - 8 + dataBytes).littleEndian) { Data($0) })
            try handle.seek(toOffset: UInt64(dataStart - 4))
            try handle.write(contentsOf: withUnsafeBytes(of: UInt32(dataBytes).littleEndian) { Data($0) })
            try handle.synchronize()
        }
        return Double(kept) / Double(sampleRate)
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

/// Appends a newly recorded continuation segment onto an existing take's audio
/// file without loading long recordings into memory.
///
/// Canonical 16 kHz mono 16-bit PCM WAV files (every microphone take) are
/// streamed in 64 KB chunks; imported formats such as `.m4a` or `.mov` are
/// decoded through `AudioFileReader` into the same 16 kHz mono WAV format.
enum WaveFileMerger {
    struct MergeResult: Equatable, Sendable {
        let baseDuration: TimeInterval
        let bridgeDuration: TimeInterval
        let totalDuration: TimeInterval

        var segmentOffset: TimeInterval { baseDuration + bridgeDuration }
    }

    struct CanonicalWAV: Equatable, Sendable {
        let dataOffset: UInt64
        let dataBytes: UInt64
        var frames: Int { Int(dataBytes / 2) }
    }

    private static let streamChunkBytes = 64 * 1024

    static func append(
        baseURL: URL?,
        segmentURL: URL,
        to destinationURL: URL,
        bridgeSeconds: TimeInterval = TakeContinuation.bridgeDuration
    ) throws -> MergeResult {
        let writer = try WaveFileWriter(url: destinationURL)
        var succeeded = false
        defer {
            writer.close()
            if !succeeded {
                try? FileManager.default.removeItem(at: destinationURL)
            }
        }

        var baseFrames = 0
        if let baseURL, FileManager.default.fileExists(atPath: baseURL.path) {
            baseFrames = try writeAudio(from: baseURL, into: writer)
        }

        var bridgeFrames = 0
        if baseFrames > 0, bridgeSeconds > 0 {
            bridgeFrames = Int((bridgeSeconds * Double(WaveFileWriter.sampleRate)).rounded())
            if bridgeFrames > 0 {
                try writeSilence(frames: bridgeFrames, into: writer)
            }
        }

        _ = try writeAudio(from: segmentURL, into: writer)
        // Both recordings are let go once this one has them.
        try writer.finish()
        succeeded = true

        let rate = Double(WaveFileWriter.sampleRate)
        return MergeResult(
            baseDuration: Double(baseFrames) / rate,
            bridgeDuration: Double(bridgeFrames) / rate,
            totalDuration: Double(writer.frames) / rate
        )
    }

    /// Inspects a WAV header without loading the file into memory. Returns the
    /// PCM byte range if and only if the file is 16 kHz, mono, 16-bit PCM.
    static func inspectCanonicalPCM16kMono(url: URL) throws -> CanonicalWAV? {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        let fileSize = try handle.seekToEnd()
        guard fileSize >= 44 else { return nil }
        try handle.seek(toOffset: 0)

        guard let riff = try handle.read(upToCount: 12), riff.count == 12 else { return nil }
        guard riff[0..<4] == Data("RIFF".utf8), riff[8..<12] == Data("WAVE".utf8) else { return nil }

        var offset: UInt64 = 12
        var isCanonicalFormat = false
        var dataChunk: (offset: UInt64, size: UInt64)?

        while offset + 8 <= fileSize {
            try handle.seek(toOffset: offset)
            guard let header = try handle.read(upToCount: 8), header.count == 8 else { break }
            let id = header[0..<4]
            let size = UInt64(readUInt32LE(header, at: 4))
            let bodyOffset = offset + 8
            guard bodyOffset <= fileSize else { break }

            if id == Data("fmt ".utf8), size >= 16, bodyOffset + 16 <= fileSize {
                guard let fmt = try handle.read(upToCount: 16), fmt.count == 16 else { return nil }
                let audioFormat = readUInt16LE(fmt, at: 0)
                let channels = readUInt16LE(fmt, at: 2)
                let sampleRate = readUInt32LE(fmt, at: 4)
                let bitsPerSample = readUInt16LE(fmt, at: 14)
                isCanonicalFormat = audioFormat == 1
                    && channels == 1
                    && sampleRate == UInt32(WaveFileWriter.sampleRate)
                    && bitsPerSample == 16
            } else if id == Data("data".utf8) {
                let remaining = fileSize - bodyOffset
                let effectiveBytes = size == 0 ? remaining : min(size, remaining)
                let aligned = effectiveBytes - (effectiveBytes % 2)
                dataChunk = (bodyOffset, aligned)
                if isCanonicalFormat { break }
            }

            let paddedSize = size + (size % 2)
            let next = bodyOffset.addingReportingOverflow(paddedSize)
            if next.overflow || next.partialValue <= offset { break }
            offset = next.partialValue
        }

        guard isCanonicalFormat, let dataChunk else { return nil }
        return CanonicalWAV(dataOffset: dataChunk.offset, dataBytes: dataChunk.size)
    }

    private static func writeAudio(from sourceURL: URL, into writer: WaveFileWriter) throws -> Int {
        let before = writer.frames
        if let wav = try inspectCanonicalPCM16kMono(url: sourceURL) {
            try streamPCM(from: sourceURL, range: wav, into: writer)
        } else if let wav = try unpacked(sourceURL) {
            defer { try? FileManager.default.removeItem(at: wav) }
            guard let range = try inspectCanonicalPCM16kMono(url: wav) else { throw CocoaError(.fileReadCorruptFile) }
            try streamPCM(from: wav, range: range, into: writer)
        } else {
            let samples = try AudioFileReader().samples(from: sourceURL)
            if !samples.isEmpty {
                let stored = samples.map(WaveFileWriter.stored)
                try writer.append(stored)
            }
        }
        return writer.frames - before
    }

    /// The plain form of a dictation that was packed, every sample as it was.
    /// `nil` for any other file, also a FLAC file of another kind.
    private static func unpacked(_ url: URL) throws -> URL? {
        guard url.pathExtension == "flac", let file = try? AVAudioFile(forReading: url),
              file.fileFormat.sampleRate == Double(WaveFileWriter.sampleRate), file.fileFormat.channelCount == 1
        else { return nil }
        let plain = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).wav")
        do {
            try SoundPacking.unpack(url, to: plain)
            return plain
        } catch {
            try? FileManager.default.removeItem(at: plain)
            throw error
        }
    }

    private static func streamPCM(from url: URL, range: CanonicalWAV, into writer: WaveFileWriter) throws {
        guard range.dataBytes > 0 else { return }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: range.dataOffset)

        var remaining = range.dataBytes
        while remaining > 0 {
            let toRead = Int(min(UInt64(streamChunkBytes), remaining))
            guard let chunk = try handle.read(upToCount: toRead), !chunk.isEmpty else { break }
            try writer.appendPCMBytes(chunk)
            remaining -= UInt64(chunk.count)
        }
    }

    private static func writeSilence(frames: Int, into writer: WaveFileWriter) throws {
        let chunkFrames = streamChunkBytes / 2
        let zeros = Data(count: min(frames, chunkFrames) * 2)
        var remaining = frames
        while remaining > 0 {
            let count = min(remaining, chunkFrames)
            if count == chunkFrames {
                try writer.appendPCMBytes(zeros)
            } else {
                try writer.appendPCMBytes(Data(count: count * 2))
            }
            remaining -= count
        }
    }

    private static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        let b0 = UInt16(data[data.startIndex + offset])
        let b1 = UInt16(data[data.startIndex + offset + 1])
        return b0 | (b1 << 8)
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        let base = data.startIndex + offset
        let b0 = UInt32(data[base])
        let b1 = UInt32(data[base + 1])
        let b2 = UInt32(data[base + 2])
        let b3 = UInt32(data[base + 3])
        return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
    }
}
