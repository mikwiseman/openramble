@testable import DictationCore
import XCTest

final class HelperEyesPortTests: XCTestCase {
    private struct HintsOnly: EyesEngineRunning {
        let dimension = 256
        func begin() -> Bool { true }
        func feed(pixels: [UInt8], seen: [UInt8], count: Int) -> Bool { true }
        func finish(maxSteps: Int) -> [Float]? { nil }
    }

    func testExistingHintsEngineNeverOffersUnboundPictures() {
        let engine: any EyesEngineRunning = HintsOnly()
        engine.setCapturePictures(true)
        XCTAssertNil(engine.fileSHA256)
        XCTAssertNil(engine.readPictures())
        engine.setCapturePictures(false)
    }
}
