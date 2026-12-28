#if os(macOS)
import DictationCore
import Foundation

/// A private local experiment. Both files are pinned. This cannot install a
/// model or change which camera supplies the primary reader and its guard.
public struct EnglishPictureLesson: Sendable, Equatable {
    let folder: URL
    let spatial: ModelManifest.File
    let mouth: ModelManifest.File
    let guardDigest: Data

    var pictureURL: URL { folder.appending(path: spatial.path) }
    var mouthURL: URL { folder.appending(path: mouth.path) }

    public static func matched60(at folder: URL) -> Self {
        Self(
            folder: folder,
            spatial: .init(
                path: "english-helper.eyes", byteCount: 14_531_456,
                sha256: "b247f696f2e6d3c6921fa3b4e02c50ad97343af94858209ea4f45a73c90d0466"
            ),
            mouth: .init(
                path: "second-ear-en-eyes.ormouth", byteCount: 13_057_216,
                sha256: "580c95005704976ee991eac3b9d6c9e01e7c5df01e0895d387098d9f45b0364c"
            ),
            guardDigest: Self.bytes("4ea8456a7a8d8882bf40d5c95b7da595409200890d4b651153428aa04ed02c2d")
        )
    }

    var pictureDigest: Data { Self.bytes(spatial.sha256) }

    private static func bytes(_ hex: String) -> Data {
        let raw = Array(hex.utf8)
        guard raw.count == 64 else { return Data() }
        var result = Data()
        for i in stride(from: 0, to: raw.count, by: 2) {
            guard let b = UInt8(String(decoding: raw[i..<(i + 2)], as: UTF8.self), radix: 16) else { return Data() }
            result.append(b)
        }
        return result
    }

    public func using(_ primary: any EyesEngineRunning) -> (any EyesEngineRunning)? {
        guard primary.fileSHA256 == guardDigest, primary.dimension == 256, primary.halfInputDimension == 512,
              let before = SecondEarFileStamp(of: pictureURL), before.byteCount == spatial.byteCount,
              let path = LipReadingPolicy.LocalModelPath(pictureURL.path),
              (try? ModelVerifier().verify(file: spatial, at: pictureURL)) != nil,
              let helper = try? OreAdapter.EyesEngine(modelPath: path, picturesOnly: true),
              helper.dimension == 256, helper.fileSHA256 == pictureDigest,
              before == SecondEarFileStamp(of: pictureURL) else { return nil }
        return PairedPictureEngine(primary: primary, helper: helper)
    }
}

/// EnglishFilm consumes picture rows. All hint and speaker-selection calls
/// stay on the primary. A failed helper cannot be replaced halfway through
/// an English film. The primary can always finish its own dictation.
final class PairedPictureEngine: EyesEngineRunning, @unchecked Sendable {
    private let primary: any EyesEngineRunning
    private let helper: any EyesEngineRunning
    private let lock = NSLock()
    private var enabled = false
    private var together = false
    private var frames = 0
    private var finished = false

    init(primary: any EyesEngineRunning, helper: any EyesEngineRunning) {
        self.primary = primary
        self.helper = helper
    }

    var dimension: Int { primary.dimension }
    var halfInputDimension: Int { primary.halfInputDimension }
    var fileSHA256: Data? { primary.fileSHA256 }
    var pictureSHA256: Data? { helper.fileSHA256 }

    func setCaptureHalfInput(_ enabled: Bool) { primary.setCaptureHalfInput(enabled) }
    func readHalfInput(maxSteps: Int) -> [Float]? { primary.readHalfInput(maxSteps: maxSteps) }

    func setCapturePictures(_ enabled: Bool) {
        lock.withLock {
            self.enabled = enabled
            if !enabled { together = false }
            helper.setCapturePictures(enabled)
        }
    }

    func begin() -> Bool {
        lock.withLock {
            frames = 0
            finished = false
            let ready = primary.begin()
            together = ready && enabled && helper.begin()
            return ready
        }
    }

    func feed(pixels: [UInt8], seen: [UInt8], count: Int) -> Bool {
        lock.withLock {
            guard !finished, primary.feed(pixels: pixels, seen: seen, count: count) else {
                together = false
                return false
            }
            frames += count
            if together { together = helper.feed(pixels: pixels, seen: seen, count: count) }
            return true
        }
    }

    func finish(maxSteps: Int) -> [Float]? {
        lock.withLock {
            let hints = primary.finish(maxSteps: maxSteps)
            if together, !finished { together = helper.finish(maxSteps: 0)?.isEmpty == true }
            finished = true
            return hints
        }
    }

    func readPictures() -> (pictures: [Float], seen: [UInt8], count: Int)? {
        lock.withLock {
            guard together, let picture = helper.readPictures(),
                  picture.count == (finished ? frames : max(0, frames - 2)) else { return nil }
            return picture
        }
    }
}
#endif
