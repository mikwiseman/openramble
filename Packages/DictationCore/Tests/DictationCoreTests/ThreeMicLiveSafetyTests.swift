import DictationCore
import Foundation
import XCTest

final class ThreeMicLiveSafetyTests: XCTestCase {
    // MARK: - Deterministic Live Session Double

    private final class DelayLiveSession: ThreeMicLiveSession, @unchecked Sendable {
        let sampleRate = 16_000
        let channels = 3
        let latencySamples16k = ThreeMicSettings.liveLatencySamples16k

        private let lock = NSLock()
        private var all: [Float] = []
        private var emitted = 0
        private var _rows: [Float] = []
        private var _marks: Int = 0
        private var _flushes = 0
        private var _failFlush = false
        private var _failBlock = false

        var rows: [Float] { lock.withLock { _rows } }
        var markCount: Int { lock.withLock { _marks } }
        var flushes: Int { lock.withLock { _flushes } }
        var failFlush: Bool {
            get { lock.withLock { _failFlush } }
            set { lock.withLock { _failFlush = newValue } }
        }
        var failBlock: Bool {
            get { lock.withLock { _failBlock } }
            set { lock.withLock { _failBlock = newValue } }
        }

        func processInterleaved(_ samples: UnsafeBufferPointer<Float>, frames: Int) -> [Float]? {
            guard frames >= 0, samples.count >= frames * channels else { return nil }
            var planar = Array(repeating: [Float](repeating: 0, count: frames), count: channels)
            for c in 0..<channels {
                for i in 0..<frames { planar[c][i] = samples[i * channels + c] }
            }
            return processPlanar(planar)
        }

        func processPlanar(_ planar: [[Float]]) -> [Float]? {
            lock.withLock {
                if _failBlock { return nil }
                all.append(contentsOf: planar[1])
                let end = max(0, (all.count / 512) * 512 - latencySamples16k)
                defer { emitted = end }
                return Array(all[emitted..<end])
            }
        }

        func flush() -> [Float]? {
            lock.withLock {
                _flushes += 1
                if _failFlush { return nil }
                let tail = Array(all.dropFirst(emitted))
                emitted = all.count
                return tail
            }
        }

        func stats() -> ThreeMicLiveStats {
            ThreeMicLiveStats(activeChannelsMask: 7, refChannel: 0)
        }

        @discardableResult
        func pushMark(startSample16k _: Int64, endSample16k _: Int64, ownerProbability _: Float) -> Bool {
            lock.withLock { _marks += 1 }
            return true
        }

        @discardableResult
        func pushFDDT(firstStep _: Int, fddt: [Float]) -> Bool {
            lock.withLock { _rows.append(contentsOf: fddt) }
            return true
        }
    }

    // MARK: - In-Memory + Disk Model Harness Sharing Production ThreeMicTakeSeal

    private final class TakeRig: @unchecked Sendable {
        let takeID = DictationSessionID()
        let seal = ThreeMicTakeSeal()
        let session = DelayLiveSession()
        let router: ThreeMicLiveMarkRouter

        private let lock = NSLock()
        private var stream: ThreeMicLiveStream
        private var pauseLedger = CapturePauseLedger(seamSamples: 6_400)
        private var fallbackSeam = ThreeMicLiveStream.FallbackSeam()
        private var admissionOpen = true
        private var discarded = false
        private var memoryOnly: Bool
        private var memoryCap: Int
        private var memorySamples: [Float] = []
        private var diskSamples: [Float] = []
        private var liveAudioSamples: [Float] = []
        private var hardLimitHit = false
        private var memoryLimitNotified = false
        private var _events: [String] = []
        private var _replacementOpened = false

        init(
            router: ThreeMicLiveMarkRouter = ThreeMicLiveMarkRouter(),
            memoryCap: Int = 4_800_000,
            memoryOnly: Bool = false
        ) {
            self.router = router
            self.memoryCap = memoryCap
            self.memoryOnly = memoryOnly
            self.stream = ThreeMicLiveStream(session: session, takeID: takeID)
            let id = takeID
            router.register(take: id) { [weak self] firstStep, fddt in
                self?.acceptMarks(for: id, firstStep: firstStep, fddt: fddt)
            }
        }

        var memory: [Float] { lock.withLock { memorySamples } }
        var disk: [Float] { lock.withLock { diskSamples } }
        var liveAudio: [Float] { lock.withLock { liveAudioSamples } }
        var events: [String] { lock.withLock { _events } }
        var isAdmissionOpen: Bool { lock.withLock { admissionOpen } }
        var didHitHardLimit: Bool { lock.withLock { hardLimitHit } }
        var didNotifyMemoryLimit: Bool { lock.withLock { memoryLimitNotified } }
        var replacementOpened: Bool { lock.withLock { _replacementOpened } }
        var committedSampleCount: Int { lock.withLock { pauseLedger.committedSampleCount } }
        var currentPauseStamp: CapturePauseStamp { lock.withLock { pauseLedger.currentStamp } }

        func setPaused(_ paused: Bool) {
            _ = lock.withLock { pauseLedger.setPaused(paused) }
        }

        private func acceptMarks(for take: DictationSessionID, firstStep: Int, fddt: [Float]) {
            lock.withLock {
                _ = stream.pushExternalFDDT(for: take, firstStep: firstStep, fddt: fddt)
            }
        }

        func deliverThreeMic(_ count: Int, value: Float, deadCh0: Bool = false, stamp: CapturePauseStamp? = nil) {
            let raw = value / ThreeMicSettings.rawGain
            let v = [Float](repeating: raw, count: count)
            let zero = [Float](repeating: 0, count: count)
            var planar = [deadCh0 ? zero : v, v, v]
            lock.withLock {
                guard admissionOpen, !discarded else { return }
                if let silenceCount = pauseLedger.silence(upTo: count, at: stamp) {
                    guard silenceCount > 0 else { return }
                    let s = [Float](repeating: 0, count: silenceCount)
                    planar = [s, s, s]
                }
                let before = stream.inputSamples16k
                let result = stream.processPlanar(planar, sampleRate: 16_000)
                pauseLedger.commit(stream.inputSamples16k - before)
                if case let .samples(joined) = result, !joined.isEmpty {
                    appendLocked(joined, applyFallbackSeam: true, toLiveAudio: true)
                }
            }
        }

        func deliverReplacementOneMic(_ count: Int, value: Float, stamp: CapturePauseStamp? = nil) {
            let raw = [Float](repeating: value, count: count)
            lock.withLock {
                guard admissionOpen, !discarded else { return }
                let admitted = pauseLedger.admit(raw, at: stamp)
                guard !admitted.isEmpty else { return }
                appendLocked(admitted, applyFallbackSeam: true, toLiveAudio: true)
            }
        }

        /// Simulates the reopen queue: drain old input -> claim seal -> flush -> append -> open replacement.
        func runReplacement(
            drainOldInput: () -> Void = {},
            afterClaimBeforeAppend: () -> Void = {}
        ) {
            drainOldInput()
            record("drain")
            switch seal.claimForDeviceFallback() {
            case .takeClosed:
                record("reopen-skipped-closed")
                return
            case .execute:
                afterClaimBeforeAppend()
                let hitLimit = flushAndAppend(forDeviceFallback: true, allowRecoveryAppend: true)
                seal.finishFlush()
                if hitLimit { return }
            case .alreadyDone:
                break
            }
            guard !seal.isTakeClosed else {
                record("reopen-no-new-input")
                return
            }
            lock.withLock { _replacementOpened = true }
            record("replacement-opened")
        }

        /// Simulates `freezeActiveRecording`: mark closing -> drain -> claimOrWait -> flush -> append -> close.
        func runRelease(
            drainActiveOrDetaching: () async -> Void = {},
            afterClaimBeforeAppend: (() async -> Void)? = nil
        ) async {
            seal.markTakeClosing()
            await drainActiveOrDetaching()
            let claim = await seal.claimOrWaitForFlush(reason: .takeEnd)
            if claim == .execute {
                if let afterClaimBeforeAppend { await afterClaimBeforeAppend() }
                _ = flushAndAppend(forDeviceFallback: false, allowRecoveryAppend: false)
                seal.finishFlush()
            }
            lock.withLock { admissionOpen = false }
            record("close")
        }

        /// Simulates `containRecording` / technical keep recovery.
        func runTechnicalKeep() async {
            seal.markTakeClosing()
            lock.withLock { admissionOpen = false }
            let claim = await seal.claimOrWaitForFlush(reason: .technicalRecovery)
            if claim == .execute {
                _ = flushAndAppend(forDeviceFallback: false, allowRecoveryAppend: true)
                seal.finishFlush()
            }
            record("snapshot")
        }

        /// Simulates Escape / destructive abort.
        func runAbort() {
            lock.withLock {
                admissionOpen = false
                discarded = true
                memorySamples.removeAll()
                diskSamples.removeAll()
            }
            if seal.abort() {
                router.unregister(take: takeID)
                lock.withLock { stream.close() }
            }
            record("abort")
        }

        private func flushAndAppend(forDeviceFallback: Bool, allowRecoveryAppend: Bool) -> Bool {
            router.unregister(take: takeID)
            let tail: [Float] = lock.withLock {
                guard !discarded else {
                    stream.close()
                    return []
                }
                let flushed = forDeviceFallback ? stream.flushForDeviceFallback() : stream.flushForTakeEnd()
                if forDeviceFallback {
                    fallbackSeam.arm(lastSample: flushed.last ?? stream.lastEmittedSample)
                }
                return flushed
            }
            record("flush")
            guard !tail.isEmpty else { return false }
            return lock.withLock {
                guard !discarded else { return false }
                guard admissionOpen || allowRecoveryAppend else { return false }
                let hit = appendLocked(tail, applyFallbackSeam: false, toLiveAudio: admissionOpen)
                _events.append("append")
                return hit
            }
        }

