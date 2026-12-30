import XCTest
@testable import DictationCore

final class RecordingRecoveryStoreTests: XCTestCase {
    private var root: URL!
    private var takes: URL!
    private var recovered: URL!

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "recording-recovery-\(UUID().uuidString)", directoryHint: .isDirectory)
        takes = root.appending(path: "Takes", directoryHint: .isDirectory)
        recovered = root.appending(path: "RecoveredAudio", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: takes, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func take(_ name: String, bytes: Int = 8) throws -> URL {
        let url = takes.appending(path: name)
        try Data(repeating: 7, count: bytes).write(to: url)
        try backdate(url)
        return url
    }

    /// A crash leftover is old by the time the app relaunches; a fresh file is
    /// protected by the live-recording guard and must be aged explicitly.
    private func backdate(_ url: URL, by seconds: TimeInterval = 120) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-seconds)],
            ofItemAtPath: url.path
        )
    }

    /// Header that WAVWriter managed to write before process kill: format
    /// is already valid, but the dimensions are still zero, although the PCM payload is on disk.
    private func abandonedWAV(_ name: String, sampleBytes: Int = 3200) throws -> URL {
        var data = Data()
        func u16(_ value: UInt16) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        func u32(_ value: UInt32) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        u32(36) // process died before the final close
        data.append(contentsOf: "WAVEfmt ".utf8)
        u32(16)
        u16(1)
        u16(1)
        u32(16_000)
        u32(32_000)
        u16(2)
        u16(16)
        data.append(contentsOf: "data".utf8)
        u32(0) // process died before the final close
        data.append(Data(repeating: 7, count: sampleBytes))
        let url = takes.appending(path: name)
        try data.write(to: url)
        try backdate(url)
        return url
    }

    /// A take written moments ago may be the live recording of another
    /// running instance sharing this folder (debug build next to the release
    /// build). The import must leave it exactly where it is — repairing or
    /// deleting it would steal the file out from under the recorder
    /// mid-dictation.
    func testImportLeavesFreshTakeAloneItMayBeALiveRecording() async throws {
        let store = RecordingRecoveryStore(directory: recovered)
        let live = takes.appending(path: "take-live.wav")
        try Data(repeating: 7, count: 64_000).write(to: live)

        let result = try await store.importAbandoned(from: takes)

        XCTAssertEqual(result.newlyImportedCount, 0)
        XCTAssertEqual(result.discardedCorruptCount, 0)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: live.path),
            "a possibly-live take must stay in place, byte for byte"
        )
        let kept = try await store.recordings()
        XCTAssertTrue(kept.isEmpty)
    }

    func testFreshTakeIsRescannedAfterGraceWithoutRelaunch() async throws {
        let fresh = try abandonedWAV("take-fresh-crash.wav", sampleBytes: 32_000)
        try FileManager.default.setAttributes(
            [.modificationDate: Date()],
            ofItemAtPath: fresh.path
        )
        let store = RecordingRecoveryStore(
            directory: recovered,
            compatibilityGrace: 0.05,
            maintenanceRetryDelay: 0.01,
            idleScanInterval: 0.02
        )

        let initial = try await store.importAbandoned(from: takes)
        XCTAssertTrue(initial.recordings.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fresh.path))

        let deadline = Date().addingTimeInterval(60)
        var recoveredFiles: [URL] = []
        while Date() < deadline {
            recoveredFiles = try await store.recordings()
            if recoveredFiles.count == 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(recoveredFiles.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fresh.path))
    }

    func testAutomaticRescanStillWaitsForExclusiveWriterLease() async throws {
        let live = try abandonedWAV("take-live-across-rescan.wav", sampleBytes: 32_000)
        let handle = try FileHandle(forWritingTo: live)
        try RecordingFileLease.acquireExclusive(on: handle)
        let store = RecordingRecoveryStore(
            directory: recovered,
            compatibilityGrace: 0,
            maintenanceRetryDelay: 0.01,
            idleScanInterval: 0.02
        )

        _ = try await store.importAbandoned(from: takes)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(FileManager.default.fileExists(atPath: live.path))
        let whileLeased = try await store.recordings()
        XCTAssertTrue(whileLeased.isEmpty)

        try handle.close()
        let deadline = Date().addingTimeInterval(60)
        var recoveredFiles: [URL] = []
        while Date() < deadline {
            recoveredFiles = try await store.recordings()
            if recoveredFiles.count == 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(recoveredFiles.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: live.path))
    }

    func testFreshPartialAndPendingMarkerAreReconciledInProcess() async throws {
        let partial = try abandonedWAV(
            "memory-recovery-fresh-rescan.wav.partial",
            sampleBytes: 32_000
        )
        try FileManager.default.setAttributes(
            [.modificationDate: Date()],
            ofItemAtPath: partial.path
        )
        try FileManager.default.createDirectory(at: recovered, withIntermediateDirectories: true)
        let pending = recovered.appending(
            path: ".openramble-recovery-\(UUID().uuidString.lowercased()).pending"
        )
        try Data("source.wav".utf8).write(to: pending)
        let store = RecordingRecoveryStore(
            directory: recovered,
            compatibilityGrace: 0.05,
            maintenanceRetryDelay: 0.01,
            idleScanInterval: 0.02
        )

        _ = try await store.importAbandoned(from: takes)

        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline {
            if try await store.recordings().count == 1,
               !FileManager.default.fileExists(atPath: pending.path) {
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        let reconciled = try await store.recordings()
        XCTAssertEqual(reconciled.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: pending.path))
    }

    func testKernelLeaseProtectsBackdatedLiveTakeUntilItsWriterDies() async throws {
        let live = try abandonedWAV("take-live-but-stale.wav", sampleBytes: 32_000)
        let handle = try FileHandle(forWritingTo: live)
        try RecordingFileLease.acquireExclusive(on: handle)
        let store = RecordingRecoveryStore(directory: recovered)

        let whileLive = try await store.importAbandoned(from: takes)

        XCTAssertEqual(whileLive.newlyImportedCount, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: live.path))
        try handle.close()

        let afterOwnerExit = try await store.importAbandoned(from: takes)
        XCTAssertEqual(afterOwnerExit.newlyImportedCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: live.path))
        XCTAssertEqual(afterOwnerExit.recordings.count, 1)
    }

    func testKernelLeaseProtectsBackdatedMemoryPartialUntilWriterCloses() async throws {
        let partial = try abandonedWAV(
            "memory-recovery-live.wav.partial",
            sampleBytes: 32_000
        )
        let final = partial.deletingPathExtension()
        let handle = try FileHandle(forWritingTo: partial)
        try RecordingFileLease.acquireExclusive(on: handle)
        let store = RecordingRecoveryStore(directory: recovered)

        let whileLive = try await store.importAbandoned(from: takes)

        XCTAssertEqual(whileLive.newlyImportedCount, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: partial.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: final.path))
        try handle.close()

        let afterOwnerExit = try await store.importAbandoned(from: takes)
        XCTAssertEqual(afterOwnerExit.newlyImportedCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: final.path))
        XCTAssertEqual(afterOwnerExit.recordings.count, 1)
    }

    func testImportHoldsItsLeaseContinuouslyThroughRawRepairAndMove() async throws {
        let live = try abandonedWAV("take-claimed-through-repair.wav", sampleBytes: 32_000)
        let takesURL = try XCTUnwrap(takes)
        let enteredRepair = DispatchSemaphore(value: 0)
        let allowRepair = DispatchSemaphore(value: 0)
        let store = RecordingRecoveryStore(
            directory: recovered,
            wavSynchronizer: { handle in
                enteredRepair.signal()
                _ = allowRepair.wait(timeout: .now() + 2)
                try handle.synchronize()
            },
            partialMover: { source, destination in
                try FileManager.default.moveItem(at: source, to: destination)
            }
        )
        let importing = Task {
            try await store.importAbandoned(from: takesURL)
        }

        XCTAssertEqual(enteredRepair.wait(timeout: .now() + 1), .success)
        defer { allowRepair.signal() }
        let lateWriter = try FileHandle(forWritingTo: live)
        defer { try? lateWriter.close() }
        XCTAssertThrowsError(try RecordingFileLease.acquireExclusive(on: lateWriter))
        allowRepair.signal()

        let result = try await importing.value
        XCTAssertEqual(result.newlyImportedCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: live.path))
    }

    func testImportHoldsItsLeaseContinuouslyThroughPartialPublish() async throws {
        let partial = try abandonedWAV(
            "memory-recovery-claimed-through-publish.wav.partial",
            sampleBytes: 32_000
        )
        let takesURL = try XCTUnwrap(takes)
        let enteredMove = DispatchSemaphore(value: 0)
        let allowMove = DispatchSemaphore(value: 0)
        let store = RecordingRecoveryStore(
            directory: recovered,
            wavSynchronizer: { try $0.synchronize() },
            partialMover: { source, destination in
                enteredMove.signal()
                _ = allowMove.wait(timeout: .now() + 2)
                try FileManager.default.moveItem(at: source, to: destination)
            }
        )
        let importing = Task {
            try await store.importAbandoned(from: takesURL)
        }

        XCTAssertEqual(enteredMove.wait(timeout: .now() + 1), .success)
        defer { allowMove.signal() }
        let lateWriter = try FileHandle(forWritingTo: partial)
        defer { try? lateWriter.close() }
        XCTAssertThrowsError(try RecordingFileLease.acquireExclusive(on: lateWriter))
        allowMove.signal()

        let result = try await importing.value
        XCTAssertEqual(result.newlyImportedCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path))
    }

    func testPreserveMovesWAVOutOfActiveTakes() async throws {
        let source = try take("failed.wav")
        let store = RecordingRecoveryStore(directory: recovered)

        let preserved = try await store.preserve(source)
        let destination = try XCTUnwrap(preserved)

        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertEqual(try Data(contentsOf: destination), Data(repeating: 7, count: 8))
    }

    func testTransactionalPreserveCommitsWithoutForegroundPublication() async throws {
        let source = try take("transaction.wav", bytes: 32)
        let store = RecordingRecoveryStore(directory: recovered)

        let ticket = store.beginPreserve(source)
        let outcome = await ticket.value()

        guard case let .committed(destination) = outcome else {
            return XCTFail("expected committed transaction, got \(outcome)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(try Data(contentsOf: destination), Data(repeating: 7, count: 32))
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: destination.path),
            "a UI timeout must not make late technical recovery disappear"
        )
    }

    func testPublishedTransactionImmediatelyRefreshesMaintenanceObservers() async throws {
        let store = RecordingRecoveryStore(
            directory: recovered,
            maintenanceRetryDelay: 10,
            idleScanInterval: 10
        )
        _ = try await store.importAbandoned(from: takes)
        let results = await store.maintenanceResults()
        let published = expectation(description: "published recovery is visible without idle scan")
        let observer = Task {
            for await result in results {
                if result.recordings.contains(where: {
                    $0.lastPathComponent.contains("recording-")
                }) {
                    published.fulfill()
                    return
                }
            }
        }
        defer { observer.cancel() }

        let source = try take("late-visible.wav", bytes: 32)
        let ticket = store.beginPreserve(source)
        guard case .committed = await ticket.value() else {
            return XCTFail("expected committed recovery transaction")
        }
        ticket.markPublished()

        await fulfillment(of: [published], timeout: 0.2)
    }

    func testTransactionDeleteDispositionRemovesSourceDestinationAndMarkerAsOneBatch() async throws {
        let source = try take("cancelled.wav", bytes: 32)
        let store = RecordingRecoveryStore(directory: recovered)

        let ticket = store.beginPreserve(source)
        ticket.requestDelete()
        let outcome = await ticket.value()
        XCTAssertEqual(outcome, .deleted)

        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline,
              FileManager.default.fileExists(atPath: source.path)
                || FileManager.default.fileExists(atPath: ticket.destinationURL.path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: ticket.destinationURL.path))
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: recovered.path)) ?? []
        XCTAssertFalse(entries.contains { $0.hasSuffix(".pending") })
    }

    func testTransactionCanAcknowledgeFsyncedDeleteIntent() async throws {
        let source = try take("durable-cancel.wav", bytes: 32)
        let store = RecordingRecoveryStore(directory: recovered)
        let ticket = store.beginPreserve(source)

        let durable = await ticket.requestDeleteDurably()

        XCTAssertTrue(durable)
        let sourceMarker = RecordingDeletionIntent.markerURL(for: source)
        let destinationMarker = RecordingDeletionIntent.markerURL(for: ticket.destinationURL)
        XCTAssertTrue(
            RecordingDeletionIntent.targetURL(for: sourceMarker) == source
                || RecordingDeletionIntent.targetURL(for: destinationMarker)
                    == ticket.destinationURL,
            "an absent late-create path must retain an exact durable intent"
        )
    }

    func testFailedTransactionNeverDeletesTheSourceOnNextLaunch() async throws {
        let source = try take("must-survive.wav", bytes: 32)
        try Data("not a directory".utf8).write(to: recovered)
        let store = RecordingRecoveryStore(directory: recovered)

        let outcome = await store.beginPreserve(source).value()

        guard case let .notCommitted(sourceRemains, _) = outcome else {
            return XCTFail("expected a failed transaction, got \(outcome)")
        }
        XCTAssertTrue(sourceRemains)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    func testStaleKeepMarkerNeverDeletesACommittedRecoveryWAV() async throws {
        try FileManager.default.createDirectory(at: recovered, withIntermediateDirectories: true)
        let id = UUID().uuidString.lowercased()
        let destination = recovered.appending(path: "recording-test-\(id).wav")
        let marker = recovered.appending(path: ".openramble-recovery-\(id).pending")
        try Data(repeating: 9, count: 32).write(to: destination)
        try Data("old-source.wav".utf8).write(to: marker)
        try backdate(marker)
        let store = RecordingRecoveryStore(directory: recovered)

        _ = try await store.importAbandoned(from: takes)

        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }

    @MainActor
    func testSuccessfulManualPasteAfterAutomaticRecoveryRetiresTheMovedSound() async throws {
        let take = try abandonedWAV("take-waiting.wav", sampleBytes: 32_000)
        let store = RecordingRecoveryStore(directory: recovered)
        let inserter = FakeInserter()
        await inserter.setError(.pasteNotRead)
        let controller = DictationController(
            capture: WaitingCapture(file: take),
            transcribe: { _ in ASRResult(text: "Friday.", audioDuration: 1, processingDuration: 0) },
            inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(), recordingRecovery: store
        )
        controller.onTakeFinished = { _, _, _, _, _ in false }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<12_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(5)) }
        controller.stop()
        for _ in 0..<12_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(5)) }
        let waiting = try XCTUnwrap(controller.pendingRecoveryFile)
        let result = try await store.importAbandoned(from: takes)
        let moved = try XCTUnwrap(result.recordings.first)
        controller.retryLanded(waiting)

        await RecordingFileDisposer.shared.waitUntilIdle()
        XCTAssertFalse(FileManager.default.fileExists(atPath: moved.path))
        let afterRestart = try await RecordingRecoveryStore(directory: recovered).importAbandoned(from: takes)
        XCTAssertEqual(afterRestart.recordings, [])
    }

    private final class DispositionWaitingCapture: AudioCapturing, @unchecked Sendable {
        private let lock = NSLock()
        private var files: [URL]
        private var currentFile: URL?
        private var disposition: RecordingDisposition?

        init(files: [URL]) {
            self.files = files
        }

        func startRecording() async throws -> URL {
            lock.withLock {
                let next = files.removeFirst()
                currentFile = next
                return next
            }
        }

        func startRecording(
            session: DictationSessionID,
            disposition: RecordingDisposition
        ) async throws -> URL {
            let file = try await startRecording()
            lock.withLock { self.disposition = disposition }
            disposition.register([file])
            return file
        }

        func stopRecording() async throws -> (url: URL, duration: TimeInterval) {
            let file = lock.withLock { currentFile! }
            return (file, 1)
        }

        func freezeRecording() async throws -> CapturedRecording {
            let (file, disp) = lock.withLock {
                defer { disposition = nil }
                return (currentFile!, disposition)
            }
            return CapturedRecording(
                url: file,
                duration: 1,
                disposition: disp ?? RecordingDisposition()
            )
        }

        func abortRecording() async {}
    }

    private final class HeldIntentProbe: @unchecked Sendable {
        private let condition = NSCondition()
        private var entered = false
        private var blocked = true

        func persist(_ urls: [URL]) -> [URL]? {
            condition.lock()
            if !entered {
                entered = true
                condition.broadcast()
                while blocked { condition.wait() }
            }
            condition.unlock()
            var markers: [URL] = []
            do {
                let audioTargets = urls.filter(RecordingDeletionIntent.owns)
                let batchMarker = try RecordingDeletionIntent.persistBatch(for: audioTargets)
                for target in audioTargets {
                    markers.append(try RecordingDeletionIntent.persist(for: target))
                }
                if let batchMarker { markers.append(batchMarker) }
                return urls + markers
            } catch {
                return nil
            }
        }

        func waitUntilEntered() {
            condition.lock()
            while !entered { condition.wait() }
            condition.unlock()
        }

        func release() {
            condition.lock()
            blocked = false
            condition.broadcast()
            condition.unlock()
        }
    }

    private actor HeldPasteNotReadInserter: TextInserting {
        let entered = Gate()
        let allow = Gate()

        func insert(_ text: String, into target: TargetApplication?) async throws {
            await entered.open()
            await allow.pass()
            throw TextInsertionError.pasteNotRead
        }

        func pressReturn() async throws {}
        nonisolated func frontmostApplication() -> TargetApplication? { nil }
    }

    /// The Mac does not let an async function wait for a semaphore itself.
    private nonisolated static func signal(of semaphore: DispatchSemaphore) async -> DispatchTimeoutResult {
        await withCheckedContinuation { waiting in
            DispatchQueue.global().async { waiting.resume(returning: semaphore.wait(timeout: .now() + 2)) }
        }
    }

    private nonisolated static func makeFirstSyncBlockedStore(
        directory: URL,
        enteredRepair: DispatchSemaphore,
        allowRepair: DispatchSemaphore
    ) -> RecordingRecoveryStore {
        let lock = NSLock()
        var blockedOnce = false
        return RecordingRecoveryStore(
            directory: directory,
            wavSynchronizer: { handle in
                let shouldBlock = lock.withLock {
                    if !blockedOnce {
                        blockedOnce = true
                        return true
                    }
                    return false
                }
                if shouldBlock {
                    enteredRepair.signal()
                    _ = allowRepair.wait(timeout: .now() + 5)
                }
                try handle.synchronize()
            },
            partialMover: { try FileManager.default.moveItem(at: $0, to: $1) }
        )
    }

    /// Deterministic stand-in for the race where automatic recovery already
    /// occupies the store actor while a failed paste leaves its sound for retry:
    /// retry tracking must attach before idle without waiting on the store's I/O.
    @MainActor
    func testManualPasteRetiresSoundMovedWhileImportHeldRecoveryStoreActor() async throws {
        _ = try abandonedWAV("memory-recovery-blocker.wav.partial", sampleBytes: 3_200)
        let take = try abandonedWAV("take-waiting.wav", sampleBytes: 32_000)
        let takesURL = try XCTUnwrap(takes)
        let enteredRepair = DispatchSemaphore(value: 0)
        let allowRepair = DispatchSemaphore(value: 0)
        let store = Self.makeFirstSyncBlockedStore(
            directory: recovered,
            enteredRepair: enteredRepair,
            allowRepair: allowRepair
        )

        let importing = Task.detached { try await store.importAbandoned(from: takesURL) }
        let waited = await Self.signal(of: enteredRepair)
        XCTAssertEqual(waited, .success)
        defer { allowRepair.signal() }

        let inserter = FakeInserter()
        await inserter.setError(.pasteNotRead)
        let controller = DictationController(
            capture: WaitingCapture(file: take),
            transcribe: { _ in ASRResult(text: "Friday.", audioDuration: 1, processingDuration: 0) },
            inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(), recordingRecovery: store
        )
        controller.onTakeFinished = { _, _, _, _, _ in false }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<12_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(5)) }
        controller.stop()
        for _ in 0..<12_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(5)) }
        let waiting = try XCTUnwrap(controller.pendingRecoveryFile)

        allowRepair.signal()
        let result = try await importing.value
        let moved = try XCTUnwrap(result.recordings.first)
        controller.retryLanded(waiting)

        await RecordingFileDisposer.shared.waitUntilIdle()
        XCTAssertFalse(FileManager.default.fileExists(atPath: moved.path))
        let afterRestart = try await RecordingRecoveryStore(directory: recovered).importAbandoned(from: takes)
        XCTAssertEqual(afterRestart.recordings, [])
    }

    /// When manual paste finishes, the host drops its last reference to the
    /// waiting disposition right away while the disposer persists the delete
    /// intent asynchronously. Even if automatic recovery is already mid-repair
    /// on that exact file and moves it before the intent hits disk, the moved
    /// copy must still be retired.
    @MainActor
    func testManualPasteRetiresSoundWhenImportMovesMidRepairAfterCallerDropsRef() async throws {
        let take = try abandonedWAV("take-waiting.wav", sampleBytes: 32_000)
        let takesURL = try XCTUnwrap(takes)
        let enteredRepair = DispatchSemaphore(value: 0)
        let allowRepair = DispatchSemaphore(value: 0)
        let store = Self.makeFirstSyncBlockedStore(
            directory: recovered,
            enteredRepair: enteredRepair,
            allowRepair: allowRepair
        )
        let intentProbe = HeldIntentProbe()
        let disposer = RecordingFileDisposer(intentPersistence: intentProbe.persist)
        let inserter = FakeInserter()
        await inserter.setError(.pasteNotRead)
        let controller = DictationController(
            capture: DispositionWaitingCapture(files: [take]),
            transcribe: { _ in ASRResult(text: "Friday.", audioDuration: 1, processingDuration: 0) },
            inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(),
            recordingRecovery: store, disposer: disposer
        )
        controller.onTakeFinished = { _, _, _, _, _ in false }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<12_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(5)) }
        controller.stop()
        for _ in 0..<12_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(5)) }

        let importing = Task.detached { try await store.importAbandoned(from: takesURL) }
        let waited = await Self.signal(of: enteredRepair)
        XCTAssertEqual(waited, .success)
        defer {
            allowRepair.signal()
            intentProbe.release()
        }

        // Mirror AppState: clear pendingRecoveryFile at idle, retire on paste,
        // and drop the host's strong reference while disposer is paused.
        do {
            let waiting = try XCTUnwrap(controller.pendingRecoveryFile)
            controller.releaseDeliveredWords()
            controller.retryLanded(waiting)
        }
        await Task.detached { intentProbe.waitUntilEntered() }.value

        allowRepair.signal()
        _ = try await importing.value
        intentProbe.release()
        await disposer.waitUntilIdle()

        let afterRestart = try await RecordingRecoveryStore(directory: recovered).importAbandoned(from: takes)
        XCTAssertEqual(afterRestart.recordings, [])
    }

    /// Background recovery leaves the take alone while insertion still waits.
    /// Moved after that, it is retired by a later manual paste.
    @MainActor
    func testManualPasteRetiresSoundMovedOnceInsertionHasGivenUp() async throws {
        let take = try abandonedWAV("take-waiting.wav", sampleBytes: 32_000)
        let store = RecordingRecoveryStore(directory: recovered)
        let inserter = HeldPasteNotReadInserter()
        let controller = DictationController(
            capture: DispositionWaitingCapture(files: [take]),
            transcribe: { _ in ASRResult(text: "Friday.", audioDuration: 1, processingDuration: 0) },
            inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(), recordingRecovery: store
        )
        controller.onTakeFinished = { _, _, _, _, _ in false }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<12_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(5)) }
        controller.stop()
        await inserter.entered.pass()

        // Its words are still on their way, so it is no leftover yet.
        let early = try await store.importAbandoned(from: takes)
        XCTAssertEqual(early.recordings, [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: take.path))

        await inserter.allow.open()
        for _ in 0..<12_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(5)) }
        let waiting = try XCTUnwrap(controller.pendingRecoveryFile)
        let movedResult = try await store.importAbandoned(from: takes)
        let moved = try XCTUnwrap(movedResult.recordings.first)
        XCTAssertFalse(FileManager.default.fileExists(atPath: take.path))
        controller.retryLanded(waiting)

        await RecordingFileDisposer.shared.waitUntilIdle()
        XCTAssertFalse(FileManager.default.fileExists(atPath: moved.path))
        let afterRestart = try await RecordingRecoveryStore(directory: recovered).importAbandoned(from: takes)
        XCTAssertEqual(afterRestart.recordings, [])
    }

    /// Never lose a sound that was not pasted: under the exact same move orders,
    /// skipping manual paste keeps the recovered recording for the next launch.
    @MainActor
    func testUnpastedSoundMovedOnceInsertionHasGivenUpSurvivesRestart() async throws {
        let take = try abandonedWAV("take-unpasted.wav", sampleBytes: 32_000)
        let store = RecordingRecoveryStore(directory: recovered)
        let inserter = HeldPasteNotReadInserter()
        let controller = DictationController(
            capture: DispositionWaitingCapture(files: [take]),
            transcribe: { _ in ASRResult(text: "Friday.", audioDuration: 1, processingDuration: 0) },
            inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(), recordingRecovery: store
        )
        controller.onTakeFinished = { _, _, _, _, _ in false }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<12_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(5)) }
        controller.stop()
        await inserter.entered.pass()

        // Its words are still on their way, so it is no leftover yet.
        let early = try await store.importAbandoned(from: takes)
        XCTAssertEqual(early.recordings, [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: take.path))

        await inserter.allow.open()
        for _ in 0..<12_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(5)) }
        let waiting = try XCTUnwrap(controller.pendingRecoveryFile)
        let movedResult = try await store.importAbandoned(from: takes)
        let moved = try XCTUnwrap(movedResult.recordings.first)
        XCTAssertFalse(FileManager.default.fileExists(atPath: take.path))
        XCTAssertTrue(waiting.owns(moved))

        await RecordingFileDisposer.shared.waitUntilIdle()
        let afterRestart = try await RecordingRecoveryStore(directory: recovered).importAbandoned(from: takes)
        XCTAssertEqual(afterRestart.recordings.map(\.standardizedFileURL), [moved.standardizedFileURL])
    }

    /// Two takes waiting for paste must both keep tracking their moved copies:
    /// retiring the first must delete only the first and spare the unpasted second.
    @MainActor
    func testMultipleWaitingRetriesRetireIndependentlyAfterImport() async throws {
        let firstTake = try abandonedWAV("take-first-waiting.wav", sampleBytes: 32_000)
        let secondTake = try abandonedWAV("take-second-waiting.wav", sampleBytes: 48_000)
        let store = RecordingRecoveryStore(directory: recovered)
        let inserter = FakeInserter()
        await inserter.setError(.pasteNotRead)
        let controller = DictationController(
            capture: DispositionWaitingCapture(files: [firstTake, secondTake]),
            transcribe: { _ in ASRResult(text: "Friday.", audioDuration: 1, processingDuration: 0) },
            inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(), recordingRecovery: store
        )
        controller.onTakeFinished = { _, _, _, _, _ in false }

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<12_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(5)) }
        controller.stop()
        for _ in 0..<12_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(5)) }
        let firstWaiting = try XCTUnwrap(controller.pendingRecoveryFile)

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<12_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(5)) }
        controller.stop()
        for _ in 0..<12_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(5)) }
        let secondWaiting = try XCTUnwrap(controller.pendingRecoveryFile)

        let movedResult = try await store.importAbandoned(from: takes)
        XCTAssertEqual(movedResult.recordings.count, 2)

        controller.retryLanded(firstWaiting)
        await RecordingFileDisposer.shared.waitUntilIdle()
        let afterFirstPaste = try await RecordingRecoveryStore(directory: recovered).importAbandoned(from: takes)
        XCTAssertEqual(afterFirstPaste.recordings.count, 1)
        XCTAssertTrue(secondWaiting.owns(try XCTUnwrap(afterFirstPaste.recordings.first)))

        controller.retryLanded(secondWaiting)
        await RecordingFileDisposer.shared.waitUntilIdle()
        let afterSecondPaste = try await RecordingRecoveryStore(directory: recovered).importAbandoned(from: takes)
        XCTAssertEqual(afterSecondPaste.recordings, [])
    }

    @MainActor
    func testDeleteAllReportsPendingUntilRetryAndSparesLaterSpeech() async throws {
        let old = try abandonedWAV("take-busy.wav", sampleBytes: 32_000)
        let lease = try XCTUnwrap(RecordingFileLease.claimExclusiveIfAvailable(at: old))
        defer { lease.release() }
        let store = RecordingRecoveryStore(directory: recovered)
        let controller = DictationController(
            capture: FakeCapture(), transcribe: { _ in throw CancellationError() },
            inserter: FakeInserter(), overlay: FakeOverlay(), sounds: FakeSounds(), recordingRecovery: store
        )
        var cleared: Bool?
        controller.deleteTakesLeftForRecovery { cleared = $0 }
        XCTAssertTrue(controller.isDeletingRecovery)
        for _ in 0..<12_000 where cleared == nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(cleared, false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: old.path))
        let later = takes.appending(path: "take-later.wav")
        try Data(repeating: 1, count: 32_000).write(to: later)
        lease.release()
        for _ in 0..<12_000 where controller.isDeletingRecovery { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(cleared, true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: RecordingDeletionIntent.markerURL(for: old).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: later.path))
    }

    func testDeleteAllSurvivesRestartWhileLeasesAreHeld() async throws {
        let raw = try abandonedWAV("take-busy.wav", sampleBytes: 32_000)
        let partial = try abandonedWAV("memory-recovery-busy.wav.partial", sampleBytes: 32_000)
        let store = RecordingRecoveryStore(directory: recovered)
        let moved = try await store.preserve(abandonedWAV("take-moved.wav", sampleBytes: 32_000))
        let files = [raw, partial, try XCTUnwrap(moved)]
        let leases = try files.map { try XCTUnwrap(RecordingFileLease.claimExclusiveIfAvailable(at: $0)) }
        defer { leases.forEach { $0.release() } }

        await store.deleteWaiting(before: Date(), excluding: [])
        let restarted = RecordingRecoveryStore(directory: recovered)
        let held = try await restarted.importAbandoned(from: takes)
        XCTAssertTrue(held.recordings.isEmpty)
        for file in files {
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: RecordingDeletionIntent.markerURL(for: file).path))
        }
        leases.forEach { $0.release() }
        let after = try await restarted.importAbandoned(from: takes)
        XCTAssertTrue(after.recordings.isEmpty)
        XCTAssertEqual(after.newlyImportedCount, 0)
        for file in files { XCTAssertFalse(FileManager.default.fileExists(atPath: file.path)) }
    }

    /// The folder is reached through a link, as `/var` is on every Mac.
    func testDeletingWaitingTakesSparesTheOneInUseThroughALink() async throws {
        let link = takes.deletingLastPathComponent().appending(path: "Linked", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: takes)
        let inUse = try abandonedWAV("take-in-use.wav", sampleBytes: 32_000)
        let waiting = try abandonedWAV("take-waiting.wav", sampleBytes: 32_000)
        let store = RecordingRecoveryStore(directory: recovered)

        await store.deleteWaiting(before: Date(), excluding: [link.appending(path: inUse.lastPathComponent)])

        XCTAssertTrue(FileManager.default.fileExists(atPath: inUse.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: waiting.path))
    }

    private struct WaitingCapture: AudioCapturing {
        let file: URL
        func startRecording() async throws -> URL { file }
        func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (file, 1) }
        func abortRecording() async {}
    }

    @MainActor
    private func until(_ what: String, _ isTrue: () -> Bool) async throws {
        for _ in 0..<12_000 where !isTrue() { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(isTrue(), what)
    }

    /// A long take is older than a minute before its words are there. Until they
    /// are, it is no leftover.
    @MainActor
    func testATakeThatWaitsForItsWordsIsNoLeftover() async throws {
        let file = try abandonedWAV("take-long.wav", sampleBytes: 64_000)
        let store = RecordingRecoveryStore(directory: recovered)
        let words = Gate(), inserter = FakeInserter()
        let controller = DictationController(
            capture: WaitingCapture(file: file),
            transcribe: { _ in
                await words.pass()
                return ASRResult(text: "Hello there.", audioDuration: 2, processingDuration: 0)
            },
            inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(), recordingRecovery: store
        )
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until("listening") { controller.state == .listening }
        var found = try await store.importAbandoned(from: takes)
        XCTAssertTrue(found.recordings.isEmpty)
        controller.stop()
        try await until("writing") { controller.state == .transcribing }
        found = try await store.importAbandoned(from: takes)
        XCTAssertTrue(found.recordings.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))

        // "Delete all" now: the words still come, and the mark on the disk says
        // that the sound goes, whatever happens to the app until then.
        controller.deleteTakesLeftForRecovery()
        try await until("the sweep") { !controller.isDeletingRecovery }
        found = try await store.importAbandoned(from: takes)
        XCTAssertTrue(found.recordings.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: RecordingDeletionIntent.markerURL(for: file).path))
        await words.open()
        try await until("the words") { controller.state == .idle }
        let typed = await inserter.insertedTexts
        XCTAssertEqual(typed, ["Hello there."])
        try await until("the sound goes") { !FileManager.default.fileExists(atPath: file.path) }
        try await until("the mark goes") {
            !FileManager.default.fileExists(atPath: RecordingDeletionIntent.markerURL(for: file).path)
        }
    }

    /// Ramble was killed between "Delete all" and the words of the last take.
    @MainActor
    func testADeletedTakeDoesNotComeBackAfterACrash() async throws {
        let stopped = try abandonedWAV("take-stopped.wav", sampleBytes: 64_000)
        let words = Gate()
        func controller(_ file: URL) -> DictationController {
            DictationController(
                capture: WaitingCapture(file: file),
                transcribe: { _ in await words.pass(); throw CancellationError() },
                inserter: FakeInserter(), overlay: FakeOverlay(), sounds: FakeSounds(),
                recordingRecovery: RecordingRecoveryStore(directory: recovered)
            )
        }
        let first = controller(stopped)
        first.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until("listening") { first.state == .listening }
        first.stop()
        try await until("writing") { first.state == .transcribing }
        first.deleteTakesLeftForRecovery()
        try await until("the sweep") { !first.isDeletingRecovery }
        XCTAssertTrue(FileManager.default.fileExists(atPath: stopped.path), "its words are still on their way")
        var found = try await RecordingRecoveryStore(directory: recovered).importAbandoned(from: takes)
        XCTAssertTrue(found.recordings.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stopped.path))

        // A microphone that is still open goes on, so its take gets no mark.
        let open = try abandonedWAV("take-open.wav", sampleBytes: 64_000)
        let second = controller(open)
        second.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until("listening") { second.state == .listening }
        second.deleteTakesLeftForRecovery()
        try await until("the second sweep") { !second.isDeletingRecovery }
        XCTAssertFalse(FileManager.default.fileExists(atPath: RecordingDeletionIntent.markerURL(for: open).path))
        found = try await RecordingRecoveryStore(directory: recovered).importAbandoned(from: takes)
        XCTAssertEqual(found.recordings.count, 1)
        await words.open()
    }

    private struct PendingRebuildCapture: AudioCapturing {
        let url: URL
        let partialURL: URL
        let finalURL: URL
        let registered = MeasurementBox<Bool>()
        let proceed = Gate()
        private let disposition = MeasurementBox<RecordingDisposition>()

        func startRecording() async throws -> URL { url }
        func startRecording(
            session _: DictationSessionID,
            disposition: RecordingDisposition
        ) async throws -> URL {
            self.disposition.set(disposition)
            disposition.register([url])
            return url
        }
        func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (url, 2) }
        func abortRecording() async {}
        func freezeRecording(
            session _: DictationSessionID,
            expectedURL _: URL
        ) async throws -> CapturedRecording {
            let disp = disposition.get() ?? RecordingDisposition()
            let unavailable = Task<URL, Error> { throw AudioCaptureError.writeFailed("memory-only") }
            let partial = partialURL
            let final = finalURL
            let registered = registered
            let proceed = proceed
            return CapturedRecording(
                url: url,
                duration: 2,
                samples: Array(repeating: 0.1, count: 32_000),
                disposition: disp,
                readableTask: unavailable,
                durableTask: unavailable,
                materializeRecovery: {
                    _ = disp.registerForRebuild([partial, final])
                    registered.set(true)
                    await proceed.pass()
                    throw CancellationError()
                }
            )
        }
    }

    /// Delete all must write durable intents for pending rebuild names that do
    /// not exist on disk yet, so a late publish followed by a crash cannot return.
    @MainActor
    func testDeleteAllMarksPendingRegisteredCreationsEvenWhileAbsent() async throws {
        let partialURL = takes.appending(path: "memory-recovery-pending.wav.partial")
        let finalURL = takes.appending(path: "memory-recovery-pending.wav")
        let capture = PendingRebuildCapture(
            url: takes.appending(path: "take-pending-memory.wav"),
            partialURL: partialURL,
            finalURL: finalURL
        )
        let store = RecordingRecoveryStore(directory: recovered)
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in throw CancellationError() },
            transcribeSamples: { _ in ASRResult(text: "Hello.", audioDuration: 2, processingDuration: 0) },
            inserter: FakeInserter(), overlay: FakeOverlay(), sounds: FakeSounds(),
            recordingRecovery: store,
            recordingPreserveDeadline: .seconds(5)
        )
        controller.historyEndsWithApp = { false }
        controller.onTakeFinished = { _, _, _, _, _ in true }

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until("listening") { controller.state == .listening }
        controller.stop()
        try await until("rebuild registered pending names") { capture.registered.get() == true }
        XCTAssertFalse(FileManager.default.fileExists(atPath: partialURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: finalURL.path))

        var cleared: Bool?
        controller.deleteTakesLeftForRecovery { cleared = $0 }
        try await until("sweep finished") { !controller.isDeletingRecovery }
        XCTAssertEqual(cleared, true)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: RecordingDeletionIntent.markerURL(for: partialURL).path),
            "pending partial creation must receive a durable delete intent before Delete all completes"
        )
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: RecordingDeletionIntent.markerURL(for: finalURL).path),
            "pending final publication name must receive a durable delete intent before Delete all completes"
        )

        // Simulate the in-flight writer publishing the final WAV right before a crash.
        let published = try abandonedWAV(finalURL.lastPathComponent, sampleBytes: 64_000)
        let afterCrash = try await RecordingRecoveryStore(directory: recovered).importAbandoned(from: takes)
        XCTAssertTrue(afterCrash.recordings.isEmpty)
        XCTAssertEqual(afterCrash.newlyImportedCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: published.path))

        await capture.proceed.open()
        try await until("take finished") { !controller.hasUnfinishedTakes }
    }

    @MainActor
    func testDeleteAllAfterRestartIncludesRawPartialAndAlreadyMovedAudio() async throws {
        let moved = try abandonedWAV("take-moved.wav", sampleBytes: 32_000)
        let previous = RecordingRecoveryStore(directory: recovered)
        _ = try await previous.preserve(moved)
        let raw = try abandonedWAV("take-waiting.wav", sampleBytes: 32_000)
        let partial = try abandonedWAV("memory-recovery-waiting.wav.partial", sampleBytes: 32_000)
        let live = try abandonedWAV("take-live.wav", sampleBytes: 32_000)
        let lease = try XCTUnwrap(RecordingFileLease.claimExclusiveIfAvailable(at: live))
        defer { lease.release() }

        let fresh = RecordingRecoveryStore(directory: recovered)
        let controller = DictationController(
            capture: FakeCapture(),
            transcribe: { _ in throw CancellationError() },
            inserter: FakeInserter(), overlay: FakeOverlay(), sounds: FakeSounds(), recordingRecovery: fresh
        )
        // All three go in one sweep. The raw ones can be gone while the moved one is
        // still there, and Ramble doesn't end in the middle here.
        var swept: Bool?
        controller.deleteTakesLeftForRecovery { swept = $0 }
        try await until("the sweep") { swept != nil }
        for file in [raw, partial] { XCTAssertFalse(FileManager.default.fileExists(atPath: file.path)) }
        let restarted = RecordingRecoveryStore(directory: recovered)
        let result = try await restarted.importAbandoned(from: takes)
        XCTAssertEqual(result.recordings, [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: live.path))
    }

    /// The pauses between tries grow to two seconds. A take deleted during one
    /// came back when Ramble ended before the next try.
    func testATakeDeletedWhileAnEarlierMarkerWaitsForSpaceIsGoneAtOnce() async throws {
        let first = try abandonedWAV("take-first.wav", sampleBytes: 32_000)
        let second = try abandonedWAV("take-second.wav", sampleBytes: 32_000)
        let blocked = [first, second].map(RecordingDeletionIntent.markerURL)
        for marker in blocked {
            try FileManager.default.createDirectory(at: marker, withIntermediateDirectories: false)
        }
        defer { for marker in blocked { try? FileManager.default.removeItem(at: marker) } }
        let disposer = RecordingFileDisposer()
        disposer.submit(first)
        // Tries come after 100, 300 and 700 milliseconds, then not before 1500.
        try await Task.sleep(for: .milliseconds(900))

        disposer.submit(second)

        let deadline = Date().addingTimeInterval(0.5)
        while Date() < deadline, FileManager.default.fileExists(atPath: second.path) {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.path))
    }

    func testFailedDeleteMarkerDoesNotBringBackEitherTakeAfterRestart() async throws {
        let first = try abandonedWAV("take-first.wav", sampleBytes: 32_000)
        let second = try abandonedWAV("take-second.wav", sampleBytes: 32_000)
        let other = try abandonedWAV("take-unrelated.wav", sampleBytes: 48_000)
        // The marker cannot be written, but unlinking can still free space.
        let blocked = RecordingDeletionIntent.markerURL(for: first)
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: blocked) }
        let disposer = RecordingFileDisposer()
        disposer.submit(first)
        disposer.submit(second)
        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline, [first, second].contains(where: { FileManager.default.fileExists(atPath: $0.path) }) {
            try await Task.sleep(for: .milliseconds(5))
        }

        let fresh = RecordingRecoveryStore(directory: recovered)
        let result = try await fresh.importAbandoned(from: takes)
        XCTAssertEqual(result.recordings.map(TakeFile.seconds), [1.5])
        XCTAssertFalse(FileManager.default.fileExists(atPath: other.path))
    }

    func testExactDeleteIntentPurgesCancelledTakeAndNeverImportsIt() async throws {
        let cancelled = try abandonedWAV("take-cancelled.wav", sampleBytes: 32_000)
        let marker = try RecordingDeletionIntent.persist(for: cancelled)
        let store = RecordingRecoveryStore(directory: recovered)

        let result = try await store.importAbandoned(from: takes)

        XCTAssertTrue(result.recordings.isEmpty)
        XCTAssertEqual(result.newlyImportedCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cancelled.path))
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: marker.path),
            "present-to-absent is proof that this exact creator published and was purged"
        )
    }

    func testBackdatedAbsentIntentNeverExpiresBeforeAnUnboundedLateCreate() async throws {
        let late = takes.appending(path: "take-unbounded-late.wav")
        let marker = try RecordingDeletionIntent.persist(for: late)
        try backdate(marker, by: 24 * 3600)
        let store = RecordingRecoveryStore(directory: recovered)

        _ = try await store.importAbandoned(from: takes)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: marker.path),
            "wall-clock age cannot prove a non-cancellable creator returned"
        )

        _ = try abandonedWAV("take-unbounded-late.wav", sampleBytes: 32_000)
        let result = try await store.importAbandoned(from: takes)
        XCTAssertTrue(result.recordings.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: late.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }

    func testStorageFaultNeverDeletesOrImportsAmbiguousFutureRecording() async throws {
        try RecordingDeletionIntent.persistStorageFault(in: takes)
        let canceledButUnjournaled = try abandonedWAV(
            "take-canceled-before-storage-fault.wav",
            sampleBytes: 32_000
        )
        let futureTechnical = try abandonedWAV(
            "take-technical-after-storage-fault.wav",
            sampleBytes: 32_000
        )
        let canceledBefore = try Data(contentsOf: canceledButUnjournaled)
        let technicalBefore = try Data(contentsOf: futureTechnical)
        let store = RecordingRecoveryStore(directory: recovered)

        let result = try await store.importAbandoned(from: takes)

        XCTAssertTrue(result.storageFaulted)
        XCTAssertTrue(result.recordings.isEmpty)
        XCTAssertEqual(try Data(contentsOf: canceledButUnjournaled), canceledBefore)
        XCTAssertEqual(try Data(contentsOf: futureTechnical), technicalBefore)
        XCTAssertTrue(FileManager.default.fileExists(atPath: canceledButUnjournaled.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: futureTechnical.path))
    }

    func testAbsentAtDeleteThenLateCreateCannotEscapeFreshIntent() async throws {
        let late = takes.appending(path: "take-late-create.wav")
        let marker = RecordingDeletionIntent.markerURL(for: late)
        let disposer = RecordingFileDisposer()

        // Capture registered the path, Escape won, but non-cancellable open
        // has not returned yet. ENOENT must not be mistaken for completion.
        disposer.submit(late)
        let intentDeadline = Date().addingTimeInterval(60)
        while Date() < intentDeadline, disposer.retainedOperationCount != 0 {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))

        _ = try abandonedWAV("take-late-create.wav", sampleBytes: 32_000)
        let store = RecordingRecoveryStore(directory: recovered)
        let result = try await store.importAbandoned(from: takes)

        XCTAssertTrue(result.recordings.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: late.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }

    func testDeleteIntentIsExactAndTechnicalCrashTakeStillImports() async throws {
        let cancelled = try abandonedWAV("take-cancelled.wav", sampleBytes: 32_000)
        let technical = try abandonedWAV("take-technical-crash.wav", sampleBytes: 32_000)
        _ = try RecordingDeletionIntent.persist(for: cancelled)
        let store = RecordingRecoveryStore(directory: recovered)

        let result = try await store.importAbandoned(from: takes)

        XCTAssertEqual(result.newlyImportedCount, 1)
        XCTAssertEqual(result.recordings.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cancelled.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: technical.path))
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(result.recordings.first)).count, 32_044)
    }

    func testAtomicBatchManifestProtectsCrossDirectoryMoveBeforeSidecarsExist() async throws {
        let source = try abandonedWAV("take-moving-cancel.wav", sampleBytes: 32_000)
        try FileManager.default.createDirectory(at: recovered, withIntermediateDirectories: true)
        let destination = recovered.appending(path: "recording-moving-cancel.wav")
        try Data(contentsOf: source).write(to: destination)
        let unrelated = try abandonedWAV("take-technical-unrelated.wav", sampleBytes: 32_000)

        // Crash phase: the one atomic batch manifest is durable, but neither
        // exact per-path sidecar has been written yet.
        let batchMarker = try XCTUnwrap(
            try RecordingDeletionIntent.persistBatch(for: [source, destination])
        )
        XCTAssertEqual(batchMarker.deletingLastPathComponent(), takes)
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: RecordingDeletionIntent.markerURL(for: source).path
            )
        )
        let store = RecordingRecoveryStore(directory: recovered)

        let result = try await store.importAbandoned(from: takes)

        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: unrelated.path))
        XCTAssertEqual(result.newlyImportedCount, 1)
        XCTAssertEqual(result.recordings.count, 1)
    }

    func testCrossDirectoryManifestFiltersDestinationWhenLaunchUnlinkFails() async throws {
        let source = try abandonedWAV("take-moving-locked.wav", sampleBytes: 32_000)
        try FileManager.default.createDirectory(at: recovered, withIntermediateDirectories: true)
        let destination = recovered.appending(path: "recording-moving-locked.wav")
        try Data(contentsOf: source).write(to: destination)
        _ = try RecordingDeletionIntent.persistBatch(for: [source, destination])
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o555],
            ofItemAtPath: recovered.path
        )
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: recovered.path
            )
        }
        let store = RecordingRecoveryStore(directory: recovered)

        let result = try await store.importAbandoned(from: takes)
        let laterListing = try await store.recordings()

        XCTAssertTrue(
            FileManager.default.fileExists(atPath: destination.path),
            "the fixture must prove unlink really failed"
        )
        XCTAssertTrue(result.recordings.isEmpty)
        XCTAssertTrue(laterListing.isEmpty, "public listings must rediscover Takes manifest")
    }

    func testStaleSealedMemoryPartialIsRepairedPromotedAndImported() async throws {
        let partial = try abandonedWAV(
            "memory-recovery-crash.wav.partial",
            sampleBytes: 32_000
        )
        let store = RecordingRecoveryStore(directory: recovered)

        let result = try await store.importAbandoned(from: takes)

        XCTAssertEqual(result.newlyImportedCount, 1)
        XCTAssertEqual(result.recordings.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: takes.path).isEmpty)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(result.recordings.first)).count, 32_044)
    }

    func testTransientPartialSynchronizeFailureRetainsVoiceForNextLaunch() async throws {
        enum InjectedFailure: Error { case synchronize }
        let partial = try abandonedWAV(
            "memory-recovery-sync-transient.wav.partial",
            sampleBytes: 32_000
        )
        let failing = RecordingRecoveryStore(
            directory: recovered,
            wavSynchronizer: { _ in throw InjectedFailure.synchronize },
            partialMover: { source, destination in
                try FileManager.default.moveItem(at: source, to: destination)
            }
        )

        let first = try await failing.importAbandoned(from: takes)

        XCTAssertTrue(first.recordings.isEmpty)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: partial.path),
            "a transient fsync error is not proof of corruption"
        )

        try backdate(partial)
        let nextLaunch = RecordingRecoveryStore(directory: recovered)
        let recoveredResult = try await nextLaunch.importAbandoned(from: takes)
        XCTAssertEqual(recoveredResult.newlyImportedCount, 1)
        XCTAssertEqual(recoveredResult.recordings.count, 1)
    }

    func testTransientPartialRenameFailureBeforeEffectRetainsVoiceForNextLaunch() async throws {
        enum InjectedFailure: Error { case rename }
        let partial = try abandonedWAV(
            "memory-recovery-rename-before.wav.partial",
            sampleBytes: 32_000
        )
        let failing = RecordingRecoveryStore(
            directory: recovered,
            wavSynchronizer: { try $0.synchronize() },
            partialMover: { _, _ in throw InjectedFailure.rename }
        )

        let first = try await failing.importAbandoned(from: takes)

        XCTAssertTrue(first.recordings.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: partial.path))

        try backdate(partial)
        let nextLaunch = RecordingRecoveryStore(directory: recovered)
        let recoveredResult = try await nextLaunch.importAbandoned(from: takes)
        XCTAssertEqual(recoveredResult.newlyImportedCount, 1)
        XCTAssertEqual(recoveredResult.recordings.count, 1)
    }

    func testRenameErrorAfterAtomicSideEffectReconcilesPublishedFinal() async throws {
        enum InjectedFailure: Error { case afterRename }
        let partial = try abandonedWAV(
            "memory-recovery-rename-after.wav.partial",
            sampleBytes: 32_000
        )
        let final = partial.deletingPathExtension()
        let failing = RecordingRecoveryStore(
            directory: recovered,
            wavSynchronizer: { try $0.synchronize() },
            partialMover: { source, destination in
                try FileManager.default.moveItem(at: source, to: destination)
                throw InjectedFailure.afterRename
            }
        )

        let result = try await failing.importAbandoned(from: takes)

        XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path))
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: final.path),
            "the reconciled final should continue through normal preservation"
        )
        XCTAssertEqual(result.newlyImportedCount, 1)
        XCTAssertEqual(result.recordings.count, 1)
    }

    func testCorruptExistingFinalNeverDisplacesKnownValidPartial() async throws {
        let partial = try abandonedWAV(
            "memory-recovery-final-collision.wav.partial",
            sampleBytes: 32_000
        )
        let final = partial.deletingPathExtension()
        try Data("corrupt".utf8).write(to: final)
        try backdate(final)
        let store = RecordingRecoveryStore(directory: recovered)

        let result = try await store.importAbandoned(from: takes)

        XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: final.path))
        XCTAssertEqual(result.newlyImportedCount, 1)
        XCTAssertEqual(result.recordings.count, 1)
    }

    func testFreshMemoryPartialMayBelongToAnotherInstanceAndIsUntouched() async throws {
        let partial = try abandonedWAV(
            "memory-recovery-live.wav.partial",
            sampleBytes: 32_000
        )
        try FileManager.default.setAttributes(
            [.modificationDate: Date()],
            ofItemAtPath: partial.path
        )
        let before = try Data(contentsOf: partial)
        let store = RecordingRecoveryStore(directory: recovered)

        let result = try await store.importAbandoned(from: takes)

        XCTAssertTrue(result.recordings.isEmpty)
        XCTAssertEqual(try Data(contentsOf: partial), before)
    }

    func testStaleTooShortAndMalformedMemoryPartialsArePurged() async throws {
        let short = try abandonedWAV(
            "memory-recovery-short.wav.partial",
            sampleBytes: 3_200
        )
        let malformed = try take("memory-recovery-malformed.wav.partial", bytes: 128)
        let store = RecordingRecoveryStore(directory: recovered)

        let result = try await store.importAbandoned(from: takes)

        XCTAssertTrue(result.recordings.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: short.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: malformed.path))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: takes.path).isEmpty)
    }

    func testDeleteIntentForEitherMemoryPublicationNameWinsOverPartialRepair() async throws {
        let partial = try abandonedWAV(
            "memory-recovery-private.wav.partial",
            sampleBytes: 32_000
        )
        let final = partial.deletingPathExtension()
        _ = try RecordingDeletionIntent.persist(for: final)
        let store = RecordingRecoveryStore(directory: recovered)

        let result = try await store.importAbandoned(from: takes)

        XCTAssertTrue(result.recordings.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: final.path))
    }

    func testImportAbandonedKeepsCrashRecordingForRetry() async throws {
        _ = try abandonedWAV("crash.wav", sampleBytes: 32_000)
        let store = RecordingRecoveryStore(directory: recovered)

        let result = try await store.importAbandoned(from: takes)
        let recordings = result.recordings

        XCTAssertEqual(recordings.count, 1)
        XCTAssertEqual(result.discardedCorruptCount, 0)
        XCTAssertEqual(result.newlyImportedCount, 1)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: takes.path).isEmpty)
        let data = try Data(contentsOf: XCTUnwrap(recordings.first))
        let riffSize = data[4..<8].withUnsafeBytes { UInt32(littleEndian: $0.load(as: UInt32.self)) }
        let payloadSize = data[40..<44].withUnsafeBytes { UInt32(littleEndian: $0.load(as: UInt32.self)) }
        XCTAssertEqual(riffSize, 36 + 32_000)
        XCTAssertEqual(payloadSize, 32_000)
    }

    func testCorruptFragmentDoesNotBlockValidCrashRecording() async throws {
        let corrupt = try take("corrupt.wav", bytes: 10)
        _ = try abandonedWAV("valid.wav", sampleBytes: 32_000)
        let store = RecordingRecoveryStore(directory: recovered)

        let result = try await store.importAbandoned(from: takes)

        XCTAssertEqual(result.recordings.count, 1)
        XCTAssertEqual(result.discardedCorruptCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: corrupt.path))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: takes.path).isEmpty)
    }

    /// A too-short fragment is not "a recording after a failure" — it is an
    /// accidental key press that outlived a kill. The main dictation path
    /// deletes such takes silently; the import must behave the same. Otherwise
    /// the next launch shows "a recording is waiting" whose retry forever
    /// hits an empty result — an error out of thin air.
    func testImportDeletesTooShortFragmentSilently() async throws {
        _ = try abandonedWAV("blip.wav", sampleBytes: 3200) // 0.1 s — below the minimum
        _ = try abandonedWAV("empty.wav", sampleBytes: 0) // header without a single frame
        let store = RecordingRecoveryStore(directory: recovered)

        let result = try await store.importAbandoned(from: takes)

        XCTAssertTrue(result.recordings.isEmpty)
        XCTAssertEqual(result.newlyImportedCount, 0)
        XCTAssertEqual(
            result.discardedCorruptCount, 0,
            "A fragment is not corruption: no reason to scare with a damage message"
        )
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: takes.path).isEmpty)
        let saved = (try? FileManager.default.contentsOfDirectory(atPath: recovered.path)) ?? []
        XCTAssertTrue(saved.filter { $0.hasSuffix(".wav") }.isEmpty)
    }

    /// Exactly at the minimum — already recognizable, keep it.
    func testRawTakeEndingInHalfASampleKeepsTheCompleteSeconds() async throws {
        _ = try abandonedWAV("take-short-write.wav", sampleBytes: 64_001)
        let result = try await RecordingRecoveryStore(directory: recovered).importAbandoned(from: takes)
        XCTAssertEqual(result.recordings.map(TakeFile.seconds), [2])
        XCTAssertEqual(result.discardedCorruptCount, 0)
    }

    func testImportKeepsFragmentAtMinimumDuration() async throws {
        let minimumBytes = Int(DictationDurationPolicy.minimum * 32_000)
        _ = try abandonedWAV("edge.wav", sampleBytes: minimumBytes)
        let store = RecordingRecoveryStore(directory: recovered)

        let result = try await store.importAbandoned(from: takes)

        XCTAssertEqual(result.recordings.count, 1)
        XCTAssertEqual(result.newlyImportedCount, 1)
    }

    /// A leftover from last week is not an event of this launch.
    ///
    /// The app used to announce "a recording was found after an interruption"
    /// on every start, even when the failure was a week old and nothing new
    /// happened: the person saw an error where there was none. The count of
    /// new imports lets the app tell "just rescued" from "old leftover".
    func testLeftoverFromPreviousLaunchIsNotCountedAsNew() async throws {
        let store = RecordingRecoveryStore(directory: recovered)
        _ = try await store.preserve(try take("old.wav", bytes: 64_000))

        let result = try await store.importAbandoned(from: takes)

        XCTAssertEqual(result.recordings.count, 1)
        XCTAssertEqual(result.newlyImportedCount, 0)
        XCTAssertEqual(result.discardedCorruptCount, 0)
    }

    func testLimitsCountAndBytesOldestFirst() async throws {
        let store = RecordingRecoveryStore(
            directory: recovered,
            maximumCount: 2,
            maximumBytes: 12
        )
        for index in 0..<3 {
            let source = try take("\(index).wav", bytes: 6)
            _ = try await store.preserve(source)
            try await Task.sleep(for: .milliseconds(10))
        }

        let recordings = try await store.recordings()

        XCTAssertEqual(recordings.count, 2)
        let total = try recordings.reduce(0) {
            $0 + (try $1.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        }
        XCTAssertLessThanOrEqual(total, 12)
    }

    func testDeletesEntriesOlderThanSevenDays() async throws {
        let store = RecordingRecoveryStore(directory: recovered)
        let old = try take("old.wav")
        _ = try await store.preserve(old)
        let before = try await store.recordings()
        let saved = try XCTUnwrap(before.first)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-8 * 24 * 3600)],
            ofItemAtPath: saved.path
        )

        _ = try await store.preserve(try take("new.wav"))

        XCTAssertFalse(FileManager.default.fileExists(atPath: saved.path))
        let remaining = try await store.recordings()
        XCTAssertEqual(remaining.count, 1)
    }

    /// Launch enforces retention even when nothing new is preserved.
    ///
    /// Preserving prunes too, but a quiet machine may not preserve anything
    /// for weeks — the import pass at launch is what keeps the retention
    /// promise ("kept for a few days") true.
    func testImportPrunesExpiredRecordingsWithoutNewPreserves() async throws {
        let store = RecordingRecoveryStore(directory: recovered)
        _ = try await store.preserve(try take("old.wav"))
        let before = try await store.recordings()
        let saved = try XCTUnwrap(before.first)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-8 * 24 * 3600)],
            ofItemAtPath: saved.path
        )

        let result = try await store.importAbandoned(from: takes)

        XCTAssertEqual(result.newlyImportedCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: saved.path))
        let remaining = try await store.recordings()
        XCTAssertTrue(remaining.isEmpty, "an expired recording must not outlive launch")
    }

    /// Who keeps their dictations keeps the unfinished ones too: neither age
    /// nor number nor size deletes one, whether something new comes or not.
    func testNothingExpiresWhileItMayNotForget() async throws {
        let store = RecordingRecoveryStore(
            directory: recovered, maximumCount: 1, maximumAge: 0.02, maximumBytes: 1,
            mayForget: { false }, maintenanceRetryDelay: 0.01, idleScanInterval: 0.02
        )
        for index in 0..<3 {
            _ = try await store.preserve(try take("take-\(index).wav"))
        }
        for saved in try await store.recordings() {
            try FileManager.default.setAttributes(
                [.modificationDate: Date().addingTimeInterval(-400 * 24 * 3600)], ofItemAtPath: saved.path
            )
        }

        _ = try await store.importAbandoned(from: takes)
        try await Task.sleep(for: .milliseconds(150))

        let kept = try await store.recordings()
        XCTAssertEqual(kept.count, 3)
    }

    /// It is asked each time, because the setting can change while Ramble runs.
    func testItForgetsAgainOnceItMay() async throws {
        let mayForget = UncheckedBox(false)
        let store = RecordingRecoveryStore(
            directory: recovered, maximumCount: 1, mayForget: { mayForget.value }
        )
        for index in 0..<3 {
            _ = try await store.preserve(try take("take-\(index).wav"))
        }
        let before = try await store.recordings()
        XCTAssertEqual(before.count, 3)

        mayForget.value = true
        _ = try await store.importAbandoned(from: takes)

        let after = try await store.recordings()
        XCTAssertEqual(after.count, 1)
    }

    func testRetentionExpiresWhileAppStaysOpenAndQuiet() async throws {
        let store = RecordingRecoveryStore(
            directory: recovered,
            maximumAge: 0.08,
            maintenanceRetryDelay: 0.01,
            idleScanInterval: 0.02
        )
        _ = try await store.importAbandoned(from: takes)
        let source = takes.appending(path: "fresh-retention.wav")
        try Data(repeating: 7, count: 64).write(to: source)
        let preserved = try await store.preserve(source)
        let saved = try XCTUnwrap(preserved)
        XCTAssertTrue(FileManager.default.fileExists(atPath: saved.path))

        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline, FileManager.default.fileExists(atPath: saved.path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: saved.path),
            "retention maintenance must not require another preserve or relaunch"
        )
    }
}
