import Foundation
import MLX
import VoiceLessons

/// Clips of other people who allowed everybody to use their speech, in one file.
///
/// Some are heard between the lessons, so that the model stays as it is for
/// other voices and with Voice Lock on. The others are read afterwards, to see
/// whether it has. research/voice-learning-2026-12/mlx/pack.py makes the file.
public struct CompanyPack {
    /// The one file in its folder.
    public static let file = "company.safetensors"

    public struct Clip {
        /// 16,000 values a second, -1 to 1.
        public let sound: [Float]
        /// Whom Voice Lock listens to: 256 numbers of the voice, and for every 80 ms the 4 numbers of `ore_speaker_build_fddt`. Nil with the lock off.
        public let lock: (voice: [Float], curve: [Float])?
        /// That person says nothing here, so nothing may be written.
        public let isEmpty: Bool

        public var seconds: Double { Double(sound.count) / 16000 }
    }

    private struct Entry: Decodable {
        let name: String
        let isTest, isEmpty: Bool
    }

    public let lessons, tests: [Clip]

    public init(folder: URL) throws {
        let broken = LessonError.broken("company")
        guard let (arrays, about) = try? loadArraysAndMetadata(url: folder.appendingPathComponent(Self.file)),
              let list = about["clips"], let entries = try? JSONDecoder().decode([Entry].self, from: Data(list.utf8))
        else { throw broken }
        func clip(_ entry: Entry) throws -> Clip {
            guard let sound = arrays[entry.name + ".sound"], sound.dtype == .int16, sound.size > 0 else { throw broken }
            var lock: (voice: [Float], curve: [Float])?
            if let voice = arrays[entry.name + ".voice"], let curve = arrays[entry.name + ".curve"] {
                guard voice.size == 256, curve.ndim == 2, curve.dim(1) == 4, curve.dim(0) > 0 else { throw broken }
                lock = (voice.asType(.float32).asArray(Float.self), curve.asType(.float32).asArray(Float.self))
            }
            return Clip(sound: sound.asArray(Int16.self).map { Float($0) / 32768 }, lock: lock, isEmpty: entry.isEmpty)
        }
        lessons = try entries.filter { !$0.isTest }.map(clip)
        tests = try entries.filter(\.isTest).map(clip)
        guard !lessons.isEmpty, tests.contains(where: \.isEmpty), tests.contains(where: { !$0.isEmpty && $0.lock != nil }) else { throw broken }
    }
}
