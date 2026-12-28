#if os(macOS)
import Foundation

/// Only the pair measured together. A new file is another lesson. ORE also
/// checks the adapter's CRC and its model-table, Lock and camera bindings.
struct EnglishEyesFiles: Equatable, Sendable {
    let digest: Data
    let lesson: EnglishPictureLesson?
    var pictureDigest: Data { lesson?.pictureDigest ?? digest }
    private let spatialFile: SecondEarFileStamp?
    let mouthURL: URL
    let guardURL: URL
    private let adapter: SecondEarFileStamp?
    private let judge: SecondEarFileStamp?

    private static let mouth = ModelManifest.File(
        path: "second-ear-en-eyes.ormouth", byteCount: 13_057_216,
        sha256: "06e73072d9f92c38479144c751642c8c46c94bf4d5166ee8c9d2f14097baba9c"
    )
    private static let guardFile = ModelManifest.File(
        path: "guard.orguard", byteCount: 1_865_344,
        sha256: "68c74c3a6aad494be188e7660638808b620184c246e1c6a0800bfcfe5295d6de"
    )

    init(beside model: URL, digest: Data, lesson: EnglishPictureLesson? = nil) {
        self.lesson = lesson
        spatialFile = lesson.flatMap { SecondEarFileStamp(of: $0.pictureURL) }
        self.digest = digest
        let folder = model.deletingLastPathComponent()
        mouthURL = lesson?.mouthURL ?? folder.appending(path: Self.mouth.path)
        guardURL = folder.appending(path: Self.guardFile.path)
        adapter = SecondEarFileStamp(of: mouthURL)
        judge = SecondEarFileStamp(of: guardURL)
    }

    var hasBoth: Bool {
        adapter?.byteCount == (lesson?.mouth ?? Self.mouth).byteCount && judge?.byteCount == Self.guardFile.byteCount
            && (lesson == nil || spatialFile?.byteCount == lesson?.spatial.byteCount)
    }

    func verified(
        mouth: ModelManifest.File = EnglishEyesFiles.mouth, guardFile: ModelManifest.File = EnglishEyesFiles.guardFile
    ) -> Bool {
        if let lesson {
            guard digest == lesson.guardDigest, pictureDigest.count == 32,
                  let spatialFile, spatialFile.byteCount == lesson.spatial.byteCount,
                  (try? ModelVerifier().verify(file: lesson.spatial, at: lesson.pictureURL)) != nil,
                  spatialFile == SecondEarFileStamp(of: lesson.pictureURL) else { return false }
        }
        let mouth = lesson?.mouth ?? mouth
        guard digest.count == 32, adapter?.byteCount == mouth.byteCount, judge?.byteCount == guardFile.byteCount,
              (try? ModelVerifier().verify(file: mouth, at: mouthURL)) != nil,
              (try? ModelVerifier().verify(file: guardFile, at: guardURL)) != nil,
              let handle = FileHandle(forReadingAtPath: guardURL.path) else { return false }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 32), data.count == 32,
              data.prefix(8) == Data("ORGUARD1".utf8), data[8..<12].elementsEqual([1, 0, 0, 0]) else { return false }
        let n = Int(data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 12, as: UInt32.self)) })
        guard n > 0, n <= Int(guardFile.byteCount) - 32,
              let json = try? handle.read(upToCount: n), json.count == n,
              let header = try? JSONSerialization.jsonObject(with: json) as? [String: Any]
        else { return false }
        return header["eyes_sha256"] as? String == digest.map { String(format: "%02x", $0) }.joined()
    }
}

extension CohereSecondEar {
    /// Presence and lifetime only. The serial reader verifies the model before
    /// use, openEyes verifies the adapter and guard, and ORE binds that adapter
    /// to the model table, Lock lesson and exact camera model.
    public func installedWhisperFiles(camera: URL) -> (@Sendable () -> Bool)? {
        guard !Self.isBuilt else { return nil } // The C++ reader has no Lock or mouth input.
        return EnglishEyesFiles.whisperFiles(beside: file, camera: camera)
    }
}

extension EnglishEyesFiles {
    static func whisperFiles(beside model: URL, camera: URL) -> (@Sendable () -> Bool)? {
        let pair = EnglishEyesFiles(beside: model, digest: Data())
        let lesson = model.deletingPathExtension().appendingPathExtension("orearlk")
        guard let expected = CohereSecondEar.published.first,
              model.lastPathComponent == expected.path, pair.hasBoth,
              let base = SecondEarFileStamp(of: model), base.byteCount == expected.byteCount,
              let lock = SecondEarFileStamp(of: lesson), lock.byteCount == 23_473_536,
              let eyes = SecondEarFileStamp(of: camera), eyes.byteCount > 0 else { return nil }
        return {
            SecondEarFileStamp(of: model) == base && SecondEarFileStamp(of: lesson) == lock
                && SecondEarFileStamp(of: camera) == eyes
                && EnglishEyesFiles(beside: model, digest: Data()) == pair
        }
    }
}
#endif
