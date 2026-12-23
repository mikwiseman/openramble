import Foundation
import MLX
import Testing

@testable import LessonTeacher

private let environment = ProcessInfo.processInfo.environment

/// The whole teacher against mlx-whisper, where the model is at hand.
///
/// TEACHER is the model's folder, CLIPS one with WAV files (16,000 samples a second,
/// 16 bits, one channel) and beside each a .txt of the same name with what mlx-whisper
/// wrote. A clip takes two minutes without a graphics chip, and only in a release build.
/// TEACHER_FIRST_TRY=1 leaves out the tries by chance, which cannot come out the same.
/// TEACHER_AS_ON_MAC=1 keeps the tables packed and the floats half; a processor needs
/// hours for that, so give it a tiny model.
@Suite(.enabled(if: environment["TEACHER"] != nil && environment["CLIPS"] != nil), .serialized)
struct ClipsTests {
    @Test func writesWhatMLXWhisperWrites() throws {
        let folder = URL(fileURLWithPath: environment["TEACHER"]!), clips = URL(fileURLWithPath: environment["CLIPS"]!)
        let teacher = environment["TEACHER_AS_ON_MAC"] == nil
            ? try Teacher(folder: folder) : try Teacher(folder: folder, type: .float16, opens: false)
        if environment["TEACHER_FIRST_TRY"] != nil { teacher.temperatures = [0] }
        let names = try FileManager.default.contentsOfDirectory(atPath: clips.path)
            .filter { $0.hasSuffix(".wav") }.sorted()
        #expect(!names.isEmpty)
        for name in names {
            let wav = clips.appendingPathComponent(name)
            let text = wav.deletingPathExtension().appendingPathExtension("txt")
            let expected = String(decoding: try read(text), as: UTF8.self)
            let sound = try samples(wav), began = ContinuousClock.now
            let heard = try teacher.hear(sound)
            let same = heard.text == Vocabulary.trimmed(expected)
            #expect(same, "\(name)")
            print(
                name, same ? "same" : "DIFFERENT", heard.language, heard.averageLogProbability,
                heard.noSpeechProbability, heard.compressionRatio, heard.temperature, ContinuousClock.now - began,
                "peak MB", Memory.peakMemory >> 20)
            if !same { print("  mlx-whisper:", Vocabulary.trimmed(expected), "\n  here:       ", heard.text) }
        }
    }

    private func read(_ file: URL) throws -> Data {
        try FileHandle(forReadingFrom: file).readToEnd() ?? Data()
    }

    private func samples(_ file: URL) throws -> [Float] {
        let bytes = [UInt8](try read(file))
        var at = 12
        while String(decoding: bytes[at..<(at + 4)], as: UTF8.self) != "data" {
            at += 8 + (0..<4).reduce(0) { $0 + Int(bytes[at + 4 + $1]) << (8 * $1) }
        }
        return stride(from: at + 8, to: bytes.count - 1, by: 2).map {
            Float(Int16(bitPattern: UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8)) / 32768
        }
    }
}
