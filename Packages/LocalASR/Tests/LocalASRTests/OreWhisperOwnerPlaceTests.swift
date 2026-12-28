import Foundation
@testable import LocalASR
import XCTest

final class OreWhisperOwnerPlaceTests: XCTestCase {
    func testConcurrentLessonsBothReachTheSavedPlace() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("place")
        let store = OreWhisperOwnerPlaceStore(fileURL: url)
        let generation = store.currentGeneration
        let lessons = [173, 211].map { pitch in
            (0..<96_000).map { Float(0.01 * sin(2 * .pi * Double(pitch * $0) / 48_000)) }
        }
        DispatchQueue.concurrentPerform(iterations: 2) { i in
            let raw = Array(repeating: lessons[i], count: 3)
            XCTAssertTrue(store.add(raw48: raw, expectedGeneration: generation))
        }
        XCTAssertEqual(store.load()?.takes, 2)
        XCTAssertEqual(OreWhisperOwnerPlaceStore(fileURL: url).load()?.takes, 2)
        try store.clear()
        XCTAssertFalse(store.add(raw48: Array(repeating: lessons[0], count: 3), expectedGeneration: generation))
        XCTAssertNil(store.load())
    }
}