        @discardableResult
        private func appendLocked(
            _ incoming: [Float],
            applyFallbackSeam: Bool,
            toLiveAudio: Bool
        ) -> Bool {
            var samples = incoming
            if applyFallbackSeam {
                fallbackSeam.smooth(&samples)
            }
            let remaining = max(0, memoryCap - memorySamples.count)
            if memoryOnly && samples.count > remaining {
                let committed = remaining > 0 ? Array(samples.prefix(remaining)) : []
                memorySamples.append(contentsOf: committed)
                diskSamples.append(contentsOf: committed)
                if toLiveAudio { liveAudioSamples.append(contentsOf: committed) }
                admissionOpen = false
                hardLimitHit = true
                memoryLimitNotified = true
                return true
            }
            memorySamples.append(contentsOf: samples)
            diskSamples.append(contentsOf: samples)
            if toLiveAudio { liveAudioSamples.append(contentsOf: samples) }
            return false
        }

        private func record(_ event: String) {
            lock.withLock { _events.append(event) }
        }
    }

    // MARK: - 1. Forced interleavings: replacement vs release (both orders, disk & memory)

    func testReplacementFirstPreemptedBetweenClaimAndAppendWaitsBeforeClosingPCM() async {
        let rig = TakeRig()
        rig.deliverThreeMic(6_400, value: 0.2)
        XCTAssertEqual(rig.memory.count, 4_608, "1,792 samples still inside joiner before flush")

        let claimed = AsyncStream<Void>.makeStream()
        let resumeAppend = DispatchSemaphore(value: 0)
        let reopenDone = AsyncStream<Void>.makeStream()

        DispatchQueue.global(qos: .userInitiated).async {
            rig.runReplacement(afterClaimBeforeAppend: {
                claimed.continuation.yield(())
                claimed.continuation.finish()
                _ = resumeAppend.wait(timeout: .now() + .seconds(5))
            })
            reopenDone.continuation.yield(())
            reopenDone.continuation.finish()
        }

        // Wait until replacement has claimed the flush and is paused BEFORE append.
        for await _ in claimed.stream {}

        // Key is released right between claim and append!
        let releaseTask = Task {
            await rig.runRelease()
        }
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(rig.isAdmissionOpen, "release must NOT close PCM while replacement flush+append is in flight")
        XCTAssertTrue(rig.seal.isTakeClosed)

        // Now allow replacement to finish flush + append.
        resumeAppend.signal()
        await releaseTask.value
        for await _ in reopenDone.stream {}

        XCTAssertFalse(rig.isAdmissionOpen)
        XCTAssertFalse(rig.replacementOpened, "replacement must not open a new input after take closed")
        XCTAssertEqual(rig.session.flushes, 1)
        XCTAssertEqual(rig.memory.count, 6_400)
        XCTAssertEqual(rig.disk.count, 6_400)
        XCTAssertEqual(rig.memory, rig.disk)
        let appendIdx = rig.events.firstIndex(of: "append")
        let closeIdx = rig.events.firstIndex(of: "close")
        XCTAssertNotNil(appendIdx)
        XCTAssertNotNil(closeIdx)
        XCTAssertLessThan(appendIdx ?? .max, closeIdx ?? 0, "append must strictly precede close")
    }

    func testReleaseDuringOldRingDrainDrainsThenFlushesOnceBeforeClosing() async {
        let rig = TakeRig()
        rig.deliverThreeMic(6_400, value: 0.1)

        let stopEntered = AsyncStream<Void>.makeStream()
        let sealPermit = DispatchSemaphore(value: 0)
        let ringDrained = AsyncStream<Void>.makeStream()
        let reopenDone = AsyncStream<Void>.makeStream()

        DispatchQueue.global(qos: .userInitiated).async {
            rig.runReplacement(drainOldInput: {
                stopEntered.continuation.yield(())
                stopEntered.continuation.finish()
                _ = sealPermit.wait(timeout: .now() + .seconds(5))
                // Final cycle sitting in the old HAL ring arrives during drain.
                rig.deliverThreeMic(512, value: 0.3)
                ringDrained.continuation.finish()
            })
            reopenDone.continuation.yield(())
            reopenDone.continuation.finish()
        }

        for await _ in stopEntered.stream {}

        // Release arrives while old ring is still draining!
        await rig.runRelease(drainActiveOrDetaching: {
            sealPermit.signal()
            for await _ in ringDrained.stream {}
        })
        for await _ in reopenDone.stream {}

        XCTAssertFalse(rig.replacementOpened)
        XCTAssertEqual(rig.session.flushes, 1)
        XCTAssertEqual(rig.memory.count, 6_912)
        XCTAssertEqual(rig.disk.count, 6_912)
        XCTAssertEqual(rig.memory, rig.disk)
        XCTAssertEqual(rig.memory.last ?? 0, 0.3, accuracy: 0.001)
    }

    func testReleaseFirstPreemptedBetweenClaimAndAppendBlocksReplacement() async {
        let rig = TakeRig()
        rig.deliverThreeMic(6_400, value: 0.2)

        let releaseClaimed = AsyncStream<Void>.makeStream()
        let resumeRelease = AsyncStream<Void>.makeStream()

        let releaseTask = Task {
            await rig.runRelease(afterClaimBeforeAppend: {
                releaseClaimed.continuation.yield(())
                releaseClaimed.continuation.finish()
                for await _ in resumeRelease.stream {}
            })
        }

        for await _ in releaseClaimed.stream {}

        // Replacement arrives after release claimed flush, before release appends.
        rig.runReplacement()
        XCTAssertFalse(rig.replacementOpened)
        XCTAssertEqual(rig.session.flushes, 0, "replacement must not touch joiner owned by release")

        resumeRelease.continuation.finish()
        await releaseTask.value

        XCTAssertEqual(rig.session.flushes, 1)
        XCTAssertEqual(rig.memory.count, 6_400)
        XCTAssertEqual(rig.disk.count, 6_400)
        XCTAssertEqual(rig.memory, rig.disk)
    }

    func testSwapCompletesBeforeReleaseFlushesOnlyOnceAndKeepsReplacementAudio() async {
        let rig = TakeRig()
        rig.deliverThreeMic(6_400, value: 0.2)
        rig.runReplacement()
        XCTAssertTrue(rig.replacementOpened)
        XCTAssertEqual(rig.session.flushes, 1)
        XCTAssertEqual(rig.memory.count, 6_400)

        rig.deliverReplacementOneMic(640, value: -0.4)
        await rig.runRelease()

        XCTAssertEqual(rig.session.flushes, 1, "release must not flush a second time")
        XCTAssertEqual(rig.memory.count, 7_040)
        XCTAssertEqual(rig.disk.count, 7_040)
        XCTAssertEqual(rig.memory, rig.disk)
        XCTAssertLessThan(abs(rig.memory[6_400] - rig.memory[6_399]), 0.05, "click-free seam")
        XCTAssertEqual(rig.memory.last ?? 0, -0.4, accuracy: 0.001)
    }

    func testMemoryCapDuringReplacementFlushMatchesDiskLiveAudioAndNotifiesController() {
        let rig = TakeRig(memoryCap: 5_000, memoryOnly: true)
        rig.deliverThreeMic(6_400, value: 0.2)
        rig.runReplacement()

        XCTAssertTrue(rig.didHitHardLimit)
        XCTAssertTrue(rig.didNotifyMemoryLimit)
        XCTAssertFalse(rig.replacementOpened, "must not open a new mic after memory cap")
        XCTAssertEqual(rig.memory.count, 5_000)
        XCTAssertEqual(rig.disk.count, 5_000)
        XCTAssertEqual(rig.liveAudio.count, 5_000)
        XCTAssertEqual(rig.session.flushes, 1)
    }

    // MARK: - 2. Technical keep / containment recovery preserves pending joiner audio

    func testTechnicalKeepPreservesPendingAudioAcrossEveryHopRemainder() async {
        for n in [320, 1_536, 1_600, 2_047, 5_600, 6_399, 6_400, 16_383] {
            let rig = TakeRig()
            rig.deliverThreeMic(n, value: 0.2)
            await rig.runTechnicalKeep()

            XCTAssertEqual(rig.session.flushes, 1, "n=\(n)")
            XCTAssertEqual(rig.memory.count, n, "memory missing tail for n=\(n)")
            XCTAssertEqual(rig.disk.count, n, "disk missing tail for n=\(n)")
            XCTAssertEqual(rig.memory, rig.disk, "memory/disk mismatch for n=\(n)")
        }
    }

    func testTechnicalKeepRacingWithReplacementFlushPreservesAllSamplesWithSingleFlush() async {
        let rig = TakeRig()
        rig.deliverThreeMic(6_400, value: 0.2)

        let claimed = AsyncStream<Void>.makeStream()
        let resumeAppend = DispatchSemaphore(value: 0)
        let reopenDone = AsyncStream<Void>.makeStream()

        DispatchQueue.global(qos: .userInitiated).async {
            rig.runReplacement(afterClaimBeforeAppend: {
                claimed.continuation.yield(())
                claimed.continuation.finish()
                _ = resumeAppend.wait(timeout: .now() + .seconds(5))
            })
            reopenDone.continuation.yield(())
            reopenDone.continuation.finish()
        }

        for await _ in claimed.stream {}
        let keepTask = Task { await rig.runTechnicalKeep() }
        try? await Task.sleep(for: .milliseconds(25))

        resumeAppend.signal()
        await keepTask.value
        for await _ in reopenDone.stream {}

        XCTAssertEqual(rig.session.flushes, 1)
        XCTAssertEqual(rig.memory.count, 6_400)
        XCTAssertEqual(rig.disk.count, 6_400)
        XCTAssertFalse(rig.replacementOpened)
    }

