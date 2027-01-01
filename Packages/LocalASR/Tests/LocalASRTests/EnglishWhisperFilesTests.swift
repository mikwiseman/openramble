#if os(macOS)
import Foundation
import XCTest
@testable import LocalASR

/// Presence and in-flight replacement checks only. Sparse placeholders cannot
/// pass the reader's separate digest and lesson checks.
final class EnglishWhisperFilesTests: XCTestCase {
    func testMissingOrReplacedFilesWithdrawPermission() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        func put(_ url: URL, _ length: UInt64) throws {
            if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
            // Linux gives the new file the number of the old one and reads its clock in
            // steps of a few milliseconds: at once, the two can look the same.
            Thread.sleep(forTimeInterval: 0.02)
            try Data().write(to: url)
            let file = try FileHandle(forWritingTo: url)
            defer { try? file.close() }
            try file.truncate(atOffset: length)
        }

        let teacher = try XCTUnwrap(CohereSecondEar.published.first)
        let model = root.appending(path: teacher.path)
        let camera = root.appending(path: "mouth.eyes")
        let files: [(URL, UInt64)] = [
            (model, UInt64(teacher.byteCount)), (camera, 16),
            (model.deletingPathExtension().appendingPathExtension("orearlk"), 23_473_536),
            (root.appending(path: "second-ear-en-eyes.ormouth"), 13_057_216),
            (root.appending(path: "guard.orguard"), 1_865_344)
        ]
        for (url, length) in files {
            XCTAssertNil(EnglishEyesFiles.whisperFiles(beside: model, camera: camera))
            try put(url, length)
        }
        for (url, length) in files {
            let allowed = try XCTUnwrap(EnglishEyesFiles.whisperFiles(beside: model, camera: camera))
            XCTAssertTrue(allowed())
            try put(url, length)
            XCTAssertFalse(allowed())
            try fm.removeItem(at: url)
            XCTAssertNil(EnglishEyesFiles.whisperFiles(beside: model, camera: camera))
            try put(url, length)
        }
        try put(model, UInt64(teacher.byteCount) - 1)
        XCTAssertNil(EnglishEyesFiles.whisperFiles(beside: model, camera: camera))
    }
}
#endif
