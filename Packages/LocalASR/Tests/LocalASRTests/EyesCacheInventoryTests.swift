import Foundation
import XCTest
@testable import LocalASR

final class EyesCacheInventoryTests: XCTestCase {
    private let temporary = "mouth.eyes.e1.0123abcd.tmp"

    func testOnlyAMissingTemporaryCacheGetsOneRetry() throws {
        let missing = CocoaError(.fileReadNoSuchFile)
        for path in [temporary, "mouth.eyes", "mouth.eyes.e1", temporary + "x", "sub/" + temporary] {
            var calls = 0
            func inspect(_ files: Set<String>, _ error: CocoaError) throws -> URLResourceValues? {
                calls = 0
                return try ModelStore.inventoryValues(at: URL(fileURLWithPath: path), path: path, expected: files) { _ in
                    calls += 1
                    throw error
                }
            }
            if path == temporary {
                XCTAssertNil(try inspect(["mouth.eyes"], missing))
                XCTAssertEqual(calls, 2)
            } else {
                XCTAssertThrowsError(try inspect(["mouth.eyes"], missing))
                XCTAssertEqual(calls, 1)
            }
            XCTAssertThrowsError(try inspect(["mouth.eyes", path], missing))
            XCTAssertThrowsError(try inspect([], missing))
            XCTAssertThrowsError(try inspect(["mouth.eyes"], CocoaError(.fileReadNoPermission)))
            XCTAssertEqual(calls, 1)
        }
    }

    func testTemporaryCacheReplacedByALinkStillFails() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let link = folder.appendingPathComponent(temporary)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        var calls = 0
        XCTAssertThrowsError(try ModelStore.inventoryValues(at: link, path: temporary, expected: ["mouth.eyes"]) { url in
            calls += 1
            if calls == 1 { throw POSIXError(.ENOENT) }
            return try url.resourceValues(forKeys: [.isSymbolicLinkKey])
        }) { error in
            XCTAssertEqual(error as? ModelStoreError, .repairRequired("\(self.temporary) is a symbolic link"))
        }
        XCTAssertEqual(calls, 2)
    }
}
