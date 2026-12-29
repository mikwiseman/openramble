import Foundation
import ORE
import VoiceLessons

#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif

/// The sound of a dictation, -1 to 1. Nil if the file is gone or is no WAV or FLAC file of 16,000 values a second, 16 bits and one channel.
/// The person may delete a dictation at any moment, so that is no fault.
func sound(at path: String) -> [Float]? {
    #if canImport(AVFoundation)
    if path.hasSuffix(".flac") { return packedSound(at: path) }
    #endif
    guard let file = FileHandle(forReadingAtPath: path), let bytes = try? file.readToEnd().map({ [UInt8]($0) }), bytes.count > 44
    else { return nil }
    func number(_ at: Int, _ size: Int) -> Int { (0..<size).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) } }
    func name(_ at: Int) -> String { String(decoding: bytes[at..<(at + 4)], as: UTF8.self) }
    guard name(0) == "RIFF", name(8) == "WAVE" else { return nil }
    var at = 12, isRight = false
    while at + 8 <= bytes.count {
        let size = number(at + 4, 4), from = at + 8
        if name(at) == "fmt ", from + 16 <= bytes.count {
            isRight = number(from + 2, 2) == 1 && number(from + 4, 4) == 16000 && number(from + 14, 2) == 16
        } else if name(at) == "data" {
            guard isRight else { return nil }
            // A recording that was cut off can promise more than there is.
            return stride(from: from, to: min(from + size, bytes.count) - 1, by: 2).map {
                Float(Int16(bitPattern: UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8)) / 32768
            }
        }
        at = from + size + size % 2
    }
    return nil
}

#if canImport(AVFoundation)
/// Ramble keeps the sound of older dictations as FLAC (`SoundPacking` in LocalASR).
private func packedSound(at path: String) -> [Float]? {
    guard let file = try? AVAudioFile(forReading: URL(fileURLWithPath: path)), file.length > 0,
          file.fileFormat.sampleRate == 16000, file.fileFormat.channelCount == 1,
          let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1 << 16) else { return nil }
    var out: [Float] = []
    out.reserveCapacity(Int(file.length))
    while file.framePosition < file.length {
        guard (try? file.read(into: buffer)) != nil, buffer.frameLength > 0, let values = buffer.floatChannelData else { return nil }
        out += UnsafeBufferPointer(start: values[0], count: Int(buffer.frameLength))
    }
    return out
}
#endif

/// What learned from this person, where every version has a folder of its own: `Models/Personal` for a version of the speech
/// model, `Models/PersonalLips` for a part of the lip reader. `PersonalModelFolder` in LocalASR reads what is written here.
struct PersonalFolder {
    let root: URL
    /// What the files here are called.
    var name = "voice"
    private var unfinished: URL { root.appendingPathComponent("unfinished", isDirectory: true) }
    var candidate: URL { unfinished.appendingPathComponent(name + ".gguf") }

    static func voice(_ path: String) -> PersonalFolder { PersonalFolder(root: URL(fileURLWithPath: path, isDirectory: true)) }
    static func lips(_ path: String) -> PersonalFolder { PersonalFolder(root: URL(fileURLWithPath: path, isDirectory: true), name: "lips") }

    private struct Note: Encodable {
        let base, sha256: String
        let byteCount: Int64
    }

    /// Makes room for a new version. Only the person whose voice it is may read
    /// here, and both this folder and `unfinished` stay out of backups
    /// from the first byte.
    func open() throws {
        discard()
        do {
            _ = try PersonalFilePrivacy.ensurePrivateDirectory(at: root)
            _ = try PersonalFilePrivacy.ensurePrivateDirectory(at: unfinished)
        } catch { throw LessonError.broken("personal-folder") }
    }

    /// Whatever is not finished is worth nothing.
    func discard() { try? FileManager.default.removeItem(at: unfinished) }

    /// The candidate becomes the version in use. The note is written last and in one step, so there is always one whole version.
    func keep(base: String) throws {
        do {
            _ = try PersonalFilePrivacy.ensurePrivateDirectory(at: root)
            _ = try PersonalFilePrivacy.hardenPrivateFile(at: candidate)
            let file = try SpeechModelFile(candidate), sum = Self.sum(of: file.bytes)
            let folder = root.appendingPathComponent(String(sum.prefix(12)), isDirectory: true)
            if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
            try FileManager.default.moveItem(at: unfinished, to: folder)
            _ = try PersonalFilePrivacy.ensurePrivateDirectory(at: folder)
            _ = try PersonalFilePrivacy.hardenPrivateFile(at: folder.appendingPathComponent(candidate.lastPathComponent))
            let note = root.appendingPathComponent(name + ".json")
            let data = try JSONEncoder().encode(Note(base: base, sha256: sum, byteCount: Int64(file.bytes.count)))
            try PersonalFilePrivacy.writeOutOfBackup(data, to: note)
        } catch { throw LessonError.broken("personal-keep") }
    }

    private static func sum(of bytes: UnsafeRawBufferPointer) -> String {
        #if canImport(CryptoKit)
        var hash = SHA256()
        hash.update(bufferPointer: bytes)
        let sum = Array(hash.finalize())
        #else
        var sum = [UInt8](repeating: 0, count: 32)
        engineSum(bytes.bindMemory(to: UInt8.self).baseAddress!, bytes.count, &sum)
        #endif
        return sum.map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
    }
}

#if !canImport(CryptoKit)
/// The engine's own, for the tests on Linux.
@_silgen_name("ore_speaker_sha256")
private func engineSum(_ data: UnsafePointer<UInt8>, _ count: Int, _ out: UnsafeMutablePointer<UInt8>)
#endif