    func testAbortDiscardsImmediatelyWithoutFlushingOrLeaking() {
        let router = ThreeMicLiveMarkRouter()
        let rig = TakeRig(router: router)
        rig.deliverThreeMic(6_400, value: 0.2)
        rig.runAbort()

        XCTAssertEqual(rig.session.flushes, 0)
        XCTAssertTrue(rig.memory.isEmpty)
        XCTAssertTrue(rig.disk.isEmpty)
        XCTAssertNil(router.currentTake)
    }

    // MARK: - 3. Take-scoped Voice Lock marks (delivery, use, cleanup, cancellation)

    func testOldLookupReturningAfterNewRegistrationIsDropped() async {
        let router = ThreeMicLiveMarkRouter()
        let first = TakeRig(router: router)
        let firstID = first.takeID
        let oldRows = [Float](repeating: 0.9, count: 50 * 4)
        let lateCompletion = { router.deliver(for: firstID, firstStep: 0, fddt: oldRows) }

        await first.runRelease()
        let second = TakeRig(router: router)

        XCTAssertFalse(lateCompletion(), "late marks for take A must be dropped after take B registers")
        XCTAssertEqual(second.session.rows.count, 0)

        let ownRows = [Float](repeating: 0.1, count: 50 * 4)
        XCTAssertTrue(router.deliver(for: second.takeID, firstStep: 0, fddt: ownRows))
        XCTAssertEqual(second.session.rows.first, 0.1)
        await second.runRelease()
    }

    func testLateCleanupCannotUnregisterNewerTakeAndOlderTakeCannotOverwriteNewer() {
        let router = ThreeMicLiveMarkRouter()
        let takeA = DictationSessionID()
        let takeB = DictationSessionID()
        let receivedB = UncheckedBox<[Float]>([])

        XCTAssertTrue(router.register(take: takeA) { _, _ in XCTFail("take A should not receive B's marks") })
        XCTAssertTrue(router.register(take: takeB) { _, fddt in receivedB.value.append(contentsOf: fddt) })

        // Late cleanup of A must NOT unregister B.
        router.unregister(take: takeA)
        XCTAssertEqual(router.currentTake, takeB)
        XCTAssertTrue(router.deliver(for: takeB, firstStep: 0, fddt: [0.5, 0.5, 1, 1]))
        XCTAssertEqual(receivedB.value.count, 4)

        // Late registration of older take A must be refused.
        XCTAssertFalse(router.register(take: takeA) { _, _ in })
        XCTAssertEqual(router.currentTake, takeB)

        // Already-unregistered take cannot re-register.
        let takeC = DictationSessionID()
        router.unregister(take: takeC)
        XCTAssertFalse(router.register(take: takeC) { _, _ in })
    }

    func testThreeMicLiveStreamDropsForeignTakeMarks() {
        let session = DelayLiveSession()
        let takeA = DictationSessionID()
        let takeB = DictationSessionID()
        var stream = ThreeMicLiveStream(session: session, takeID: takeB)

        XCTAssertFalse(stream.pushExternalFDDT(for: takeA, firstStep: 0, fddt: [0.9, 0.9, 1, 1]))
        XCTAssertFalse(stream.pushMark(for: takeA, startSample16k: 0, endSample16k: 1_280, ownerProbability: 0.9))
        XCTAssertEqual(session.rows.count, 0)
        XCTAssertEqual(session.markCount, 0)

        XCTAssertTrue(stream.pushExternalFDDT(for: takeB, firstStep: 0, fddt: [0.2, 0.2, 1, 1]))
        XCTAssertTrue(stream.pushMark(for: takeB, startSample16k: 0, endSample16k: 1_280, ownerProbability: 0.8))
        XCTAssertEqual(session.rows, [0.2, 0.2, 1, 1])
        XCTAssertEqual(session.markCount, 1)
    }

    func testCancelledLiveLookReturningAfterRestartDropsMarks() async {
        let router = ThreeMicLiveMarkRouter()
        let takeA = TakeRig(router: router)
        let gate = AsyncStream<Void>.makeStream()
        let holder = UncheckedBox<CheckedContinuation<[Float], Never>?>(nil)

        let job = Task.detached {
            let rows = await withCheckedContinuation { (continuation: CheckedContinuation<[Float], Never>) in
                holder.value = continuation
                gate.continuation.yield(())
                gate.continuation.finish()
            }
            // Mirrors fixed VoiceCleanerSession.runLiveMarkCheck: guard cancellation
            // BEFORE delivering, and bind delivery to takeA.takeID.
            guard !Task.isCancelled else { return }
            _ = router.deliver(for: takeA.takeID, firstStep: 0, fddt: rows)
        }

        for await _ in gate.stream {}
        await takeA.runRelease()
        job.cancel()
        let takeB = TakeRig(router: router)

        holder.value?.resume(returning: [Float](repeating: 0.9, count: 50 * 4))
        holder.value = nil
        await job.value

        XCTAssertEqual(takeB.session.rows.count, 0)
        await takeB.runRelease()
    }

    @MainActor
    func testDictationControllerPassesDistinctSessionIDToVoiceCleanerSource() async throws {
        final class FakeTake: VoiceCleanerTakeRunning, @unchecked Sendable {
            var isOwnerValid: Bool { true }
            var touchedRecognizer: Bool { false }
            let cancelled = UncheckedBox(false)
            func hear(_: [Float]) {}
            func finish(plainSamples _: [Float], plainResult _: ASRResult) async -> CleanedTakeReading? { nil }
            func cancel() { cancelled.value = true }
        }
        actor SimpleCapture: AudioCapturing {
            let url = FileManager.default.temporaryDirectory.appending(path: "cleaner-id-\(UUID().uuidString).wav")
            func startRecording() async throws -> URL { url }
            func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (url, 1.0) }
            func abortRecording() async {}
            func freezeRecording() async throws -> CapturedRecording {
                CapturedRecording(url: url, duration: 1.0, samples: [Float](repeating: 0.1, count: 16_000))
            }
        }

