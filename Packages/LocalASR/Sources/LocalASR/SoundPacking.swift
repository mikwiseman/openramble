import AVFoundation
import Foundation

/// Stores the sound of a dictation in less than half the space, without losing
/// a single sample of it.
///
/// Every dictation stays until the person deletes it, so an hour of talk a day
/// would be 42 GB a year as WAV. FLAC holds the same sound in 45 percent of
/// that, and everything that reads a WAV file here opens it as well.
public enum SoundPacking {
    enum Failure: Error {
        /// Not 16-bit sound, or a file that says less than it holds. Packing
        /// would lose something, so it stays as it is.
        case notWhole
        /// Apple's encoder writes nothing for less than one block.
        case tooShort
        /// What was written does not read back as what was there.
        case notTheSame
    }

    public static let suffix = ".flac"
    /// The end of a file that is still being written.
    public static let draftSuffix = suffix + ".incomplete"

    /// What the packed form of a sound is called. A packed one keeps its name.
    public static func name(for sound: String) -> String {
        (sound as NSString).deletingPathExtension + suffix
    }

    /// The names under which a sound can lie, the given one first: packed or
    /// not, it is one sound, and what is done to it is done to both files.
    public static func names(for sound: String) -> [String] {
        if sound.hasSuffix(".wav") { return [sound, name(for: sound)] }
        if sound.hasSuffix(suffix) { return [sound, (sound as NSString).deletingPathExtension + ".wav"] }
        return [sound]
    }

    private static let chunk: AVAudioFrameCount = 1 << 14
    /// A block of Apple's FLAC encoder: 0.29 s of a dictation.
    private static let block: AVAudioFramePosition = 4_608

    /// Writes `sound` packed to `destination` and reads it back. Only when
    /// every sample is the same does anything stay there. The sound itself is
    /// not touched.
    ///
    /// Blocking, and meant to be called off the main actor.
    public static func pack(_ sound: URL, to destination: URL) throws {
        let files = FileManager.default
        let draft = destination.deletingPathExtension().appendingPathExtension(String(draftSuffix.dropFirst()))
        try? files.removeItem(at: draft)
        defer { try? files.removeItem(at: draft) }

        try write(sound, to: draft)
        guard try isSame(sound, draft) else { throw Failure.notTheSame }

        let handle = try FileHandle(forUpdating: draft)
        // Past the disk's own cache: the plain file goes soon after, and the
        // power may go in between.
        if fcntl(handle.fileDescriptor, F_FULLFSYNC) != 0 { try handle.synchronize() }
        try handle.close()
        // "Keep my dictations" and the mending of a damaged list go by these.
        let about = try files.attributesOfItem(atPath: sound.path)
        let dates = about.filter { $0.key == .creationDate || $0.key == .modificationDate }
        try files.setAttributes(dates, ofItemAtPath: draft.path)
        try? files.removeItem(at: destination)
        try files.moveItem(at: draft, to: destination)
    }

    /// Which of two files to believe when the plain sound still lies beside
    /// the packed one that a list names.
    public enum Leftover: Sendable {
        /// The packed one holds every sample. The plain one can go.
        case spare
        /// The packed one is missing or damaged. The plain one is the sound.
        case needed
        /// The plain one is damaged, or holds less. Both stay.
        case unclear
    }

    /// Blocking, like `pack`: it reads both files to the end.
    public static func leftover(_ sound: URL, beside packed: URL) -> Leftover {
        guard let plain = try? open(sound), (try? isWhole(plain)) == true else { return .unclear }
        if (try? isSame(sound, packed)) == true { return .spare }
        let other = (try? open(packed))?.length ?? 0
        return plain.length >= other ? .needed : .unclear
    }

    /// The one of the two files that can go, once a list is saved that names
    /// `named`. It may have changed since the files were compared.
    public static func surplus(_ sound: String, _ leftover: Leftover, named: Set<String>) -> String? {
        let packed = name(for: sound)
        switch leftover {
        case .spare: return named.contains(packed) && !named.contains(sound) ? sound : nil
        case .needed: return named.contains(sound) && !named.contains(packed) ? packed : nil
        case .unclear: return nil
        }
    }

