#if os(macOS)
import DictationCore
import XCTest
@testable import LocalASR

/// Without the right file nobody answers, and the take goes on as if there were no reader.
/// What it says with the file is compared in `research/russian-lips-2026-12`: it is in no repository.
final class OreRussianLipsTests: XCTestCase {
    private var folder = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: UUID().uuidString, directoryHint: .isDirectory)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func take(until end: ContinuousClock.Instant = .now + .seconds(20)) -> RussianLips.Take {
        let pictures = 4, crops = [UInt8](repeating: 90, count: pictures * LipCropSequence.pixelsPerFrame)
        return .init(
            session: DictationSessionID(),
            film: LipCropSequence(frameCount: pictures, lip: crops, face: crops, faceSeen: Array(repeating: true, count: pictures), firstFrameTimestamp: 0),
            hearing: EncoderTapFrames(frames: Array(repeating: 0.1, count: 2 * 1024), frameCount: 2, dim: 1024),
            words: ["да"], end: end
        )
    }

    func testNobodyAnswersWithoutAFileOrWithABrokenOne() async throws {
        let file = folder.appending(path: "lips-ru.gguf")
        let reader = OreRussianLips(file: file)
        reader.prepare()
        let without = await reader.read(take())
        XCTAssertNil(without)
        // The page of the trial lays one there between two dictations. This one is none.
        try Data(repeating: 7, count: 4_096).write(to: file)
        let broken = await reader.read(take())
        XCTAssertNil(broken)
        reader.rest()
        let late = await reader.read(take(until: .now))
        XCTAssertNil(late)
    }
}
#endif