        let seenSessions = UncheckedBox<[DictationSessionID]>([])
        let capture = SimpleCapture()
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in throw ASREngineError.cancelled },
            transcribeSamples: { ASRResult(text: "hello", audioDuration: Double($0.count) / 16_000, processingDuration: 0.01) },
            inserter: FakeInserter(),
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline() }
        )
        controller.voiceCleaner = {
            VoiceCleanerSource(startTakeForSession: { session in
                seenSessions.value.append(session)
                return FakeTake()
            })
        }

        for _ in 0..<2 {
            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            for _ in 0..<12_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(5)) }
            controller.stop()
            for _ in 0..<12_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(5)) }
        }

        XCTAssertEqual(seenSessions.value.count, 2)
        XCTAssertLessThan(seenSessions.value[0], seenSessions.value[1])
    }

    // MARK: - 4B. Capture-time pause stamping across worker backlog

    func testDelayedRingDeliveryAcrossSpaceRetainsEarlierSpeechAndExcludesPausedSpeech() async {
        let rig = TakeRig()
        rig.deliverThreeMic(6_400, value: 0.1)

        // Worker is behind when Space is pressed: `left` was caught BEFORE pause.
        let beforePauseStamp = rig.currentPauseStamp
        XCTAssertFalse(beforePauseStamp.isPaused)
        rig.setPaused(true)
        let duringPauseStamp = rig.currentPauseStamp
        XCTAssertTrue(duringPauseStamp.isPaused)

        // Worker now dequeues `left` (caught before pause) AFTER pause started.
        rig.deliverThreeMic(1_024, value: 0.3, stamp: beforePauseStamp)
        rig.deliverThreeMic(16_000, value: -0.2, stamp: duringPauseStamp)

        // Worker is behind when Space resumes: `paused` was caught DURING pause.
        rig.setPaused(false)
        let afterResumeStamp = rig.currentPauseStamp
        XCTAssertFalse(afterResumeStamp.isPaused)

        rig.deliverThreeMic(1_024, value: -0.3, stamp: duringPauseStamp)
        rig.deliverThreeMic(6_400, value: 0.2, stamp: afterResumeStamp)
        await rig.runRelease()

        let pcm = rig.memory
        XCTAssertEqual(pcm.count, 6_400 + 1_024 + 6_400 + 6_400)
        XCTAssertEqual(rig.committedSampleCount, pcm.count)
        XCTAssertEqual(pcm.filter { $0 > 0.25 }.count, 1_024, "speech caught before Space retained")
        XCTAssertEqual(pcm.filter { $0 < 0 }.count, 0, "private speech caught during Space excluded")
        XCTAssertEqual(rig.disk, pcm)
    }

    func testMultiplePausesAndMidPauseReplacementPreserveExactSeamBudget() async {
        let rig = TakeRig()
        rig.deliverThreeMic(6_400, value: 0.1)

        // Pause #1: half of seam on 3-mic, then headset replaces input mid-pause!
        rig.setPaused(true)
        let pause1 = rig.currentPauseStamp
        rig.deliverThreeMic(3_200, value: -0.5, stamp: pause1)
        rig.runReplacement()
        XCTAssertTrue(rig.replacementOpened)
        // Remaining 3,200 silence seam on replacement 1-mic, then dropped until resume.
        rig.deliverReplacementOneMic(8_000, value: -0.5, stamp: pause1)
        rig.setPaused(false)
        let resume1 = rig.currentPauseStamp
        rig.deliverReplacementOneMic(3_200, value: 0.2, stamp: resume1)

        // Pause #2 gets its own fresh 6,400-sample silence seam.
        rig.setPaused(true)
        let pause2 = rig.currentPauseStamp
        XCTAssertEqual(pause2.pauseGeneration, 2)
        rig.deliverReplacementOneMic(10_000, value: -0.6, stamp: pause2)
        rig.setPaused(false)
        rig.deliverReplacementOneMic(3_200, value: 0.25, stamp: rig.currentPauseStamp)
        await rig.runRelease()

        let pcm = rig.memory
        XCTAssertEqual(pcm.count, 6_400 + 6_400 + 3_200 + 6_400 + 3_200)
        XCTAssertEqual(rig.committedSampleCount, pcm.count)
        XCTAssertEqual(pcm.filter { $0 < 0 }.count, 0)
        XCTAssertEqual(rig.disk, pcm)
    }

    func testPauseAfterJoinerErrorKeepsSilenceSeamAndClockAligned() async {
        let rig = TakeRig()
        rig.deliverThreeMic(6_400, value: 0.1)
        rig.session.failBlock = true
        rig.deliverThreeMic(1_024, value: 0.15)
        rig.setPaused(true)
        for _ in 0..<90 {
            rig.deliverThreeMic(256, value: -0.2)
        }
        rig.setPaused(false)
        rig.deliverThreeMic(6_400, value: 0.1)
        await rig.runRelease()

        let pcm = rig.memory
        XCTAssertEqual(pcm.count, 6_400 + 1_024 + 6_400 + 6_400)
        XCTAssertEqual(rig.committedSampleCount, pcm.count)
        XCTAssertEqual(pcm.filter { $0 < 0 }.count, 0)
        XCTAssertEqual(rig.disk, pcm)
    }

    func testCapturePauseStampMonotonicityAndIdempotency() {
        var stamp = CapturePauseStamp.running
        XCTAssertEqual(stamp.rawValue, 0)
        XCTAssertFalse(stamp.isPaused)
        XCTAssertEqual(stamp.pauseGeneration, 0)
        XCTAssertEqual(stamp.transitioning(toPaused: false), stamp)

        let p1 = stamp.transitioning(toPaused: true)
        XCTAssertEqual(p1.rawValue, 1)
        XCTAssertTrue(p1.isPaused)
        XCTAssertEqual(p1.pauseGeneration, 1)
        XCTAssertEqual(p1.transitioning(toPaused: true), p1)

        let r1 = p1.transitioning(toPaused: false)
        XCTAssertEqual(r1.rawValue, 2)
        XCTAssertFalse(r1.isPaused)
        XCTAssertGreaterThan(r1, p1)

        let p2 = r1.transitioning(toPaused: true)
        XCTAssertEqual(p2.rawValue, 3)
        XCTAssertTrue(p2.isPaused)
        XCTAssertEqual(p2.pauseGeneration, 2)
        XCTAssertGreaterThan(p2, r1)
        stamp = p2
        XCTAssertEqual(stamp.transitioning(toPaused: false).rawValue, 4)
    }

    // MARK: - Speculative early-reading ending boundaries (from review harness)

    private actor SpeculativeTailCapture: AudioCapturing {
        let url = FileManager.default.temporaryDirectory.appending(path: "spec-tail-\(UUID().uuidString).wav")
        let prefix: [Float]
        let all: [Float]
        private var sink: (@Sendable (LiveSegmentEvent) -> Void)?
        private(set) var reads: [Int] = []
        private var frozen = false

        init(_ peak: Float, pending: Int) {
            let audio = [Float](repeating: 0.25, count: 48_000) + [Float](repeating: 0, count: 8_320)
            prefix = audio
            all = audio + (0..<pending).map { peak * sin(Float($0) * 0.24) }
        }

        func setLiveSegmentSink(_ value: (@Sendable (LiveSegmentEvent) -> Void)?) { sink = value }
        func startRecording() async throws -> URL { url }
        func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (url, Double(all.count) / 16_000) }
        func abortRecording() async {}
        func takeBufferedSamples() async -> [Float]? { all }
        func speculate() { sink?(.startSpeculative(samples: prefix, baseOffset: 0)) }
        func freezeRecording() async throws -> CapturedRecording {
            frozen = true
            return CapturedRecording(url: url, duration: Double(all.count) / 16_000, samples: all, consumedSampleCount: 0)
        }

        func read(_ samples: [Float]) async throws -> ASRResult {
            reads.append(samples.count)
            if samples == prefix {
                for _ in 0..<12_000 where !frozen { try await Task.sleep(for: .milliseconds(5)) }
                XCTAssertTrue(frozen)
            } else {
                XCTAssertEqual(samples, all)
            }
            return ASRResult(
                text: samples == prefix ? "turn left." : "turn left now.",
                audioDuration: Double(samples.count) / 16_000,
                processingDuration: 0.01
            )
        }
    }

    @MainActor
    private func replaySpeculativeEnding(_ peak: Float, pending: Int, expectFull: Bool) async throws {
        let capture = SpeculativeTailCapture(peak, pending: pending)
        let inserter = FakeInserter()
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in throw ASREngineError.cancelled },
            transcribeSamples: { try await capture.read($0) },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline() },
            hasSpeechAfter: { _, _ in true }
        )
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<12_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(5)) }
        await capture.speculate()
        for _ in 0..<12_000 {
            if await !capture.reads.isEmpty { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        controller.stop()
        for _ in 0..<12_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(5)) }
        let after = await capture.reads
        let inserted = await inserter.insertedTexts
        XCTAssertEqual(after, expectFull ? [56_320, 56_320 + pending] : [56_320])
        XCTAssertEqual(inserted, expectFull ? ["Turn left now."] : ["Turn left."])
    }

    @MainActor
    func testSpeculativeEarlyReadEndingsWithLiveTail() async throws {
        try await replaySpeculativeEnding(0.06, pending: 1_536, expectFull: true)
        try await replaySpeculativeEnding(0.009, pending: 2_047, expectFull: true)
        try await replaySpeculativeEnding(0, pending: 2_047, expectFull: false)
        try await replaySpeculativeEnding(0.0018, pending: 2_047, expectFull: false)
        for n in [320, 1_535, 1_536, 1_600, 2_047, 5_599, 5_600, 6_399, 6_400] {
            XCTAssertEqual(DictationDurationPolicy.isWorthTranscribing(duration: Double(n) / 16_000), n >= 5_600)
        }
    }

    @MainActor
    func testRawCallLevelDecisionRequiresBuiltInFallbackGain() async throws {
        try await replaySpeculativeEnding(0.04, pending: 2_047, expectFull: true)
        try await replaySpeculativeEnding(0.04 / ThreeMicSettings.rawGain, pending: 2_047, expectFull: false)
        XCTAssertEqual(ThreeMicSettings.raised(0.04 / ThreeMicSettings.rawGain), 0.04, accuracy: 1e-4)
    }

    @MainActor
    func testTenMinuteFileWhileLastSpeculativeReadIsRunning() async throws {
        actor TenMinuteCapture: AudioCapturing {
            let url = FileManager.default.temporaryDirectory.appending(path: "ten-min-\(UUID().uuidString).wav")
            let committed: Int
            let prefix: [Float]
            let all: [Float]
            private var sink: (@Sendable (LiveSegmentEvent) -> Void)?
            private(set) var segmentReads = 0
            private(set) var reopened = 0
            private(set) var reads: [Int] = []
            private var frozen = false

            init() {
                let pending = 1_536
                committed = 600 * 16_000 - 56_320 - pending
                let audio = [Float](repeating: 0.25, count: 48_000) + [Float](repeating: 0, count: 8_320)
                prefix = audio
                all = audio + (0..<pending).map { 0.06 * sin(Float($0) * 0.24) }
            }

            func setLiveSegmentSink(_ value: (@Sendable (LiveSegmentEvent) -> Void)?) { sink = value }
            func startRecording() async throws -> URL { url }
            func stopRecording() async throws -> (url: URL, duration: TimeInterval) {
                (url, Double(committed + all.count) / 16_000)
            }
            func abortRecording() async {}
            func takeBufferedSamples() async -> [Float]? { nil }
            func readFile() -> [Float] {
                reopened += 1
                var full = [Float](repeating: 0.125, count: committed)
                full.append(contentsOf: all)
                return full
            }
            func speculate() {
                for start in stride(from: 0, to: committed, by: 320_000) {
                    sink?(.commit([Float](repeating: 0.125, count: min(committed - start, 320_000))))
                }
                sink?(.startSpeculative(samples: prefix, baseOffset: committed))
            }
            func freezeRecording() async throws -> CapturedRecording {
                frozen = true
                return CapturedRecording(
                    url: url,
                    duration: Double(committed + all.count) / 16_000,
                    samples: nil,
                    consumedSampleCount: committed
                )
            }
            func read(_ samples: [Float]) async throws -> ASRResult {
                if samples.first == 0.125 {
                    segmentReads += 1
                    return ASRResult(text: "section \(segmentReads).", audioDuration: Double(samples.count) / 16_000, processingDuration: 0.01)
                }
                reads.append(samples.count)
                if samples == prefix {
                    for _ in 0..<12_000 where !frozen { try await Task.sleep(for: .milliseconds(5)) }
                    XCTAssertTrue(frozen)
                } else {
                    XCTAssertEqual(samples, all)
                }
                return ASRResult(
                    text: samples == prefix ? "turn left." : "turn left now.",
                    audioDuration: Double(samples.count) / 16_000,
                    processingDuration: 0.01
                )
            }
        }

        let capture = TenMinuteCapture()
        let inserter = FakeInserter()
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in throw ASREngineError.cancelled },
            transcribeSamples: { try await capture.read($0) },
            readSamples: { _ in await capture.readFile() },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline() },
            hasSpeechAfter: { _, _ in true }
        )
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<12_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(5)) }
        await capture.speculate()
        for _ in 0..<12_000 {
            if await !capture.reads.isEmpty { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        controller.stop()
        for _ in 0..<12_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(5)) }
        let pieces = await capture.segmentReads
        let reopened = await capture.reopened
        let reads = await capture.reads
        let inserted = await inserter.insertedTexts
        XCTAssertEqual(pieces, 30)
        XCTAssertGreaterThanOrEqual(reopened, 1)
        XCTAssertEqual(reads, [56_320, 56_320 + 1_536])
        XCTAssertEqual(inserted.count, 1)
        XCTAssertTrue(inserted.last?.lowercased().hasSuffix("turn left now.") == true)
    }

    // MARK: - 4A. Host-clock pause/resume boundary splitting (16 kHz & 48 kHz)

    func testHostClockCrossingBufferSplitsSpeechAndPauseAt16kAnd48k() {
        for sampleRate in [16_000.0, 48_000.0] {
            var ledger = CapturePauseLedger(seamSamples: 800)
            let frames = Int(sampleRate * 0.1) // 100 ms buffer (1,600 @ 16k or 4,800 @ 48k)
            let half = frames / 2

            // Pause hits exactly halfway through buffer [10.00, 10.10) at t = 10.05 s.
            ledger.setPaused(true, atHostSeconds: 10.05)
            // Resume hits halfway through buffer [10.20, 10.30) at t = 10.25 s.
            ledger.setPaused(false, atHostSeconds: 10.25)

            // Delayed worker processes buffer 0 [10.00, 10.10) AFTER resume already happened!
            let s0 = ledger.planSlices(frameCount: frames, sampleRate: sampleRate, bufferStartHostSeconds: 10.00)
            XCTAssertEqual(s0, [.speech(0..<half), .silence(samples16k: 800)], "rate=\(sampleRate)")

            // Buffer 1 [10.10, 10.20) is completely inside the pause after seam is exhausted -> dropped!
            let s1 = ledger.planSlices(frameCount: frames, sampleRate: sampleRate, bufferStartHostSeconds: 10.10)
            XCTAssertTrue(s1.isEmpty, "rate=\(sampleRate)")

            // Buffer 2 [10.20, 10.30) crosses resume at 10.25: first half dropped, second half admitted!
            let s2 = ledger.planSlices(frameCount: frames, sampleRate: sampleRate, bufferStartHostSeconds: 10.20)
            XCTAssertEqual(s2, [.speech(half..<frames)], "rate=\(sampleRate)")
        }
    }

    func testHostClockAdmitSplitsSingleMicCrossingBufferAndPreservesSeam() {
        var ledger = CapturePauseLedger(seamSamples: 400)
        // Pause at 1.025 s, resume at 1.125 s (both mid-buffer for 100 ms / 1,600-sample buffers).
        ledger.setPaused(true, atHostSeconds: 1.025)
        ledger.setPaused(false, atHostSeconds: 1.125)

        // Buffer 0 [1.00, 1.10): 400 pre-pause speech + 1,200 paused (capped to 400 seam silence).
        var b0 = [Float](repeating: -0.7, count: 1_600)
        for i in 0..<400 { b0[i] = 0.4 }
        let out0 = ledger.admit(b0, sampleRate: 16_000, bufferStartHostSeconds: 1.00)
        XCTAssertEqual(out0.count, 800)
        XCTAssertTrue(out0.prefix(400).allSatisfy { $0 == 0.4 })
        XCTAssertTrue(out0.dropFirst(400).allSatisfy { $0 == 0 })

        // Buffer 1 [1.10, 1.20): 400 paused private speech (dropped) + 1,200 resumed speech (admitted).
        var b1 = [Float](repeating: 0.3, count: 1_600)
        for i in 0..<400 { b1[i] = -0.9 }
        let out1 = ledger.admit(b1, sampleRate: 16_000, bufferStartHostSeconds: 1.10)
        XCTAssertEqual(out1.count, 1_200)
        XCTAssertTrue(out1.allSatisfy { $0 == 0.3 })
        XCTAssertEqual(ledger.committedSampleCount, 2_000)
    }

    // MARK: - 1B. Route-change policy (same usable input vs switch vs reopen vs preserve)

    func testRouteChangePolicyDecisions() {
        XCTAssertEqual(
            ThreeMicRouteChangePolicy.evaluate(currentDevice: 42, resolvedDevice: 42, isCurrentInputUsable: true),
            .keepCurrentInput
        )
        XCTAssertEqual(
            ThreeMicRouteChangePolicy.evaluate(currentDevice: 42, resolvedDevice: 42, isCurrentInputUsable: false),
            .reopenSameDevice
        )
        XCTAssertEqual(
            ThreeMicRouteChangePolicy.evaluate(currentDevice: 42, resolvedDevice: 99, isCurrentInputUsable: true),
            .switchToOneMic
        )
        XCTAssertEqual(
            ThreeMicRouteChangePolicy.evaluate(currentDevice: 42, resolvedDevice: 99, isCurrentInputUsable: false),
            .switchToOneMic
        )
        XCTAssertEqual(
            ThreeMicRouteChangePolicy.evaluate(
                currentDevice: 42, resolvedDevice: 99, isCurrentInputUsable: true, isResolvedDeviceUsable: false
            ),
            .preserveAsInterrupted
        )
        XCTAssertEqual(
            ThreeMicRouteChangePolicy.evaluate(currentDevice: 42, resolvedDevice: 0, isCurrentInputUsable: true),
            .preserveAsInterrupted
        )
        XCTAssertEqual(
            ThreeMicRouteChangePolicy.evaluate(currentDevice: 42, resolvedDevice: nil, isCurrentInputUsable: true),
            .preserveAsInterrupted
        )
    }

    // MARK: - 1C. Seam clock (gap stays silence of same length, never overlap, multi-switch & pause)

    func testSeamClockPreservesGapAsSilenceAndNeverOverlapsAcrossMultipleSwitches() {
        var clock = ThreeMicSeamClock(sampleRate: 16_000, maxGapSeconds: 5.0)
        // Built-in 3-mic delivers [10.000, 11.000)
        clock.recordDelivered(startHostSeconds: 10.000, durationSeconds: 1.000)
        XCTAssertEqual(clock.lastEndHostSeconds ?? 0, 11.000, accuracy: 1e-9)

        // Switch #1 (to AirPods): 350 ms gap -> [11.350, 11.450)
        clock.markSeamOpened()
        XCTAssertTrue(clock.isAwaitingPostSeamBuffer)
        let gapAlign = clock.alignPostSeamBuffer(startHostSeconds: 11.350, sampleCount16k: 1_600)
        XCTAssertFalse(clock.isAwaitingPostSeamBuffer)
        XCTAssertEqual(gapAlign.leadingSilenceSamples, 5_600, "350 ms gap -> exact 5,600 silence samples")
        XCTAssertEqual(gapAlign.silenceStartHostSeconds ?? 0, 11.000, accuracy: 1e-9)
        XCTAssertEqual(gapAlign.trimLeadingSamples, 0)
        XCTAssertEqual(clock.lastEndHostSeconds ?? 0, 11.450, accuracy: 1e-9)

        // Normal continuation buffer on AirPods [11.450, 11.550)
        XCTAssertEqual(clock.alignPostSeamBuffer(startHostSeconds: 11.450, sampleCount16k: 1_600), .none)
        XCTAssertEqual(clock.lastEndHostSeconds ?? 0, 11.550, accuracy: 1e-9)

        // Switch #2 (back to built-in 1-mic): overlapping timestamps!
        // First buffer [11.500, 11.520) lies wholly inside already-committed [10.0, 11.55) -> fully dropped.
        clock.markSeamOpened()
        let fullOverlap = clock.alignPostSeamBuffer(startHostSeconds: 11.500, sampleCount16k: 320)
        XCTAssertEqual(fullOverlap.leadingSilenceSamples, 0)
        XCTAssertEqual(fullOverlap.trimLeadingSamples, 320)
        XCTAssertTrue(clock.isAwaitingPostSeamBuffer, "still waiting for buffer that crosses seam anchor")

        // Second buffer [11.520, 11.580) (960 samples) crosses 11.550 by 480 samples -> trims 480 leading samples.
        let partialOverlap = clock.alignPostSeamBuffer(startHostSeconds: 11.520, sampleCount16k: 960)
        XCTAssertFalse(clock.isAwaitingPostSeamBuffer)
        XCTAssertEqual(partialOverlap.leadingSilenceSamples, 0)
        XCTAssertEqual(partialOverlap.trimLeadingSamples, 480)
        XCTAssertEqual(clock.lastEndHostSeconds ?? 0, 11.580, accuracy: 1e-9)

        // Switch #3 followed immediately by Switch #4 with zero frames from intermediate device:
        // anchor remains 11.580 and a 250 ms gap to 11.830 is preserved intact.
        clock.markSeamOpened()
        clock.markSeamOpened()
        let backToBackGap = clock.alignPostSeamBuffer(startHostSeconds: 11.830, sampleCount16k: 1_600)
        XCTAssertEqual(backToBackGap.leadingSilenceSamples, 4_000)
        XCTAssertEqual(backToBackGap.silenceStartHostSeconds ?? 0, 11.580, accuracy: 1e-9)

        // Excessive clock jump is safely bounded by maxGapSeconds.
        clock.markSeamOpened()
        let hugeJump = clock.alignPostSeamBuffer(startHostSeconds: 500.0, sampleCount16k: 1_600)
        XCTAssertEqual(hugeJump.leadingSilenceSamples, 5 * 16_000)

        // Untimed inputs produce zero silence and zero trim.
        clock.markSeamOpened()
        XCTAssertEqual(clock.alignPostSeamBuffer(startHostSeconds: nil, sampleCount16k: 1_600), .none)
        XCTAssertFalse(clock.isAwaitingPostSeamBuffer)
    }

    func testSeamClockWithPauseLedgerSplitsPauseAcrossSwitchGap() {
        var clock = ThreeMicSeamClock(sampleRate: 16_000)
        var ledger = CapturePauseLedger(seamSamples: 6_400) // 0.40 s

        // 1.0 s of speech on 3-mic [10.00, 11.00)
        clock.recordDelivered(startHostSeconds: 10.00, durationSeconds: 1.00)
        ledger.commit(16_000)

        // Device switches at 11.00; user presses Spacebar pause at 11.10 during the 0.60 s gap!
        clock.markSeamOpened()
        ledger.setPaused(true, atHostSeconds: 11.10)

        // AirPods starts delivering at 11.60 while STILL paused.
        let align = clock.alignPostSeamBuffer(startHostSeconds: 11.60, sampleCount16k: 1_600)
        XCTAssertEqual(align.leadingSilenceSamples, 9_600) // 0.60 s total gap
        XCTAssertEqual(align.silenceStartHostSeconds ?? 0, 11.00, accuracy: 1e-9)

        let gapAdmitted = ledger.admit(
            [Float](repeating: 0, count: align.leadingSilenceSamples),
            sampleRate: 16_000,
            bufferStartHostSeconds: align.silenceStartHostSeconds
        )
        // [11.00, 11.10) unpaused = 1,600 samples + [11.10, 11.50) pause seam = 6,400 samples;
        // [11.50, 11.60) paused beyond seam = dropped!
        XCTAssertEqual(gapAdmitted.count, 1_600 + 6_400)
        XCTAssertTrue(gapAdmitted.allSatisfy { $0 == 0 })

        // Private paused speech on AirPods [11.60, 11.70) is completely excluded.
        let pausedAirPods = ledger.admit(
            [Float](repeating: -0.5, count: 1_600),
            sampleRate: 16_000,
            bufferStartHostSeconds: 11.60
        )
        XCTAssertTrue(pausedAirPods.isEmpty)

        // Resume at 11.75 inside AirPods buffer [11.70, 11.80) -> only [11.75, 11.80) admitted.
        ledger.setPaused(false, atHostSeconds: 11.75)
        var crossing = [Float](repeating: 0.25, count: 1_600)
        for i in 0..<800 { crossing[i] = -0.8 }
        let resumed = ledger.admit(crossing, sampleRate: 16_000, bufferStartHostSeconds: 11.70)
        XCTAssertEqual(resumed.count, 800)
        XCTAssertTrue(resumed.allSatisfy { $0 == 0.25 })
        XCTAssertEqual(ledger.committedSampleCount, 16_000 + 1_600 + 6_400 + 800)
    }

    func testCaptureReopenScheduleBoundsRetriesWithinOneMicDeadline() {
        let standard = CaptureReopenSchedule.standard
        XCTAssertEqual(
            standard.deadline,
            .milliseconds(Int(CaptureStreamHealth.Thresholds.standard.bluetoothStartupNoFrames * 1_000))
        )
        XCTAssertNotNil(standard.nextRetryDelay(retryIndex: 0, elapsed: .zero))
        XCTAssertNil(standard.nextRetryDelay(retryIndex: 0, elapsed: standard.deadline))
        XCTAssertNil(standard.nextRetryDelay(retryIndex: standard.retryDelays.count, elapsed: .zero))
        XCTAssertNil(standard.nextRetryDelay(retryIndex: -1, elapsed: .zero))

        let tight = CaptureReopenSchedule(
            deadline: .milliseconds(120),
            retryDelays: [.milliseconds(40), .milliseconds(60), .milliseconds(100)]
        )
        XCTAssertEqual(tight.nextRetryDelay(retryIndex: 0, elapsed: .milliseconds(10)), .milliseconds(40))
        XCTAssertEqual(tight.nextRetryDelay(retryIndex: 1, elapsed: .milliseconds(55)), .milliseconds(60))
        XCTAssertNil(tight.nextRetryDelay(retryIndex: 2, elapsed: .milliseconds(55)), "100 ms exceeds 65 ms remaining")
    }

    @MainActor
    func testLiveClockOverAirPodsSeamKeepsVoiceLockMarksCleanerAndSegmenterAligned() async throws {
        // 3.0 s pre-seam (3-mic) + 0.40 s switch gap silence + 3.0 s post-seam (AirPods) = 6.40 s (80 Voice Lock steps)
        let preSamples = 48_000
        let gapSamples = 6_400 // exact 0.40 s = 5 FDDT steps (1,280 each)
        let postSamples = 48_000
        let preAudio = [Float](repeating: 0.24, count: preSamples)
        let gapSilence = [Float](repeating: 0.0, count: gapSamples)
        let postAudio = [Float](repeating: 0.18, count: postSamples)
        let fullAudio = preAudio + gapSilence + postAudio

        final class ClockCheckingCleaner: VoiceCleanerTakeRunning, @unchecked Sendable {
            private let lock = NSLock()
            private var heard: [Float] = []
            private var restarted = false
            var isOwnerValid: Bool { true }
            var touchedRecognizer: Bool { false }
            var heardCount: Int { lock.withLock { heard.count } }
            var didRestart: Bool { lock.withLock { restarted } }
            func hear(_ samples: [Float]) { lock.withLock { heard.append(contentsOf: samples) } }
            func finish(plainSamples: [Float], plainResult _: ASRResult) async -> CleanedTakeReading? {
                lock.withLock {
                    if !plainSamples.starts(with: heard) { restarted = true }
                }
                return nil
            }
            func cancel() {}
        }

        actor SeamLiveCapture: AudioCapturing {
            let url = FileManager.default.temporaryDirectory.appending(path: "seam-clock-\(UUID().uuidString).wav")
            let full: [Float]
            let preCount: Int
            let gapCount: Int
            private var liveAudioSink: (@Sendable ([Float]) -> Void)?
            private var liveSegmentSink: (@Sendable (LiveSegmentEvent) -> Void)?
            private var segmenter = SpeechSegmenter()
            private var pending: [Float] = []
            private var consumed = 0
            private(set) var segmenterEvents: [SpeechSegmenter.Event] = []

            init(full: [Float], preCount: Int, gapCount: Int) {
                self.full = full
                self.preCount = preCount
                self.gapCount = gapCount
            }

            func startRecording() async throws -> URL { url }
            func stopRecording() async throws -> (url: URL, duration: TimeInterval) {
                (url, Double(full.count) / 16_000)
            }
            func abortRecording() async {}
            func setLiveAudioSink(_ sink: (@Sendable ([Float]) -> Void)?) { liveAudioSink = sink }
            func setLiveSegmentSink(_ sink: (@Sendable (LiveSegmentEvent) -> Void)?) { liveSegmentSink = sink }

            func streamAcrossSeam() {
                // Feed pre-seam (with 96 ms tail flushed at seam), then exact gap silence, then post-seam.
                let flushPoint = preCount - ThreeMicSettings.liveLatencySamples16k
                let chunks: [ArraySlice<Float>] = [
                    full[0..<flushPoint],
                    full[flushPoint..<preCount], // joiner flush tail
                    full[preCount..<(preCount + gapCount)], // gap silence
                    full[(preCount + gapCount)..<full.count], // post-seam AirPods
                ]
                for chunk in chunks {
                    var offset = chunk.startIndex
                    while offset < chunk.endIndex {
                        let end = min(offset + 1_600, chunk.endIndex)
                        let slice = Array(chunk[offset..<end])
                        liveAudioSink?(slice)
                        pending.append(contentsOf: slice)
                        let peak = slice.reduce(Float(0)) { max($0, abs($1)) }
                        let event = segmenter.observeEvent(peak: peak, count: slice.count)
                        if event != .none {
                            segmenterEvents.append(event)
                        }
                        switch event {
                        case let .startSpeculative(endOffset):
                            liveSegmentSink?(.startSpeculative(samples: Array(pending[0..<endOffset]), baseOffset: consumed))
                        case .cancelSpeculative:
                            liveSegmentSink?(.cancelSpeculative)
                        case let .commit(cutOffset):
                            let seg = Array(pending[0..<cutOffset])
                            pending.removeFirst(cutOffset)
                            consumed += cutOffset
                            liveSegmentSink?(.commit(seg))
                        case .none:
                            break
                        }
                        offset = end
                    }
                }
            }

            func freezeRecording() async throws -> CapturedRecording {
                CapturedRecording(
                    url: url,
                    duration: Double(full.count) / 16_000,
                    samples: full,
                    consumedSampleCount: consumed
                )
            }
        }

        let capture = SeamLiveCapture(full: fullAudio, preCount: preSamples, gapCount: gapSamples)
        let cleaner = ClockCheckingCleaner()
        let inserter = FakeInserter()
        let router = ThreeMicLiveMarkRouter()
        let sessionSeen = UncheckedBox<DictationSessionID?>(nil)

        // One shared 80-step clock (0.08 s / 1,280 samples per step):
        // - Pre-seam stranger mark: steps 0..<14 (0.00..1.12 s) = 0.05 ("noise")
        // - Pre-seam owner mark:    steps 14..<37 (1.12..2.96 s) = 0.85 ("morning check")
        // - Switch gap silence:     steps 37..<42 (2.96..3.36 s) = 0.00
        // - Post-seam owner mark:   steps 42..<60 (3.36..4.80 s) = 0.82 ("airpods ready")
        // - Post-seam stranger mark: steps 60..<80 (4.80..6.40 s) = 0.05 ("extra chatter")
        let totalSteps = fullAudio.count / 1_280
        var stepSims = [Float](repeating: 0.82, count: totalSteps)
        for s in 0..<14 { stepSims[s] = 0.05 }
        for s in 14..<37 { stepSims[s] = 0.85 }
        for s in 37..<42 { stepSims[s] = 0.0 }
        for s in 60..<totalSteps { stepSims[s] = 0.05 }

        let controller = DictationController(
            capture: capture,
            transcribe: { _ in throw ASREngineError.cancelled },
            transcribeSamples: { samples in
                ASRResult(
                    text: "noise morning check airpods ready extra chatter",
                    words: [
                        ASRResult.Word(text: "noise", start: 0.16, end: 0.56),
                        ASRResult.Word(text: "morning", start: 1.36, end: 1.80),
                        ASRResult.Word(text: "check", start: 1.90, end: 2.50),
                        ASRResult.Word(text: "airpods", start: 3.60, end: 4.00),
                        ASRResult.Word(text: "ready", start: 4.05, end: 4.50),
                        ASRResult.Word(text: "extra", start: 5.20, end: 5.56),
                        ASRResult.Word(text: "chatter", start: 5.60, end: 6.00),
                    ],
                    audioDuration: Double(samples.count) / 16_000,
                    processingDuration: 0.01
                )
            },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline() }
        )
        controller.voiceCleaner = {
            VoiceCleanerSource(startTakeForSession: { sid in
                sessionSeen.value = sid
                return cleaner
            })
        }
        let filteredPreSeamCheck = UncheckedBox<Bool>(false)
        controller.filterVoiceLockWords = { words, getSamples in
            let samples = await getSamples() ?? []
            // Pre-seam mark at step 18 (1.44 s -> 23,040..24,320) still points to pre-seam audio (0.24),
            // switch gap at 3.00..3.40 s (48,000..54,400) is exact 0.0,
            // and post-seam mark at step 46 (3.68 s -> 58,880..60,160) points to post-seam audio (0.18).
            let preMarkMatches = samples.count == fullAudio.count
                && samples[23_040..<24_320].allSatisfy { abs($0 - 0.24) < 1e-4 }
                && samples[48_000..<54_400].allSatisfy { $0 == 0 }
                && samples[58_880..<60_160].allSatisfy { abs($0 - 0.18) < 1e-4 }
            filteredPreSeamCheck.value = preMarkMatches
            let timed = words.map { VoiceLockTimedWord(startSeconds: $0.start, endSeconds: $0.end) }
            let profile = VoiceLockProfile(
                embedding: [Float](repeating: 1.0 / 16.0, count: VoiceLockGate.embeddingDimension),
                enrolledSeconds: 20,
                sampleCount: 4,
                enrolledDeviceUID: "BuiltInMic"
            )
            return VoiceLockGate().viterbiFilterWords(
                enabled: true,
                stats: VoiceLockAudioStats(rmsDBFS: -16, voicingRatio: 0.8, spectralFlatness: 0.1, voicedSeconds: 4.5),
                activeDeviceUID: "BuiltInMic",
                profile: profile,
                words: timed,
                wholeSimilarity: 0.65,
                stepSimilarities: stepSims
            )
        }

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<12_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(5)) }

        // Pre-seam mark delivered while joiner is active; joiner unregisters at seam.
        if let sid = sessionSeen.value {
            let received = UncheckedBox<Int>(0)
            router.register(take: sid) { _, fddt in received.value += fddt.count / 4 }
            XCTAssertTrue(router.deliver(for: sid, firstStep: 0, fddt: [Float](repeating: 0.85, count: 20 * 4)))
            XCTAssertEqual(received.value, 20)
            router.unregister(take: sid)
            XCTAssertFalse(router.deliver(for: sid, firstStep: 20, fddt: [Float](repeating: 0.85, count: 4)))
        }

        await capture.streamAcrossSeam()
        try await Task.sleep(for: .milliseconds(40))
        controller.stop()
        for _ in 0..<12_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(5)) }

        XCTAssertTrue(filteredPreSeamCheck.value, "pre-seam marks, gap silence, and post-seam audio must share one exact clock")
        XCTAssertEqual(cleaner.heardCount, fullAudio.count)
        XCTAssertFalse(cleaner.didRestart, "cleaner must stay on the same clock without restarting from sample 0")
        let segEvents = await capture.segmenterEvents
        XCTAssertEqual(segEvents, [.startSpeculative(endOffset: preSamples + gapSamples), .cancelSpeculative])
        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, ["Morning check airpods ready"])

        // Also verify SpeechSegmenter commit offset stays on the unified clock over a 16-second take with a mid-take switch gap.
        var longSegmenter = SpeechSegmenter()
        var committedCut: Int?
        // 8.0 s pre-seam speech + 0.40 s switch gap silence + 7.6 s post-seam speech + 0.80 s real pause.
        for _ in 0..<80 { _ = longSegmenter.observeEvent(peak: 0.25, count: 1_600) }
        for _ in 0..<4 { _ = longSegmenter.observeEvent(peak: 0.0, count: 1_600) }
        for _ in 0..<76 { _ = longSegmenter.observeEvent(peak: 0.20, count: 1_600) }
        for _ in 0..<8 {
            if case let .commit(cutOffset) = longSegmenter.observeEvent(peak: 0.0, count: 1_600) {
                committedCut = cutOffset
            }
        }
        // Cut lands inside the post-seam pause at 16.0 s + half of the 0.70 s minimumPause = 256,000 + 5,600 = 261,600.
        XCTAssertEqual(committedCut, 256_000 + 5_600)
    }

    @MainActor
    func testFailedOpenPreservesForRetryAndEscapeMidSwitchDeletesInController() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(
            path: "three-mic-retry-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        final class DiskTakeCapture: AudioCapturing, @unchecked Sendable {
            let dir: URL
            private let lock = NSLock()
            private var activeURL: URL?
            init(dir: URL) { self.dir = dir }
            func startRecording() async throws -> URL {
                let url = dir.appending(path: "take-\(UUID().uuidString).wav")
                try Data("audio-pre-seam-speech".utf8).write(to: url)
                lock.withLock { activeURL = url }
                return url
            }
            func stopRecording() async throws -> (url: URL, duration: TimeInterval) {
                guard let url = lock.withLock({ let u = activeURL; activeURL = nil; return u }) else {
                    throw AudioCaptureError.notRecording
                }
                return (url, 2.5)
            }
            func abortRecording() async {
                if let url = lock.withLock({ let u = activeURL; activeURL = nil; return u }) {
                    try? FileManager.default.removeItem(at: url)
                }
            }
        }

        // 1. Failed reopen of the new device within deadline -> kept for Retry with true words.
        let recovered = dir.appending(path: "Recovered", directoryHint: .isDirectory)
        let retryNotices = UncheckedBox<[DictationNotice]>([])
        let retryController = DictationController(
            capture: DiskTakeCapture(dir: dir),
            transcribe: { _ in throw ASREngineError.cancelled },
            inserter: FakeInserter(),
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            recordingRecovery: RecordingRecoveryStore(directory: recovered),
            pipeline: { _ in TextPipeline() },
            // A busy disk may take its time here: this is about what the notice brings.
            recordingPreserveDeadline: .seconds(20),
            recoveryForegroundGrace: .seconds(20)
        )
        retryController.onNotice = { retryNotices.value.append($0) }

        retryController.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<12_000 where retryController.state != .listening { try await Task.sleep(for: .milliseconds(5)) }
        let disconnectMessage = "The microphone disconnected."
        retryController.preserveActiveRecording(reason: disconnectMessage)
        for _ in 0..<12_000 where retryController.state != .idle { try await Task.sleep(for: .milliseconds(5)) }

        XCTAssertEqual(retryNotices.value.count, 1)
        XCTAssertEqual(retryNotices.value.first?.reason, .recordingInterrupted)
        XCTAssertTrue(retryNotices.value.first?.message.contains(disconnectMessage) == true)
        XCTAssertNotNil(retryNotices.value.first?.recoveryAudio)
        let savedFiles = (try? FileManager.default.contentsOfDirectory(at: recovered, includingPropertiesForKeys: nil)) ?? []
        XCTAssertEqual(savedFiles.filter { $0.pathExtension == "wav" }.count, 1)

        // 2. Escape in the middle of a device switch deletes the file and leaves recovery empty.
        let escapedRecovered = dir.appending(path: "EscapedRecovered", directoryHint: .isDirectory)
        let escapeNotices = UncheckedBox<[DictationNotice]>([])
        let escapeController = DictationController(
            capture: DiskTakeCapture(dir: dir),
            transcribe: { _ in throw ASREngineError.cancelled },
            inserter: FakeInserter(),
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            recordingRecovery: RecordingRecoveryStore(directory: escapedRecovered),
            pipeline: { _ in TextPipeline() }
        )
        escapeController.onNotice = { escapeNotices.value.append($0) }

        escapeController.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<12_000 where escapeController.state != .listening { try await Task.sleep(for: .milliseconds(5)) }
        escapeController.cancel()
        for _ in 0..<12_000 where escapeController.state != .idle { try await Task.sleep(for: .milliseconds(5)) }

        XCTAssertTrue(escapeNotices.value.isEmpty)
        let escapedSaved = (try? FileManager.default.contentsOfDirectory(at: escapedRecovered, includingPropertiesForKeys: nil)) ?? []
        XCTAssertTrue(escapedSaved.isEmpty)
    }

    func testSecondDeviceChangeAndSleepDuringSwitchInTakeRig() async {
        // 1. Second device change: 3-mic -> AirPods -> back to built-in 1-mic.
        // Joiner flushes once on change #1, never starts again on change #2.
        let rig = TakeRig()
        rig.deliverThreeMic(6_400, value: 0.2)
        rig.runReplacement() // Change #1: built-in 3-mic -> AirPods
        XCTAssertEqual(rig.session.flushes, 1)
        XCTAssertEqual(rig.memory.count, 6_400)

        rig.deliverReplacementOneMic(3_200, value: 0.35) // AirPods (unraised)
        rig.runReplacement() // Change #2: AirPods -> back to built-in 1-mic
        XCTAssertEqual(rig.session.flushes, 1, "second change must never flush joiner twice")
        rig.deliverReplacementOneMic(3_200, value: 0.28) // Built-in ch0 raised once
        await rig.runRelease()

        XCTAssertEqual(rig.session.flushes, 1)
        XCTAssertEqual(rig.memory.count, 6_400 + 3_200 + 3_200)
        XCTAssertEqual(rig.disk, rig.memory)
        XCTAssertEqual(rig.committedSampleCount, rig.memory.count)

        // 2. Sleep / stop arriving while replacement open is blocked does not wait for open.
        let sleepRig = TakeRig()
        sleepRig.deliverThreeMic(6_400, value: 0.22)
        let afterFlush = AsyncStream<Void>.makeStream()
        let unblockOpen = DispatchSemaphore(value: 0)
        let reopenDone = AsyncStream<Void>.makeStream()

        DispatchQueue.global(qos: .userInitiated).async {
            sleepRig.runReplacement(afterClaimBeforeAppend: {})
            // Simulate openInput blocking AFTER flush already completed.
            afterFlush.continuation.yield(())
            afterFlush.continuation.finish()
            _ = unblockOpen.wait(timeout: .now() + .seconds(5))
            reopenDone.continuation.finish()
        }
        for await _ in afterFlush.stream {}
        await sleepRig.runRelease() // Mac sleeps -> controller stops -> freezeRecording
        XCTAssertEqual(sleepRig.session.flushes, 1)
        XCTAssertEqual(sleepRig.memory.count, 6_400)
        XCTAssertEqual(sleepRig.disk, sleepRig.memory)
        unblockOpen.signal()
        for await _ in reopenDone.stream {}
    }

    // MARK: - 5. Built-in raw 3-channel fallback gain policy

    func testRawBuiltInFallbackGainEligibility() {
        XCTAssertTrue(ThreeMicSettings.shouldRaiseRawBuiltInFallback(
            isFeatureEnabled: true, microphoneKind: .builtIn, channelCount: 3, sampleRate: 16_000
        ))
        XCTAssertTrue(ThreeMicSettings.shouldRaiseRawBuiltInFallback(
            isFeatureEnabled: true, microphoneKind: .builtIn, channelCount: 3, sampleRate: 48_000
        ))
        // Switch off, external mics, mono/stereo, and non-raw sample rates stay untouched.
        XCTAssertFalse(ThreeMicSettings.shouldRaiseRawBuiltInFallback(
            isFeatureEnabled: false, microphoneKind: .builtIn, channelCount: 3, sampleRate: 48_000
        ))
        XCTAssertFalse(ThreeMicSettings.shouldRaiseRawBuiltInFallback(
            isFeatureEnabled: true, microphoneKind: .bluetooth, channelCount: 3, sampleRate: 16_000
        ))
        XCTAssertFalse(ThreeMicSettings.shouldRaiseRawBuiltInFallback(
            isFeatureEnabled: true, microphoneKind: .usb, channelCount: 3, sampleRate: 48_000
        ))
        XCTAssertFalse(ThreeMicSettings.shouldRaiseRawBuiltInFallback(
            isFeatureEnabled: true, microphoneKind: .builtIn, channelCount: 1, sampleRate: 48_000
        ))
        XCTAssertFalse(ThreeMicSettings.shouldRaiseRawBuiltInFallback(
            isFeatureEnabled: true, microphoneKind: .builtIn, channelCount: 2, sampleRate: 48_000
        ))
        XCTAssertFalse(ThreeMicSettings.shouldRaiseRawBuiltInFallback(
            isFeatureEnabled: true, microphoneKind: .builtIn, channelCount: 3, sampleRate: 44_100
        ))
    }

    // MARK: - 7. Cold-start pre-roll + raw-sound listening-bar wake

    func testColdStartPreRollTrimsHostOverlapAndPreservesFirstWord() {
        let preRoll = ThreeMicColdStartPreRoll()
        XCTAssertFalse(preRoll.isSealed)
        // Chunk 1: [100.000, 100.050) -> 800 samples at 16 kHz.
        preRoll.append(samples16k: [Float](repeating: 0.2, count: 800), startHostSeconds: 100.000)
        // Chunk 2: [100.050, 100.100) -> 800 samples at 16 kHz; HAL starts at 100.075 (halfway through chunk 2).
        preRoll.append(samples16k: [Float](repeating: 0.4, count: 800), startHostSeconds: 100.050)
        // Chunk 3: [100.100, 100.150) -> entirely after HAL start, must be trimmed.
        preRoll.append(samples16k: [Float](repeating: 0.6, count: 800), startHostSeconds: 100.100)

        let snap = preRoll.takeNonOverlappingPrefix(beforeHostSeconds: 100.075)
        XCTAssertTrue(preRoll.isSealed)
        XCTAssertEqual(snap.firstHostSeconds, 100.000)
        XCTAssertEqual(snap.samples16k.count, 1_200, "800 from chunk 1 + 400 non-overlapping from chunk 2")
        XCTAssertEqual(snap.samples16k.first, 0.2)
        XCTAssertEqual(snap.samples16k.last, 0.4)

        // Second call is empty and post-seal appends are ignored.
        preRoll.append(samples16k: [Float](repeating: 0.9, count: 400), startHostSeconds: 100.200)
        XCTAssertTrue(preRoll.takeNonOverlappingPrefix(beforeHostSeconds: nil).samples16k.isEmpty)
    }

    func testColdStartPreRollDownsamplesAndRespectsBoundAndEarlyRelease() {
        let preRoll = ThreeMicColdStartPreRoll(maxSamples16k: 1_000)
        // 48 kHz -> 16 kHz (3x decimation): 1,800 -> 600 samples.
        preRoll.appendRawMono([Float](repeating: 0.25, count: 1_800), sampleRate: 48_000, startHostSeconds: 5.0)
        // 44.1 kHz -> 16 kHz: bounded to remaining 400 samples.
        preRoll.appendRawMono([Float](repeating: 0.5, count: 4_410), sampleRate: 44_100, startHostSeconds: 5.05)

        // Early release with nil cutoff returns all buffered pre-roll up to cap.
        let snap = preRoll.takeNonOverlappingPrefix(beforeHostSeconds: nil)
        XCTAssertEqual(snap.samples16k.count, 1_000)
        XCTAssertEqual(snap.samples16k[0], 0.25, accuracy: 1e-4)
        XCTAssertEqual(snap.samples16k[999], 0.5, accuracy: 1e-4)

        let discarded = ThreeMicColdStartPreRoll()
        discarded.append(samples16k: [Float](repeating: 0.3, count: 500), startHostSeconds: 1.0)
        discarded.discard()
        XCTAssertTrue(discarded.isSealed)
        XCTAssertTrue(discarded.takeNonOverlappingPrefix(beforeHostSeconds: nil).samples16k.isEmpty)
    }

    func testRawReferenceSoundWakesListeningBarAt80msBeforeJoinedOutputArrives() {
        let session = DelayLiveSession()
        var stream = ThreeMicLiveStream(session: session)
        var rawWake = MicrophoneWake()
        var joinedWake = MicrophoneWake()
        let rawVoice = 0.2 / ThreeMicSettings.rawGain
        let chunk = [Float](repeating: rawVoice, count: 320) // 20 ms at 16 kHz

        var rawAwakeAtSamples: Int?
        var joinedAwakeAtSamples: Int?
        var fed = 0

        for _ in 0..<15 { // 300 ms total
            let result = stream.processPlanar([chunk, chunk, chunk], sampleRate: 16_000)
            fed += chunk.count
            if rawAwakeAtSamples == nil, rawWake.hear(stream.lastRawReference16k) {
                rawAwakeAtSamples = fed
            }
            if case let .samples(joined) = result, !joined.isEmpty,
               joinedAwakeAtSamples == nil, joinedWake.hear(joined) {
                joinedAwakeAtSamples = fed
            }
        }

        XCTAssertEqual(rawAwakeAtSamples, 1_280, "raw reference wakes the listening bar at 80 ms")
        XCTAssertNotNil(joinedAwakeAtSamples)
        XCTAssertGreaterThanOrEqual(
            joinedAwakeAtSamples ?? 0,
            3_072,
            "waiting for joined STFT output alone would have delayed wake to >= 192 ms"
        )
    }

    func testOldPrefixBlocksNewRequestsWhenRoutedToNextTake() {
        var next = ThreeMicLiveStream.MarkWindow()
        let old = [Float](repeating: 0.9, count: 50 * 4)
        XCTAssertEqual(next.filterNewRows(firstStep: 0, fddt: old)?.rows.count, 200)
        next.append([Float](repeating: 0.1, count: 64_000))
        XCTAssertNil(next.filterNewRows(firstStep: 0, fddt: [Float](repeating: 0, count: 200)))
        XCTAssertNil(next.nextRequest())
        next.append([Float](repeating: 0.1, count: 15_360))
        XCTAssertEqual(next.nextRequest()?.samples.count, 79_360)
    }
}