    /// The same sound as a plain WAV file.
    public static func unpack(_ packed: URL, to destination: URL) throws {
        let input = try open(packed)
        let format = input.processingFormat
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { throw Failure.notWhole }
        let bytes = Int(input.length) * Int(format.channelCount) * 2
        guard FileManager.default.createFile(
            atPath: destination.path,
            contents: header(sampleRate: Int(format.sampleRate), channels: Int(format.channelCount), bytes: bytes)
        ) else { throw CocoaError(.fileWriteUnknown) }
        let out = try FileHandle(forWritingTo: destination)
        defer { try? out.close() }
        try out.seekToEnd()
        while input.framePosition < input.length {
            try input.read(into: buffer)
            guard buffer.frameLength > 0, let samples = buffer.int16ChannelData?[0] else { throw Failure.notWhole }
            try out.write(contentsOf: Data(bytes: samples, count: size(of: buffer)))
        }
    }

    /// Its length, for a sound that is packed.
    public static func seconds(of packed: URL) -> Double? {
        guard let file = try? AVAudioFile(forReading: packed), file.length > 0, file.fileFormat.sampleRate > 0 else { return nil }
        return Double(file.length) / file.fileFormat.sampleRate
    }

    private static let headerBytes = 44

    /// The header of a plain 16-bit recording with so many bytes of sound, as
    /// the recorders write it.
    private static func header(sampleRate: Int, channels: Int, bytes: Int) -> Data {
        var head = Data(capacity: headerBytes)
        func put<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { head.append(contentsOf: $0) }
        }
        head.append(contentsOf: "RIFF".utf8)
        put(UInt32(bytes + headerBytes - 8))
        head.append(contentsOf: "WAVEfmt ".utf8)
        put(UInt32(16))
        put(UInt16(1))
        put(UInt16(channels))
        put(UInt32(sampleRate))
        put(UInt32(sampleRate * channels * 2))
        put(UInt16(channels * 2))
        put(UInt16(16))
        head.append(contentsOf: "data".utf8)
        put(UInt32(bytes))
        return head
    }

    private static func open(_ url: URL) throws -> AVAudioFile {
        try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true)
    }

    private static func size(of buffer: AVAudioPCMBuffer) -> Int {
        Int(buffer.frameLength) * Int(buffer.format.channelCount) * 2
    }

    /// Plain 16-bit sound, as long as its file: it neither says less than it
    /// holds nor more.
    private static func isWhole(_ sound: AVAudioFile) throws -> Bool {
        let kind = sound.fileFormat.streamDescription.pointee
        let bytes = try sound.url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        return kind.mFormatID == kAudioFormatLinearPCM && kind.mBitsPerChannel == 16 && sound.length > 0
            && Int(sound.length) * Int(sound.processingFormat.channelCount) * 2 == bytes - headerBytes
    }

    /// The file is closed, and with it whole, when this returns.
    private static func write(_ sound: URL, to draft: URL) throws {
        let input = try open(sound)
        let format = input.processingFormat
        guard try isWhole(input), let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk)
        else { throw Failure.notWhole }
        guard input.length >= block else { throw Failure.tooShort }

        let output = try AVAudioFile(
            forWriting: draft,
            settings: [
                AVAudioFileTypeKey: kAudioFileFLACType,
                AVFormatIDKey: kAudioFormatFLAC,
                AVSampleRateKey: format.sampleRate,
                AVNumberOfChannelsKey: format.channelCount,
                AVEncoderBitDepthHintKey: 16,
            ],
            commonFormat: .pcmFormatInt16, interleaved: true
        )
        while input.framePosition < input.length {
            try input.read(into: buffer)
            guard buffer.frameLength > 0 else { throw Failure.notWhole }
            try output.write(from: buffer)
        }
    }

    private static func isSame(_ one: URL, _ other: URL) throws -> Bool {
        let first = try open(one), second = try open(other)
        guard first.length == second.length,
              first.processingFormat.sampleRate == second.processingFormat.sampleRate,
              first.processingFormat.channelCount == second.processingFormat.channelCount,
              let a = AVAudioPCMBuffer(pcmFormat: first.processingFormat, frameCapacity: chunk),
              let b = AVAudioPCMBuffer(pcmFormat: second.processingFormat, frameCapacity: chunk)
        else { return false }
        let channels = Int(first.processingFormat.channelCount)
        while first.framePosition < first.length {
            try first.read(into: a)
            guard a.frameLength > 0, let samples = a.int16ChannelData?[0] else { return false }
            var compared: AVAudioFrameCount = 0
            while compared < a.frameLength {
                try second.read(into: b, frameCount: a.frameLength - compared)
                guard b.frameLength > 0, let others = b.int16ChannelData?[0],
                      memcmp(samples + Int(compared) * channels, others, size(of: b)) == 0
                else { return false }
                compared += b.frameLength
            }
        }
        return true
    }
}
