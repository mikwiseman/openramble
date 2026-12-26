import DictationCore
import XCTest
@testable import DictationAudio

/// The copy of a take written from memory is asked for when the take's own
/// file failed, so it may be the only recording there is. A full disk can
/// refuse its last step, the header or the rename, when all the sound is
/// already down. Then it stays, and automatic recovery finishes it.
final class FullDiskCopyTests: XCTestCase {
    private enum DiskFull: Error { case refused }

    private var directory: URL!
    private var original: URL!
    private let samples = [Float](repeating: 0.1, count: 32_000)

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appending(path: "full-disk-copy-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        original = directory.appending(path: "take.wav")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testAWholeCopyStaysWhenItsHeaderIsRefused() async throws {
        let disposed = try await failedCopy { handle, data in
            guard data.count > 44 else { throw DiskFull.refused }
            try handle.write(contentsOf: data)
        }
        XCTAssertEqual(disposed, 0, "the only recording of the take was deleted")
        XCTAssertEqual(copies(), [64_044])
    }

    /// What stays is no dead file: the next look for abandoned takes makes a
    /// whole recording of it.
    func testTheCopyThatStaysComesBackWhole() async throws {
        _ = try await failedCopy { handle, data in
            guard data.count > 44 else { throw DiskFull.refused }
            try handle.write(contentsOf: data)
        }
        for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            try FileManager.default.setAttributes(
                [.modificationDate: Date().addingTimeInterval(-600)], ofItemAtPath: file.path
            )
        }
        let recovered = directory.appending(path: "Recovered", directoryHint: .isDirectory)
        let result = try await RecordingRecoveryStore(directory: recovered).importAbandoned(from: directory)
        XCTAssertEqual(result.recordings.count, 1)
        XCTAssertEqual(try result.recordings.first.map { try Data(contentsOf: $0).count }, 64_044)
    }

    func testFailedHeaderDoesNotRecoverBothTheOriginalAndTheRebuild() async throws {
        try await checkOneRecovery(failSync: false)
    }

    func testFailedSyncDoesNotRecoverBothTheOriginalAndTheRebuild() async throws {
        try await checkOneRecovery(failSync: true)
    }

    private func checkOneRecovery(failSync: Bool) async throws {
        let writer = WAVWriter(url: original)
        try writer.open()
        try writer.append(Array(samples.prefix(16_000)))
        writer.abandonForRecovery()

        let copy = MemoryRecoveryWAV(
            originalURL: original, samples: samples, sampleRate: 16_000,
            writerFactory: { url, rate in
                WAVWriter(url: url, sampleRate: rate, synchronizer: { _ in throw DiskFull.refused }) { handle, data in
                    if !failSync, data.count == 44 { throw DiskFull.refused }
                    try handle.write(contentsOf: data)
                }
            },
            disposer: { try? FileManager.default.removeItem(at: $0) }
        )
        do {
            _ = try await copy.materialize()
            XCTFail("the injected write failure should be reported")
        } catch {}
        let result = try await recover()
        XCTAssertEqual(try result.map { try Data(contentsOf: $0).count }, [64_044])
    }

    private func recover() async throws -> [URL] {
        let store = RecordingRecoveryStore(directory: directory.appending(path: "Recovered"), compatibilityGrace: 0)
        return try await store.importAbandoned(from: directory).recordings
    }

    func testAWholeCopyStaysWhenItsRenameIsRefused() async throws {
        let disposed = try await failedCopy(blockRename: true) { try $0.write(contentsOf: $1) }
        XCTAssertEqual(disposed, 0, "the only recording of the take was deleted")
        XCTAssertEqual(copies(), [64_044])
    }

    /// The disk filled up half-way, and the take's own file never opened.
    func testAHalfWrittenCopyStaysWhenItHoldsTheMostSound() async throws {
        let disposed = try await failedCopy { handle, data in
            try handle.write(contentsOf: data.prefix(32_000))
            throw DiskFull.refused
        }
        XCTAssertEqual(disposed, 0)
        XCTAssertEqual(copies(), [32_044])
    }

    /// The person hears within 150 ms whether the sound is safe. A pause and a
    /// second try made the answer late, and they read that it was saved.
    func testACopyThatCannotBeWrittenIsReportedAtOnce() async throws {
        let tries = DisposedCount()
        let copy = MemoryRecoveryWAV(
            originalURL: original, samples: samples, sampleRate: 16_000, disposition: RecordingDisposition(),
            writerFactory: { url, rate in
                tries.add()
                return WAVWriter(url: url, sampleRate: rate, dataWriter: { _, _ in throw DiskFull.refused })
            }
        )
        do {
            _ = try await copy.materialize()
            XCTFail("the injected write failure should be reported")
        } catch {}
        XCTAssertEqual(tries.value, 1)
    }

    func testOutOfSpaceInTheMiddleOfASampleKeepsAllCompleteSamples() async throws {
        _ = try await failedCopy { handle, data in
            try handle.write(contentsOf: data.prefix(32_001))
            throw CocoaError(.fileWriteOutOfSpace)
        }
        let result = try await recover()
        let data = try Data(contentsOf: XCTUnwrap(result.first))
        XCTAssertEqual(data.count, 32_044)
        XCTAssertEqual(Array(data[40..<44]), [0, 125, 0, 0])
        XCTAssertEqual(Array(data.suffix(2)), [204, 12])
    }

    func testAHalfWrittenCopyGoesWhenTheTakesOwnFileHoldsMore() async throws {
        let writer = WAVWriter(url: original)
        try writer.open()
        try writer.append(Array(samples.prefix(24_000)))
        writer.abandonForRecovery()
        let disposed = try await failedCopy { handle, data in
            try handle.write(contentsOf: data.prefix(32_000))
            throw DiskFull.refused
        }
        XCTAssertEqual(disposed, 1)
        XCTAssertEqual(copies(), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: original.path))
    }

    /// Too short to recognize: the launch import would delete it in silence.
    func testACopyWithNoSpeechToSpeakOfGoes() async throws {
        let disposed = try await failedCopy { handle, data in
            try handle.write(contentsOf: data.prefix(3_200))
            throw DiskFull.refused
        }
        XCTAssertEqual(disposed, 1)
        XCTAssertEqual(copies(), [])
    }

    func testAWholeCopyGoesWhenThePersonThrewTheTakeAway() async throws {
        let disposition = RecordingDisposition()
        let disposed = try await failedCopy(disposition: disposition) { handle, data in
            guard data.count > 44 else {
                disposition.requestDelete()
                throw DiskFull.refused
            }
            try handle.write(contentsOf: data)
        }
        XCTAssertEqual(disposed, 1)
        XCTAssertEqual(copies(), [])
    }

    /// Write the copy on a disk that refuses something, and count what was
    /// handed over for deletion.
    private func failedCopy(
        disposition: RecordingDisposition? = nil,
        blockRename: Bool = false,
        disk: @escaping WAVWriter.DataWriter
    ) async throws -> Int {
        let disposed = DisposedCount()
        let copy = MemoryRecoveryWAV(
            originalURL: original,
            samples: samples,
            sampleRate: 16_000,
            disposition: disposition,
            writerFactory: { url, sampleRate in
                if blockRename {
                    try? FileManager.default.createDirectory(
                        at: url.deletingPathExtension(), withIntermediateDirectories: false
                    )
                }
                return WAVWriter(url: url, sampleRate: sampleRate, dataWriter: disk)
            },
            disposer: { url in
                disposed.add()
                try? FileManager.default.removeItem(at: url)
            }
        )
        do {
            _ = try await copy.materialize()
            XCTFail("the disk refused, and the copy was still called whole")
        } catch {}
        return disposed.value
    }

    /// The sizes of the copies left on disk.
    private func copies() -> [Int] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.fileSizeKey]
        )) ?? []
        return files.filter { $0.pathExtension == "partial" }
            .compactMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }
    }
}

private final class DisposedCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}
