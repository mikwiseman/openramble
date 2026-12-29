import Foundation
import Testing
import VoiceLessons

#if canImport(AVFoundation)
import AVFoundation
#endif

@testable import ramble_lessons

private func folder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func bytes(_ x: some FixedWidthInteger) -> Data { withUnsafeBytes(of: x.littleEndian) { Data($0) } }

/// A WAV file with one more part before the sound, as macOS writes them.
private func wav(_ samples: [Int16], rate: UInt32 = 16000, channels: UInt16 = 1, promised: Int? = nil) -> Data {
    let data = samples.reduce(into: Data()) { $0 += bytes($1) }
    var out = Data("RIFF".utf8) + bytes(UInt32(0)) + Data("WAVEfmt ".utf8) + bytes(UInt32(16)) + bytes(UInt16(1)) + bytes(channels)
    out += bytes(rate) + bytes(rate * 2) + bytes(UInt16(2)) + bytes(UInt16(16))
    out += Data("junk".utf8) + bytes(UInt32(3)) + Data([1, 2, 3, 0])
    return out + Data("data".utf8) + bytes(UInt32(promised ?? data.count)) + data
}

struct FilesTests {
    @Test func onlyTheSoundOfADictationIsRead() throws {
        let file = try folder().appendingPathComponent("a.wav")
        func read(_ data: Data) throws -> [Float]? {
            try data.write(to: file)
            return sound(at: file.path)
        }
        #expect(try read(wav([0, 16384, -32768])) == [0, 0.5, -1])
        // Cut off while it was recorded, so the head promises too much.
        #expect(try read(wav([16384], promised: 1 << 30)) == [0.5])
        #expect(try read(wav([1, 2], rate: 48000)) == nil)
        #expect(try read(wav([1, 2], channels: 2)) == nil)
        #expect(try read(Data("RIFF".utf8)) == nil)
        #expect(try read(Data(repeating: 7, count: 100)) == nil)
        #expect(sound(at: file.path + "-gone") == nil)
    }

    #if canImport(AVFoundation)
    @Test func aPackedDictationSoundsTheSame() throws {
        let samples = (0..<40_000).map { Int16(12_000 * sin(Double($0) * 0.05)) }, file = try folder().appendingPathComponent("a.flac")
        let shape = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: shape, frameCapacity: 40_000))
        buffer.frameLength = 40_000
        samples.withUnsafeBufferPointer { buffer.int16ChannelData![0].update(from: $0.baseAddress!, count: $0.count) }
        do {
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1, AVEncoderBitDepthHintKey: 16,
            ]
            try AVAudioFile(forWriting: file, settings: settings, commonFormat: .pcmFormatInt16, interleaved: true).write(from: buffer)
        }
        #expect(sound(at: file.path) == samples.map { Float($0) / 32768 })
    }
    #endif

    @Test func thePersonalFolderHoldsOneWholeVersion() throws {
        let root = try folder().appendingPathComponent("Personal"), personal = PersonalFolder(root: root)
        try personal.open()
        #expect(try FileManager.default.attributesOfItem(atPath: root.path)[.posixPermissions] as? Int == 0o700)
        #expect(try FileManager.default.attributesOfItem(atPath: personal.candidate.deletingLastPathComponent().path)[.posixPermissions] as? Int == 0o700)
        #if os(macOS)
        #expect(try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        #expect(try personal.candidate.deletingLastPathComponent().resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        #endif
        // The smallest model file there can be.
        let model = Data("GGUF".utf8) + bytes(UInt32(3)) + bytes(UInt64(0)) + bytes(UInt64(0)) + Data(repeating: 0, count: 104)
        try model.write(to: personal.candidate)
        try personal.keep(base: "abc")
        let noteURL = root.appendingPathComponent("voice.json")
        #expect(try FileManager.default.attributesOfItem(atPath: noteURL.path)[.posixPermissions] as? Int == 0o600)
        #if os(macOS)
        #expect(try noteURL.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        #endif
        let note = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: noteURL)) as? [String: Any])
        let sum = try #require(note["sha256"] as? String)
        let versionDir = root.appendingPathComponent(String(sum.prefix(12)))
        let weightsURL = versionDir.appendingPathComponent("voice.gguf")
        #expect(try FileManager.default.attributesOfItem(atPath: versionDir.path)[.posixPermissions] as? Int == 0o700)
        #expect(try FileManager.default.attributesOfItem(atPath: weightsURL.path)[.posixPermissions] as? Int == 0o600)
        #if os(macOS)
        #expect(try versionDir.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        #expect(try weightsURL.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        #endif
        #expect(sum.count == 64 && note["base"] as? String == "abc" && note["byteCount"] as? Int == model.count)
        #expect(FileManager.default.contents(atPath: weightsURL.path) == model)
        // One that is not finished leaves the version in use alone.
        try personal.open()
        try Data([1]).write(to: personal.candidate)
        personal.discard()
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() == [String(sum.prefix(12)), "voice.json"].sorted())
        // The same once more is no fault, and the file under a running engine is still the same one.
        let place = try #require(FileManager.default.attributesOfItem(atPath: weightsURL.path)[.systemFileNumber] as? Int)
        try personal.open()
        try model.write(to: personal.candidate)
        try personal.keep(base: "abc")
        #expect(try FileManager.default.attributesOfItem(atPath: weightsURL.path)[.systemFileNumber] as? Int == place)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() == [String(sum.prefix(12)), "voice.json"].sorted())
        // The lips have files of their own name, and a folder of their own.
        #expect(PersonalFolder.lips("/a/PersonalLips").candidate.path == "/a/PersonalLips/unfinished/lips.gguf")
        #expect(PersonalFolder.voice("/a/Personal").candidate.path == "/a/Personal/unfinished/voice.gguf")
    }

    /// Weights that no note names are nobody's, and nobody would delete them.
    @Test func aVersionWithoutItsNoteGoesAgain() throws {
        let root = try folder().appendingPathComponent("Personal"), personal = PersonalFolder(root: root), note = root.appendingPathComponent("voice.json")
        try personal.open()
        try (Data("GGUF".utf8) + bytes(UInt32(3)) + bytes(UInt64(0)) + bytes(UInt64(0)) + Data(repeating: 0, count: 104)).write(to: personal.candidate)
        // Where the note belongs stands something else.
        try FileManager.default.createDirectory(at: note, withIntermediateDirectories: false)
        #expect(throws: LessonError.broken("personal-keep")) { try personal.keep(base: "abc") }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["voice.json"])
    }

    @Test func nothingIsKeptInAFolderThatIsGone() throws {
        let root = try folder().appendingPathComponent("Personal"), personal = PersonalFolder(root: root)
        try personal.open()
        try FileManager.default.removeItem(at: root)
        #expect(throws: LessonError.self) { try personal.keep(base: "abc") }
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }
}
