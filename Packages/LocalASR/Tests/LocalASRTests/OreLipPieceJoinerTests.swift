import DictationCore
import Foundation
import XCTest
@testable import LocalASR

/// Unit tests for `OreLipPieceJoiner` on a made-up reader and a made-up ear,
/// plus a synthetic-GGUF end-to-end test of the real `OreAdapter` inner-step
/// bridge (`ore_session_joint_*`, `ore_session_pred_step`, `ore_session_joint_eval`)
/// and `OreLipsReader` (macOS). Runs offline with zero real weights or camera.
final class OreLipPieceJoinerTests: XCTestCase {
    // MARK: - Test helpers

    private actor TestGate {
        private var opened = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func pass() async {
            if opened { return }
            await withCheckedContinuation { waiters.append($0) }
        }

        func open() {
            opened = true
            let pending = waiters
            waiters.removeAll()
            for waiter in pending { waiter.resume() }
        }
    }

    /// Made-up lip reader conforming to `LipVisualReading` (`LipDecoding` +
    /// `LipWordScoring` + incremental `begin`/`feed`/`finish`).
    private final class FakeVisualReader: LipVisualReading, @unchecked Sendable {
        typealias Prefix = [String]

        private let lock = NSLock()
        private let vocab: [String]
        private let stepLogP: [[Int]: [Double]]
        private let defaultLogP: [Double]
        private let wordScores: [String: Double]
        private let endScores: [String: Double]
        private let defaultWordScore: Double
        private let defaultEndScore: Double

        private var ready: Bool
        private var failBegin = false
        private var failFeed = false
        private var failFinish = false
        private var failEncode = false
        private var encodeDelay: Duration?
        private var finishDelay: Duration?
        private var encodeGate: TestGate?
        private var ignoreCancellationOnGate = false

        private var streamingFrames = 0
        private var encodedFrames = 0
        private var nodes: [[Int]] = []
        private var aborted = false

        private var _isReadyCalls = 0
        private var _beginCalls = 0
        private var _feedCalls = 0
        private var _fedFramesTotal = 0
        private var _finishCalls = 0
        private var _encodeCalls = 0
        private var _cancelCalls = 0
        private var _restCalls = 0

        static func defaultCatReader(ready: Bool = true) -> FakeVisualReader {
            let vocab = [
                "<pad>", "<s>", "</s>", "<unk>",
                "\u{2581}the", "\u{2581}cat", "\u{2581}bat", "\u{2581}sat",
                "\u{2581}hat", "\u{2581}mat",
            ]
            func lp(_ overrides: [Int: Double]) -> [Double] {
                var v = Array(repeating: -10.0, count: vocab.count)
                for (k, val) in overrides { v[k] = val }
                return v
            }
            let steps: [[Int]: [Double]] = [
                []: lp([4: -0.2]),
                [4]: lp([5: -0.2, 6: -2.0]),
                [4, 5]: lp([7: -0.2]),
                [4, 6]: lp([7: -0.2]),
                [4, 5, 7]: lp([2: -0.1]),
                [4, 6, 7]: lp([2: -0.1]),
            ]
            return FakeVisualReader(
                vocab: vocab,
                stepLogP: steps,
                defaultLogP: lp([2: -0.5]),
                wordScores: [
                    "|the": -0.3,
                    "the|cat": -0.4,
                    "the|bat": -3.5,
                    "the cat|sat": -0.3,
                    "the bat|sat": -0.3,
                    "the|hat": -0.4,
                    "the hat|sat": -0.3,
                ],
                endScores: [
                    "the cat sat": -0.2,
                    "the bat sat": -0.2,
                    "the hat sat": -0.2,
                ],
                ready: ready
            )
        }

        init(
            vocab: [String],
            stepLogP: [[Int]: [Double]],
            defaultLogP: [Double],
            wordScores: [String: Double],
            endScores: [String: Double],
            defaultWordScore: Double = -5.0,
            defaultEndScore: Double = -1.0,
            ready: Bool = true
        ) {
            self.vocab = vocab
            self.stepLogP = stepLogP
            self.defaultLogP = defaultLogP
            self.wordScores = wordScores
            self.endScores = endScores
            self.defaultWordScore = defaultWordScore
            self.defaultEndScore = defaultEndScore
            self.ready = ready
        }

        var isReadyCalls: Int { lock.withLock { _isReadyCalls } }
        var beginCalls: Int { lock.withLock { _beginCalls } }
        var feedCalls: Int { lock.withLock { _feedCalls } }
        var fedFramesTotal: Int { lock.withLock { _fedFramesTotal } }
        var finishCalls: Int { lock.withLock { _finishCalls } }
        var encodeCalls: Int { lock.withLock { _encodeCalls } }
        var cancelCalls: Int { lock.withLock { _cancelCalls } }
        var restCalls: Int { lock.withLock { _restCalls } }

        func setReady(_ value: Bool) { lock.withLock { ready = value } }
        func setEncodeDelay(_ delay: Duration?) { lock.withLock { encodeDelay = delay } }
        func setFinishDelay(_ delay: Duration?) { lock.withLock { finishDelay = delay } }
        func setEncodeGate(_ gate: TestGate?, ignoreCancellation: Bool = false) {
            lock.withLock {
                encodeGate = gate
                ignoreCancellationOnGate = ignoreCancellation
            }
        }
        func setFailures(begin: Bool = false, feed: Bool = false, finish: Bool = false, encode: Bool = false) {
            lock.withLock {
                failBegin = begin
                failFeed = feed
                failFinish = finish
                failEncode = encode
            }
        }

        func isReady() async -> Bool {
            lock.withLock {
                _isReadyCalls += 1
                return ready
            }
        }

        func begin() async -> Bool {
            lock.withLock {
                _beginCalls += 1
                aborted = false
                streamingFrames = 0
                encodedFrames = 0
                nodes = []
                return !failBegin
            }
        }

        func feed(lip: [UInt8], face: [UInt8], frameCount: Int) async -> Bool {
            let expected = frameCount * LipCropSequence.pixelsPerFrame
            guard frameCount >= 0, lip.count == expected, face.count == expected else { return false }
            return lock.withLock {
                _feedCalls += 1
                if failFeed || aborted { return false }
                streamingFrames += frameCount
                _fedFramesTotal += frameCount
                return true
            }
        }

        func finish(within deadline: Duration?) async -> Bool {
            if let deadline, deadline <= .zero { return false }
            let delay: Duration? = lock.withLock {
                _finishCalls += 1
                return finishDelay
            }
            if let delay {
                try? await Task.sleep(for: delay)
            }
            return lock.withLock {
                if failFinish || aborted || streamingFrames <= 0 { return false }
                encodedFrames = streamingFrames
                return true
            }
        }

        func encode(_ crops: LipCropSequence, within deadline: Duration?) async -> Bool {
            guard crops.isValid else { return false }
            if let deadline, deadline <= .zero { return false }
            let (delay, gate, ignoreCancel): (Duration?, TestGate?, Bool) = lock.withLock {
                _encodeCalls += 1
                aborted = false
                encodedFrames = 0
                nodes = []
                return (encodeDelay, encodeGate, ignoreCancellationOnGate)
            }
            if let gate {
                if ignoreCancel {
                    await gate.pass()
                } else {
                    await gate.pass()
                    if Task.isCancelled { return false }
                }
            }
            if let delay {
                try? await Task.sleep(for: delay)
            }
            return lock.withLock {
                if failEncode || aborted { return false }
                encodedFrames = crops.frameCount
                return true
            }
        }

        var frameCount: Int { lock.withLock { encodedFrames } }

        func cancelCurrentTake() {
            lock.withLock {
                _cancelCalls += 1
                aborted = true
            }
        }

        func rest() {
            lock.withLock {
                _restCalls += 1
                aborted = true
                encodedFrames = 0
                streamingFrames = 0
                nodes = []
            }
        }

        // MARK: LipJoin.LipDecoding

        var vocabSize: Int { vocab.count }

        func reset() {
            lock.withLock { nodes = [] }
        }

        func step(parentNode: Int, token: Int) -> (node: Int, logProbs: [Double]) {
            lock.withLock {
                guard !aborted, encodedFrames > 0 else { return (-1, []) }
                let seq: [Int]
                if parentNode < 0 {
                    seq = []
                } else if parentNode < nodes.count {
                    seq = nodes[parentNode] + [token]
                } else {
                    return (-1, [])
                }
                let id = nodes.count
                nodes.append(seq)
                return (id, stepLogP[seq] ?? defaultLogP)
            }
        }

        func piece(_ id: Int) -> String {
            guard id >= 0, id < vocab.count else { return "" }
            return vocab[id]
        }

        // MARK: LipJoin.LipWordScoring

        var initialPrefix: [String] { [] }

        func word(after prefix: [String], word: String) -> (score: Double, next: [String]) {
            let key = prefix.joined(separator: " ") + "|" + word
            return (wordScores[key] ?? defaultWordScore, prefix + [word])
        }

        func end(after prefix: [String]) -> Double {
            endScores[prefix.joined(separator: " ")] ?? defaultEndScore
        }
    }

    /// Made-up ear context conforming to `LipEarJointContext`.
    private final class FakeEarContext: LipEarJointContext, @unchecked Sendable {
        typealias State = Int
        typealias Prediction = [Double]

        let pieces: [LipJoin.Piece]
        let blankToken: Int
        let durations: [Int]
        let frames: [[Double]]
        let usedVoiceLock: Bool
        let pieceIndex: LipJoin.AcousticIndex
        private let zeroPred: [Double]
        private let shouldAbort: @Sendable () -> Bool
        private let onPieceCall: @Sendable () -> Void

        var frameCount: Int { frames.count }
        var tokenCount: Int { pieces.count }

        init(
            pieces: [LipJoin.Piece],
            blankToken: Int,
            durations: [Int],
            frames: [[Double]],
            usedVoiceLock: Bool,
            pieceIndex: LipJoin.AcousticIndex,
            shouldAbort: @escaping @Sendable () -> Bool,
            onPieceCall: @escaping @Sendable () -> Void
        ) {
            self.pieces = pieces
            self.blankToken = blankToken
            self.durations = durations
            self.frames = frames
            self.usedVoiceLock = usedVoiceLock
            self.pieceIndex = pieceIndex
            self.zeroPred = Array(repeating: 0.0, count: pieces.count + durations.count)
            self.shouldAbort = shouldAbort
            self.onPieceCall = onPieceCall
        }

        func piece(_ id: Int) -> LipJoin.Piece {
            onPieceCall()
            return pieces[id]
        }

        func step(state: Int?, lastToken: Int?) -> (state: Int, prediction: [Double]) {
            guard !shouldAbort() else { return (0, []) }
            return ((state ?? 0) + 1, zeroPred)
        }

        func joint(frameIndex: Int, predictions: [[Double]]) -> [[Double]] {
            guard !shouldAbort(), frameIndex >= 0, frameIndex < frames.count else { return [] }
            let e = frames[frameIndex]
            return predictions.map { p in
                guard p.count == e.count else { return [] }
                return zip(e, p).map(+)
            }
        }

        func text(for tokenIDs: [Int]) -> String {
            var out = ""
            for id in tokenIDs {
                let p = pieces[id]
                if p.startsWord && !out.isEmpty { out += " " }
                out += p.text
            }
            return out
        }
    }

    /// Made-up acoustic ear provider conforming to `LipAcousticProviding`.
    private final class FakeAcousticProvider: LipAcousticProviding, @unchecked Sendable {
        typealias Context = FakeEarContext

        private struct IndexSource: LipJoin.AcousticScoring {
            let pieces: [LipJoin.Piece]
            let blankToken: Int
            let durations: [Int]
            var tokenCount: Int { pieces.count }
            func piece(_ id: Int) -> LipJoin.Piece { pieces[id] }
            func step(state: Int?, lastToken: Int?) -> (state: Int, prediction: Int) { (0, 0) }
            func joint(frameIndex: Int, predictions: [Int]) -> [[Double]] { [] }
            func text(for tokenIDs: [Int]) -> String { "" }
        }

        private let lock = NSLock()
        private let pieces: [LipJoin.Piece]
        private let blankToken = 0
        private let durations = [0, 1, 2, 3, 4]
        private let cachedIndex: LipJoin.AcousticIndex

        private var unconditionedFrames: [[Double]]
        private var voiceLockFrames: [[Double]]
        private var ready: Bool
        private var grantsVoiceLock: Bool
        private var prepareDelay: Duration?
        private var prepareGate: TestGate?
        private var failPrepare = false

        private var _prepareCalls = 0
        private var _requireVoiceLockFlags: [Bool] = []
        private var _pieceCallsDuringJoin = 0
        private var _abortCallbacks: [@Sendable () -> Bool] = []

        static func defaultBatVsCatEar(
            ready: Bool = true,
            grantsVoiceLock: Bool = true
        ) -> FakeAcousticProvider {
            let pieces: [LipJoin.Piece] = [
                .init(text: "<blk>", startsWord: false),  // 0
                .init(text: "<unk>", startsWord: true),   // 1
                .init(text: "the", startsWord: true),     // 2
                .init(text: "cat", startsWord: true),     // 3
                .init(text: "bat", startsWord: true),     // 4
                .init(text: "sat", startsWord: true),     // 5
                .init(text: "hat", startsWord: true),     // 6
            ]
            func frame(_ logits: [Int: Double]) -> [Double] {
                var v = Array(repeating: -8.0, count: pieces.count) + [-4.0, 0.0, -3.5, -5.0, -6.0]
                for (k, val) in logits { v[k] = val }
                return v
            }
            // Unconditioned pass prefers "the bat sat" (slightly over "cat").
            let uncond = [
                frame([0: -2.0, 2: 2.0]),
                frame([0: -2.0, 4: 1.8, 3: 1.3]),
                frame([0: -2.0, 5: 2.0]),
            ]
            // Voice Lock pass hears "the hat sat" (distinct from unconditioned "bat"!).
            let locked = [
                frame([0: -2.0, 2: 2.0]),
                frame([0: -2.0, 6: 1.9, 4: 1.0]),
                frame([0: -2.0, 5: 2.0]),
            ]
            return FakeAcousticProvider(
                pieces: pieces,
                unconditionedFrames: uncond,
                voiceLockFrames: locked,
                ready: ready,
                grantsVoiceLock: grantsVoiceLock
            )
        }

        init(
            pieces: [LipJoin.Piece],
            unconditionedFrames: [[Double]],
            voiceLockFrames: [[Double]],
            ready: Bool = true,
            grantsVoiceLock: Bool = true
        ) {
            self.pieces = pieces
            self.unconditionedFrames = unconditionedFrames
            self.voiceLockFrames = voiceLockFrames
            self.ready = ready
            self.grantsVoiceLock = grantsVoiceLock
            self.cachedIndex = LipJoin.AcousticIndex(
                ear: IndexSource(pieces: pieces, blankToken: 0, durations: [0, 1, 2, 3, 4])
            )
        }

        var prepareCalls: Int { lock.withLock { _prepareCalls } }
        var requireVoiceLockFlags: [Bool] { lock.withLock { _requireVoiceLockFlags } }
        var pieceCallsDuringJoin: Int { lock.withLock { _pieceCallsDuringJoin } }
        var latestAbortTripped: Bool { lock.withLock { _abortCallbacks.last?() ?? false } }
        var firstAbortTripped: Bool { lock.withLock { _abortCallbacks.first?() ?? false } }

        func setReady(_ value: Bool) { lock.withLock { ready = value } }
        func setGrantsVoiceLock(_ value: Bool) { lock.withLock { grantsVoiceLock = value } }
        func setPrepareDelay(_ delay: Duration?) { lock.withLock { prepareDelay = delay } }
        func setPrepareGate(_ gate: TestGate?) { lock.withLock { prepareGate = gate } }
        func setFailPrepare(_ value: Bool) { lock.withLock { failPrepare = value } }

        var isReady: Bool { lock.withLock { ready } }

        func prepareJointContext(
            samples: [Float],
            requireVoiceLock: Bool,
            shouldAbort: @escaping @Sendable () -> Bool
        ) async throws -> FakeEarContext? {
            let (delay, gate, shouldFail, grants, frames): (Duration?, TestGate?, Bool, Bool, [[Double]]) = lock.withLock {
                _prepareCalls += 1
                _requireVoiceLockFlags.append(requireVoiceLock)
                _abortCallbacks.append(shouldAbort)
                let chosen = (requireVoiceLock && grantsVoiceLock) ? voiceLockFrames : unconditionedFrames
                return (prepareDelay, prepareGate, failPrepare, grantsVoiceLock, chosen)
            }
            if let gate {
                await gate.pass()
            }
            if let delay {
                try? await Task.sleep(for: delay)
            }
            if shouldFail || shouldAbort() { return nil }
            return FakeEarContext(
                pieces: pieces,
                blankToken: blankToken,
                durations: durations,
                frames: frames,
                usedVoiceLock: requireVoiceLock && grants,
                pieceIndex: cachedIndex,
                shouldAbort: shouldAbort,
                onPieceCall: { [weak self] in
                    self?.lock.withLock { self?._pieceCallsDuringJoin += 1 }
                }
            )
        }
    }

    private func makeCrops(frameCount: Int, firstTimestamp: Double = 0.0, pixel: UInt8 = 42) -> LipCropSequence {
        let pixels = frameCount * LipCropSequence.pixelsPerFrame
        return LipCropSequence(
            frameCount: frameCount,
            lip: [UInt8](repeating: pixel, count: pixels),
            face: [UInt8](repeating: pixel, count: pixels),
            faceSeen: [Bool](repeating: true, count: frameCount),
            firstFrameTimestamp: firstTimestamp
        )
    }

    private func makeCut(at timestamp: Double, seen: Bool = true, pixel: UInt8 = 42) -> LipCutFrame {
        guard seen else { return .unseen(at: timestamp) }
        return LipCutFrame(
            timestampSeconds: timestamp,
            lip: [UInt8](repeating: pixel, count: LipCutFrame.pixelsPerCrop),
            face: [UInt8](repeating: pixel, count: LipCutFrame.pixelsPerCrop),
            faceSeen: true
        )
    }

    // MARK: - 1. End-to-end join with fixed weights & cached AcousticIndex

    func testJoinsMadeUpEarAndMadeUpReaderAndReusesCachedAcousticIndex() async throws {
        let reader = FakeVisualReader.defaultCatReader()
        let ear = FakeAcousticProvider.defaultBatVsCatEar()
        let joiner = OreLipPieceJoiner(reader: reader, ear: ear)

        let ready = await joiner.isReady
        XCTAssertTrue(ready)

        let request1 = LipPieceJoinRequest(
            samples: [Float](repeating: 0.1, count: 16_000),
            crops: makeCrops(frameCount: 6),
            todayText: "the bat sat",
            lipWeight: LipJoin.lipWeight,
            wordBonus: LipJoin.wordBonus,
            useVoiceLock: false,
            sessionID: DictationSessionID(),
            takeNumber: 1,
            deadline: .seconds(1)
        )
        let result1 = try await joiner.joinPiece(request1)
        XCTAssertEqual(result1, LipPieceJoinResult(joinedText: "the cat sat", lipsBest: "the cat sat"))
        XCTAssertEqual(reader.encodeCalls, 1)
        XCTAssertEqual(ear.prepareCalls, 1)
        XCTAssertEqual(ear.requireVoiceLockFlags, [false])

        // Second take reuses the precomputed AcousticIndex cleanly.
        let request2 = LipPieceJoinRequest(
            samples: [Float](repeating: 0.1, count: 16_000),
            crops: makeCrops(frameCount: 6),
            todayText: "the bat sat",
            useVoiceLock: false,
            sessionID: DictationSessionID(),
            takeNumber: 2,
            deadline: .seconds(1)
        )
        let result2 = try await joiner.joinPiece(request2)
        XCTAssertEqual(result2?.joinedText, "the cat sat")
        XCTAssertEqual(ear.prepareCalls, 2)
        // `LipJoin.choose` receives `earCtx.pieceIndex`, so it never rescans
        // all 6 non-blank pieces per take (only `write` touches emitted tokens).
        XCTAssertLessThanOrEqual(ear.pieceCallsDuringJoin, 10)
    }

    // MARK: - 2. Voice Lock rule: ear steps MUST come from Voice Lock pass

    func testVoiceLockUsesConditionedEarPassAndFailsClosedWhenUnconditioned() async throws {
        let reader = FakeVisualReader.defaultCatReader()
        let ear = FakeAcousticProvider.defaultBatVsCatEar(grantsVoiceLock: true)
        let joiner = OreLipPieceJoiner(reader: reader, ear: ear)

        // When Voice Lock is ON and the ear provides the Voice Lock pass ("hat"),
        // lattice joining scores the Voice Lock pass and returns "the hat sat".
        let lockedRequest = LipPieceJoinRequest(
            samples: [Float](repeating: 0.1, count: 16_000),
            crops: makeCrops(frameCount: 6),
            todayText: "the bat sat",
            useVoiceLock: true,
            sessionID: DictationSessionID(),
            takeNumber: 1,
            deadline: .seconds(1)
        )
        let lockedResult = try await joiner.joinPiece(lockedRequest)
        XCTAssertEqual(lockedResult?.joinedText, "the hat sat")
        XCTAssertEqual(ear.requireVoiceLockFlags, [true])

        // When Voice Lock is ON but the ear returns an unconditioned context
        // (`usedVoiceLock == false`), the adapter MUST fail closed (`nil`) so
        // today's text is kept instead of mixing unconditioned stranger audio.
        ear.setGrantsVoiceLock(false)
        let unconditionedLockedRequest = LipPieceJoinRequest(
            samples: [Float](repeating: 0.1, count: 16_000),
            crops: makeCrops(frameCount: 6),
            todayText: "the bat sat",
            useVoiceLock: true,
            sessionID: DictationSessionID(),
            takeNumber: 2,
            deadline: .seconds(1)
        )
        let refusedResult = try await joiner.joinPiece(unconditionedLockedRequest)
        XCTAssertNil(refusedResult, "must refuse unconditioned ear context when useVoiceLock is true")
    }

    // MARK: - 3. Pictures are read while the key is held (`begin` / `feed` / `finish`)

    func testPicturesAreReadWhileKeyIsHeldUsingBeginFeedFinishWithoutEncode() async throws {
        let reader = FakeVisualReader.defaultCatReader()
        let ear = FakeAcousticProvider.defaultBatVsCatEar()
        let joiner = OreLipPieceJoiner(reader: reader, ear: ear)
        let session = DictationSessionID()

        await joiner.beginTake(session: session)
        // Leading unseen frames (camera warming up) must NOT open/begin the reader yet.
        await joiner.feedCut(makeCut(at: 10.00, seen: false), session: session)
        await joiner.feedCut(makeCut(at: 10.04, seen: false), session: session)
        XCTAssertEqual(reader.beginCalls, 0, "unseen leading frames must not start reader")

        // First seen face arrives at t = 10.50 (simulating 0.5 s late camera):
        // reader begins and streams frames while the key is still held.
        for idx in 0..<8 {
            await joiner.feedCut(makeCut(at: 10.50 + Double(idx) / 25.0, seen: true), session: session)
        }
        XCTAssertEqual(reader.beginCalls, 1)
        XCTAssertGreaterThanOrEqual(reader.feedCalls, 7, "ConvNeXt feed must run while key is held")
        XCTAssertEqual(reader.encodeCalls, 0)

        // At key-up, LipVisibilityPlanner trims leading unseen frames so crops start at 10.50.
        let request = LipPieceJoinRequest(
            samples: [Float](repeating: 0.1, count: 16_000),
            crops: makeCrops(frameCount: 8, firstTimestamp: 10.50),
            todayText: "the bat sat",
            useVoiceLock: false,
            sessionID: session,
            takeNumber: 1,
            deadline: .seconds(1)
        )
        let result = try await joiner.joinPiece(request)
        XCTAssertEqual(result?.joinedText, "the cat sat")
        XCTAssertEqual(reader.finishCalls, 1, "must finish the already-streamed ConvNeXt work")
        XCTAssertEqual(reader.fedFramesTotal, 8, "all 8 frames fed incrementally")
        XCTAssertEqual(reader.encodeCalls, 0, "must not redundantly re-encode streamed frames")
    }

    func testTrimmedOrSecondLongTakePieceFallsBackCleanlyToEncode() async throws {
        let reader = FakeVisualReader.defaultCatReader()
        let ear = FakeAcousticProvider.defaultBatVsCatEar()
        let joiner = OreLipPieceJoiner(reader: reader, ear: ear)
        let session = DictationSessionID()

        await joiner.beginTake(session: session)
        for idx in 0..<10 {
            await joiner.feedCut(makeCut(at: 20.0 + Double(idx) / 25.0, seen: true), session: session)
        }

        // Sub-span starting 0.8 s later does not match streamed anchor -> falls back to encode.
        let trimmedRequest = LipPieceJoinRequest(
            samples: [Float](repeating: 0.1, count: 16_000),
            crops: makeCrops(frameCount: 6, firstTimestamp: 20.80),
            todayText: "the bat sat",
            useVoiceLock: false,
            sessionID: session,
            takeNumber: 1,
            deadline: .seconds(1)
        )
        let result = try await joiner.joinPiece(trimmedRequest)
        XCTAssertEqual(result?.joinedText, "the cat sat")
        XCTAssertEqual(reader.finishCalls, 0)
        XCTAssertEqual(reader.encodeCalls, 1)
    }

    // MARK: - 4. One take never waits for another

    func testSecondTakeNeverWaitsBehindWedgedFirstTake() async throws {
        let reader = FakeVisualReader.defaultCatReader()
        let ear = FakeAcousticProvider.defaultBatVsCatEar()
        let joiner = OreLipPieceJoiner(reader: reader, ear: ear)

        let take1Gate = TestGate()
        reader.setEncodeGate(take1Gate, ignoreCancellation: true)

        let session1 = DictationSessionID()
        let req1 = LipPieceJoinRequest(
            samples: [Float](repeating: 0.1, count: 16_000),
            crops: makeCrops(frameCount: 6),
            todayText: "the bat sat",
            useVoiceLock: false,
            sessionID: session1,
            takeNumber: 1,
            deadline: .seconds(5)
        )
        let take1Task = Task { try await joiner.joinPiece(req1) }
        for _ in 0..<500 where reader.encodeCalls == 0 {
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertEqual(reader.encodeCalls, 1)

        // Release Take 2 immediately while Take 1 is still wedged on `take1Gate`.
        reader.setEncodeGate(nil)
        let startedTake2 = ContinuousClock.now
        let session2 = DictationSessionID()
        let req2 = LipPieceJoinRequest(
            samples: [Float](repeating: 0.1, count: 16_000),
            crops: makeCrops(frameCount: 6),
            todayText: "the bat sat",
            useVoiceLock: false,
            sessionID: session2,
            takeNumber: 2,
            deadline: .seconds(1)
        )
        let result2 = try await joiner.joinPiece(req2)
        let result1 = try await take1Task.value
        let elapsed = startedTake2.duration(to: .now)

        XCTAssertLessThan(elapsed, .milliseconds(500), "Take 2 must not wait for wedged Take 1")
        XCTAssertNil(result1, "superseded Take 1 must return nil (keep today's text)")
        XCTAssertEqual(result2?.joinedText, "the cat sat")
        XCTAssertGreaterThanOrEqual(reader.cancelCalls, 1)
        XCTAssertTrue(ear.firstAbortTripped)

        await take1Gate.open()
    }

    // MARK: - 5. Strict 1-second deadline (returns nil -> today's text)

    func testDeadlineTimeoutAbortsReaderAndEarAndReturnsNilWithinBudget() async throws {
        let reader = FakeVisualReader.defaultCatReader()
        let ear = FakeAcousticProvider.defaultBatVsCatEar()
        reader.setEncodeDelay(.seconds(5))
        ear.setPrepareDelay(.seconds(5))
        let joiner = OreLipPieceJoiner(reader: reader, ear: ear)

        let started = ContinuousClock.now
        let request = LipPieceJoinRequest(
            samples: [Float](repeating: 0.1, count: 16_000),
            crops: makeCrops(frameCount: 6),
            todayText: "the bat sat",
            useVoiceLock: false,
            sessionID: DictationSessionID(),
            takeNumber: 1,
            deadline: .milliseconds(80)
        )
        let result = try await joiner.joinPiece(request)
        let elapsed = started.duration(to: .now)

        XCTAssertNil(result, "timed-out join must return nil so today's text is kept")
        XCTAssertLessThan(elapsed, .milliseconds(500), "must return promptly after deadline")
        XCTAssertGreaterThanOrEqual(reader.cancelCalls, 1, "timeout must abort reader")
        XCTAssertTrue(ear.latestAbortTripped, "timeout must abort ear")
    }

    // MARK: - 6. Readiness, cancelTake, rest, and fail-closed edge cases

    func testReadinessCancelTakeRestAndInvalidInputsFailClosedWithoutLoading() async throws {
        let reader = FakeVisualReader.defaultCatReader(ready: false)
        let ear = FakeAcousticProvider.defaultBatVsCatEar(ready: true)
        let joiner = OreLipPieceJoiner(reader: reader, ear: ear)

        let notReadyReader = await joiner.isReady
        XCTAssertFalse(notReadyReader)
        XCTAssertEqual(reader.beginCalls, 0)
        XCTAssertEqual(reader.encodeCalls, 0)
        XCTAssertEqual(ear.prepareCalls, 0)

        reader.setReady(true)
        ear.setReady(false)
        let notReadyEar = await joiner.isReady
        XCTAssertFalse(notReadyEar)
        ear.setReady(true)

        // Zero deadline, empty samples, invalid crops all return nil without touching reader/ear.
        let zeroDeadline = try await joiner.joinPiece(LipPieceJoinRequest(
            samples: [Float](repeating: 0.1, count: 100),
            crops: makeCrops(frameCount: 2),
            todayText: "bat",
            deadline: .zero
        ))
        XCTAssertNil(zeroDeadline)

        let emptyAudio = try await joiner.joinPiece(LipPieceJoinRequest(
            samples: [],
            crops: makeCrops(frameCount: 2),
            todayText: "bat"
        ))
        XCTAssertNil(emptyAudio)

        let invalidCrops = LipCropSequence(
            frameCount: 1,
            lip: [],
            face: [],
            faceSeen: [false],
            firstFrameTimestamp: 0
        )
        let badCropRes = try await joiner.joinPiece(LipPieceJoinRequest(
            samples: [Float](repeating: 0.1, count: 100),
            crops: invalidCrops,
            todayText: "bat"
        ))
        XCTAssertNil(badCropRes)
        XCTAssertEqual(reader.encodeCalls, 0)
        XCTAssertEqual(ear.prepareCalls, 0)

        // cancelTake on an active streamed session aborts reader cleanly.
        let s = DictationSessionID()
        await joiner.beginTake(session: s)
        await joiner.feedCut(makeCut(at: 1.0, seen: true), session: s)
        await joiner.cancelTake(session: s)
        XCTAssertGreaterThanOrEqual(reader.cancelCalls, 1)

        // rest() forwards cleanly to reader.rest().
        joiner.rest()
        XCTAssertGreaterThanOrEqual(reader.restCalls, 1)
    }

    // MARK: - 7. Real OreAdapter + LocalTranscriber + OreLipsReader seam (macOS synthetic GGUFs)

    #if os(macOS)
    func testRealOreAdapterInnerStepsAndOreLipsReaderEndToEndWithSyntheticGGUFs() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "ore-lip-joiner-e2e-\(UUID().uuidString)", directoryHint: .isDirectory)
        let earDir = root.appending(path: "ear", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: earDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let earModelURL = earDir.appending(path: "tiny-ts-parakeet.gguf", directoryHint: .notDirectory)
        try Self.writeSyntheticTSParakeetGGUF(to: earModelURL)
        let lipsModelURL = root.appending(path: "tiny-flare-lips.gguf", directoryHint: .notDirectory)
        try Self.writeSyntheticFlareGGUF(to: lipsModelURL)
        let lipsPath = try XCTUnwrap(LipReadingPolicy.LocalModelPath(lipsModelURL.path))

        let ore = OreAdapter(threadCount: 1, gpuEnabled: false)
        let transcriber = LocalTranscriber(engine: ore)
        try await transcriber.prepare(modelDirectory: earDir)

        let clip: [Float] = (0..<16_000).map { i in
            let t = Float(i) / 16_000.0
            let env = 0.5 + 0.5 * sin(2.0 * Float.pi * 3.0 * t)
            let carrier = 0.15 * sin(2.0 * Float.pi * 180.0 * t)
                + 0.10 * sin(2.0 * Float.pi * 430.0 * t)
                + 0.08 * cos(2.0 * Float.pi * 910.0 * t)
                + 0.05 * sin(2.0 * Float.pi * 1_750.0 * t)
            return env * carrier
        }
        let owner = [Float](repeating: 1.0 / 16.0, count: OreSpeakerEngine.embeddingDimension)
        var fddt = [Float](repeating: 0, count: 13 * 4)
        fddt[0] = 1.0
        fddt[3] = 1.0
        let cond = try XCTUnwrap(SpeakerConditioning(ownerEmbedding: owner, fddt: fddt))

        // 1. Run today's Voice-Lock-conditioned take through LocalTranscriber -> OreAdapter.
        let today = try await transcriber.transcribeTimed(
            samples: clip,
            speakerConditioning: cond,
            marks: true,
            shouldYield: { false }
        )
        XCTAssertTrue(today.usedSpeakerConditioning)

        // 2. Cache-only probe with Voice Lock ON hits the cached Voice Lock projection
        //    without running a redundant `ore_run`.
        let cachedLocked = await transcriber.prepareLipJointContext(
            samples: clip,
            speakerConditioning: nil,
            requireVoiceLock: true,
            cacheOnly: true
        )
        let lockedCtx = try XCTUnwrap(cachedLocked)
        XCTAssertTrue(lockedCtx.usedVoiceLock)
        XCTAssertGreaterThan(lockedCtx.frameCount, 0)
        XCTAssertEqual(lockedCtx.tokenCount, 3)
        XCTAssertEqual(lockedCtx.blankToken, 2)
        XCTAssertEqual(lockedCtx.piece(0), LipJoin.Piece(text: "hello", startsWord: true))
        XCTAssertEqual(lockedCtx.piece(1), LipJoin.Piece(text: "world", startsWord: true))

        // 3. Cache-only probe with Voice Lock OFF must NOT reuse the Voice Lock projection.
        let mismatchedCache = await transcriber.prepareLipJointContext(
            samples: clip,
            speakerConditioning: nil,
            requireVoiceLock: false,
            cacheOnly: true
        )
        XCTAssertNil(mismatchedCache)

        // 4. Sub-piece with Voice Lock ON and nil SpeakerConditioning MUST fail closed.
        let subClip = Array(clip.prefix(12_000))
        let missingCond = await transcriber.prepareLipJointContext(
            samples: subClip,
            speakerConditioning: nil,
            requireVoiceLock: true,
            cacheOnly: false
        )
        XCTAssertNil(missingCond)

        // 5. Sub-piece with Voice Lock ON and valid SpeakerConditioning succeeds and
        //    carries `usedVoiceLock == true`.
        let freshLocked = await transcriber.prepareLipJointContext(
            samples: subClip,
            speakerConditioning: cond.sliced(startSample: 0, endSample: subClip.count),
            requireVoiceLock: true,
            cacheOnly: false
        )
        let freshCtx = try XCTUnwrap(freshLocked)
        XCTAssertTrue(freshCtx.usedVoiceLock)
        XCTAssertGreaterThan(freshCtx.frameCount, 0)
        XCTAssertEqual(freshCtx.pieceIndex, lockedCtx.pieceIndex)

        // 6. Real `makeOreLipPieceJoiner` factory + readiness do not eagerly map
        //    the lip GGUF, and streaming `beginTake` -> `feedCut` -> `joinPiece`
        //    runs cleanly.
        let factoryJoiner = makeOreLipPieceJoiner(
            modelPath: lipsPath,
            transcriber: transcriber,
            speakerConditioning: { samples in
                cond.sliced(startSample: 0, endSample: samples.count)
            }
        )
        let factoryReady = await factoryJoiner.isReady
        XCTAssertTrue(factoryReady)
        (factoryJoiner as? any LipPieceJoinerResting)?.rest()

        let realReader = OreLipsReader(modelPath: lipsPath)
        let realEar = LocalTranscriberLipEar(
            transcriber: transcriber,
            speakerConditioning: { samples in
                cond.sliced(startSample: 0, endSample: samples.count)
            }
        )
        let realJoiner = OreLipPieceJoiner(reader: realReader, ear: realEar)
        let ready = await realJoiner.isReady
        let loadedBefore = await realReader.isLoaded()
        XCTAssertTrue(ready)
        XCTAssertFalse(loadedBefore, "isReady must not eagerly map the lip GGUF")

        // Re-run today's take so cache is warm for the full clip, then stream 4 frames.
        _ = try await transcriber.transcribeTimed(
            samples: clip,
            speakerConditioning: cond,
            marks: true,
            shouldYield: { false }
        )
        let session = DictationSessionID()
        await realJoiner.beginTake(session: session)
        for i in 0..<4 {
            await realJoiner.feedCut(makeCut(at: Double(i) / 25.0, seen: true, pixel: UInt8(20 + i * 10)), session: session)
        }
        let e2eResult = try await realJoiner.joinPiece(LipPieceJoinRequest(
            samples: clip,
            crops: makeCrops(frameCount: 4, firstTimestamp: 0.0, pixel: 20),
            todayText: today.text,
            useVoiceLock: true,
            sessionID: session,
            takeNumber: 1,
            deadline: .seconds(5)
        ))
        // Tiny random weights may emit "hello" or empty slots; either way no crash,
        // and if non-nil the joined text must be clean UTF-8 without special markers.
        if let e2eResult {
            XCTAssertFalse(e2eResult.joinedText.isEmpty)
            XCTAssertFalse(e2eResult.joinedText.contains("<"))
        }

        realJoiner.rest()
        let loadedAfterRest = await realReader.isLoaded()
        XCTAssertFalse(loadedAfterRest)
        await transcriber.unload()
    }

    private static func writeSyntheticTSParakeetGGUF(to url: URL) throws {
        let D: UInt64 = 32, DFF: UInt64 = 64, C: UInt64 = 32, NMELS: UInt64 = 8, KK: UInt64 = 3
        let PH: UInt64 = 8, JH: UInt64 = 8, NVOCAB: UInt64 = 3, NDUR: UInt64 = 2
        let JN: UInt64 = NVOCAB + NDUR, FILM_R: UInt64 = 4

        func putU32(_ buf: inout Data, _ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { buf.append(contentsOf: $0) }
        }
        func putI32(_ buf: inout Data, _ v: Int32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { buf.append(contentsOf: $0) }
        }
        func putU64(_ buf: inout Data, _ v: UInt64) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { buf.append(contentsOf: $0) }
        }
        func putF32(_ buf: inout Data, _ v: Float) { putU32(&buf, v.bitPattern) }
        func putStr(_ buf: inout Data, _ s: String) {
            let bytes = Data(s.utf8)
            putU64(&buf, UInt64(bytes.count))
            buf.append(bytes)
        }
        func kvU32(_ b: inout Data, _ k: String, _ v: UInt32) { putStr(&b, k); putU32(&b, 4); putU32(&b, v) }
        func kvI32(_ b: inout Data, _ k: String, _ v: Int32) { putStr(&b, k); putU32(&b, 5); putI32(&b, v) }
        func kvF32(_ b: inout Data, _ k: String, _ v: Float) { putStr(&b, k); putU32(&b, 6); putF32(&b, v) }
        func kvBool(_ b: inout Data, _ k: String, _ v: Bool) { putStr(&b, k); putU32(&b, 7); b.append(v ? 1 : 0) }
        func kvStr(_ b: inout Data, _ k: String, _ v: String) { putStr(&b, k); putU32(&b, 8); putStr(&b, v) }

        var kv = Data()
        var nKV: UInt64 = 0
        kvStr(&kv, "general.architecture", "parakeet"); nKV += 1
        kvStr(&kv, "stt.parakeet.head_kind", "tdt"); nKV += 1
        kvStr(&kv, "stt.parakeet.encoder.att_context_style", "regular"); nKV += 1
        kvStr(&kv, "stt.parakeet.encoder.conv_norm_type", "batch_norm"); nKV += 1
        kvStr(&kv, "stt.parakeet.joint.activation", "relu"); nKV += 1
        kvStr(&kv, "stt.frontend.type", "mel"); nKV += 1
        kvStr(&kv, "stt.frontend.window", "hann"); nKV += 1
        kvStr(&kv, "stt.frontend.normalize", "per_feature"); nKV += 1
        kvU32(&kv, "stt.parakeet.encoder.n_layers", 1); nKV += 1
        kvU32(&kv, "stt.parakeet.encoder.d_model", UInt32(D)); nKV += 1
        kvU32(&kv, "stt.parakeet.encoder.n_heads", 2); nKV += 1
        kvU32(&kv, "stt.parakeet.encoder.d_ff", UInt32(DFF)); nKV += 1
        kvU32(&kv, "stt.parakeet.encoder.conv_kernel", UInt32(KK)); nKV += 1
        kvU32(&kv, "stt.parakeet.encoder.subsampling_factor", 8); nKV += 1
        kvU32(&kv, "stt.parakeet.encoder.subsampling_channels", UInt32(C)); nKV += 1
        kvBool(&kv, "stt.parakeet.encoder.use_bias", false); nKV += 1
        kvBool(&kv, "stt.parakeet.encoder.xscaling", false); nKV += 1
        kvI32(&kv, "stt.parakeet.encoder.att_context_left", -1); nKV += 1
        kvI32(&kv, "stt.parakeet.encoder.att_context_right", -1); nKV += 1
        kvU32(&kv, "stt.parakeet.predictor.hidden", UInt32(PH)); nKV += 1
        kvU32(&kv, "stt.parakeet.predictor.n_layers", 1); nKV += 1
        kvU32(&kv, "stt.parakeet.predictor.vocab", UInt32(NVOCAB)); nKV += 1
        kvU32(&kv, "stt.parakeet.joint.hidden", UInt32(JH)); nKV += 1
        kvU32(&kv, "stt.parakeet.joint.num_extra_outputs", UInt32(NDUR)); nKV += 1
        kvU32(&kv, "tokenizer.ggml.blank_token_id", UInt32(NVOCAB - 1)); nKV += 1
        kvU32(&kv, "stt.frontend.num_mels", UInt32(NMELS)); nKV += 1
        kvU32(&kv, "stt.frontend.sample_rate", 16_000); nKV += 1
        kvU32(&kv, "stt.frontend.n_fft", 512); nKV += 1
        kvU32(&kv, "stt.frontend.win_length", 400); nKV += 1
        kvU32(&kv, "stt.frontend.hop_length", 160); nKV += 1
        kvF32(&kv, "stt.frontend.f_min", 0.0); nKV += 1
        kvF32(&kv, "stt.frontend.f_max", 8_000.0); nKV += 1
        kvF32(&kv, "stt.frontend.pre_emphasis", 0.97); nKV += 1
        kvF32(&kv, "stt.frontend.dither", 0.0); nKV += 1
        putStr(&kv, "stt.parakeet.tdt.durations")
        putU32(&kv, 9); putU32(&kv, 4); putU64(&kv, 2); putU32(&kv, 0); putU32(&kv, 1); nKV += 1
        putStr(&kv, "tokenizer.ggml.tokens")
        putU32(&kv, 9); putU32(&kv, 8); putU64(&kv, 3)
        putStr(&kv, "\u{2581}hello"); putStr(&kv, "\u{2581}world"); putStr(&kv, "<blk>"); nKV += 1
        kvU32(&kv, "openramble.ts.has_film", 1); nKV += 1
        kvU32(&kv, "openramble.ts.film_dim", 256); nKV += 1
        kvU32(&kv, "openramble.ts.film_rank", UInt32(FILM_R)); nKV += 1
        kvU32(&kv, "openramble.ts.has_fddt", 1); nKV += 1
        kvU32(&kv, "openramble.ts.fddt_dim", 4); nKV += 1

        var tensors: [(String, [UInt64], [Float])] = []
        func add(_ name: String, _ dims: [UInt64], _ values: [Float]) { tensors.append((name, dims, values)) }
        let d = Int(D), dff = Int(DFF), c = Int(C), kk = Int(KK)
        let ph = Int(PH), jh = Int(JH), nv = Int(NVOCAB), jn = Int(JN), fr = Int(FILM_R)
        let ones = { (n: Int) in [Float](repeating: 1.0, count: n) }
        let zeros = { (n: Int) in [Float](repeating: 0.0, count: n) }

        add("enc.pre_encode.conv.0.weight", [3, 3, 1, C], [Float](repeating: 0.05, count: 9 * c))
        add("enc.pre_encode.conv.0.bias", [C], zeros(c))
        add("enc.pre_encode.conv.2.weight", [3, 3, 1, C], [Float](repeating: 0.05, count: 9 * c))
        add("enc.pre_encode.conv.2.bias", [C], zeros(c))
        add("enc.pre_encode.conv.3.weight", [1, 1, C, C], [Float](repeating: 0.05, count: c * c))
        add("enc.pre_encode.conv.3.bias", [C], zeros(c))
        add("enc.pre_encode.conv.5.weight", [3, 3, 1, C], [Float](repeating: 0.05, count: 9 * c))
        add("enc.pre_encode.conv.5.bias", [C], zeros(c))
        add("enc.pre_encode.conv.6.weight", [1, 1, C, C], [Float](repeating: 0.05, count: c * c))
        add("enc.pre_encode.conv.6.bias", [C], zeros(c))
        add("enc.pre_encode.out.weight", [C * (NMELS / 8), D], [Float](repeating: 0.1, count: c * Int(NMELS / 8) * d))
        add("enc.pre_encode.out.bias", [D], zeros(d))

        add("enc.blocks.0.norm_ff1.weight", [D], ones(d))
        add("enc.blocks.0.norm_ff1.bias", [D], zeros(d))
        add("enc.blocks.0.ff1.linear1.weight", [D, DFF], [Float](repeating: 0.02, count: d * dff))
        add("enc.blocks.0.ff1.linear2.weight", [DFF, D], [Float](repeating: 0.02, count: dff * d))
        add("enc.blocks.0.norm_attn.weight", [D], ones(d))
        add("enc.blocks.0.norm_attn.bias", [D], zeros(d))
        add("enc.blocks.0.attn.linear_q.weight", [D, D], [Float](repeating: 0.02, count: d * d))
        add("enc.blocks.0.attn.linear_k.weight", [D, D], [Float](repeating: 0.02, count: d * d))
        add("enc.blocks.0.attn.linear_v.weight", [D, D], [Float](repeating: 0.02, count: d * d))
        add("enc.blocks.0.attn.linear_out.weight", [D, D], [Float](repeating: 0.02, count: d * d))
        add("enc.blocks.0.attn.linear_pos.weight", [D, D], [Float](repeating: 0.02, count: d * d))
        add("enc.blocks.0.attn.pos_bias_u", [D / 2, 2], zeros(d))
        add("enc.blocks.0.attn.pos_bias_v", [D / 2, 2], zeros(d))
        add("enc.blocks.0.norm_conv.weight", [D], ones(d))
        add("enc.blocks.0.norm_conv.bias", [D], zeros(d))
        add("enc.blocks.0.conv.pointwise1.weight", [1, D, 2 * D], [Float](repeating: 0.02, count: 2 * d * d))
        add("enc.blocks.0.conv.depthwise.weight", [KK, 1, D], [Float](repeating: 0.1, count: kk * d))
        add("enc.blocks.0.conv.bn.weight", [D], ones(d))
        add("enc.blocks.0.conv.bn.bias", [D], zeros(d))
        add("enc.blocks.0.conv.bn.running_mean", [D], zeros(d))
        add("enc.blocks.0.conv.bn.running_var", [D], ones(d))
        add("enc.blocks.0.conv.pointwise2.weight", [1, D, D], [Float](repeating: 0.02, count: d * d))
        add("enc.blocks.0.norm_ff2.weight", [D], ones(d))
        add("enc.blocks.0.norm_ff2.bias", [D], zeros(d))
        add("enc.blocks.0.ff2.linear1.weight", [D, DFF], [Float](repeating: 0.02, count: d * dff))
        add("enc.blocks.0.ff2.linear2.weight", [DFF, D], [Float](repeating: 0.02, count: dff * d))
        add("enc.blocks.0.norm_out.weight", [D], ones(d))
        add("enc.blocks.0.norm_out.bias", [D], zeros(d))

        add("enc.layers.0.spk_film.w1", [256, FILM_R], [Float](repeating: 0.25, count: 256 * fr))
        add("enc.layers.0.spk_film.b1", [FILM_R], ones(fr))
        add("enc.layers.0.spk_film.w2", [FILM_R, 2 * D], zeros(fr * 2 * d))
        add("enc.layers.0.spk_film.b2", [2 * D], zeros(2 * d))
        var fw = zeros(4 * 2 * d)
        fw[d * 4] = 20.0
        fw[(d + 1) * 4] = -20.0
        add("enc.layers.0.spk_fddt.w", [4, 2 * D], fw)
        add("enc.layers.0.spk_fddt.b", [2 * D], zeros(2 * d))

        add("pred.embed.weight", [PH, NVOCAB], zeros(ph * nv))
        add("pred.lstm.0.Wx", [PH, 4 * PH], zeros(4 * ph * ph))
        add("pred.lstm.0.Wh", [PH, 4 * PH], zeros(4 * ph * ph))
        add("pred.lstm.0.bias", [4 * PH], zeros(4 * ph))
        var jEncW = zeros(d * jh)
        jEncW[0] = 5.0
        add("joint.enc.weight", [D, JH], jEncW)
        add("joint.enc.bias", [JH], zeros(jh))
        add("joint.pred.weight", [PH, JH], zeros(ph * jh))
        add("joint.pred.bias", [JH], zeros(jh))
        var jOutW = zeros(jh * jn)
        jOutW[0] = 2.0
        add("joint.out.weight", [JH, JN], jOutW)
        var jOutB = zeros(jn)
        jOutB[0] = -10.0; jOutB[1] = -20.0; jOutB[2] = 0.0; jOutB[4] = 5.0
        add("joint.out.bias", [JN], jOutB)

        var header = Data("GGUF".utf8)
        putU32(&header, 3)
        putU64(&header, UInt64(tensors.count))
        putU64(&header, nKV)
        header.append(kv)

        var dataOff: UInt64 = 0
        for (name, dims, values) in tensors {
            putStr(&header, name)
            putU32(&header, UInt32(dims.count))
            for dim in dims { putU64(&header, dim) }
            putU32(&header, 0)
            putU64(&header, dataOff)
            let bytes = UInt64(values.count * 4)
            dataOff = (dataOff + bytes + 31) & ~31
        }
        let headerPad = (32 - (header.count % 32)) % 32
        if headerPad > 0 { header.append(Data(count: headerPad)) }

        var out = header
        for (_, _, values) in tensors {
            let start = out.count
            for v in values { putF32(&out, v) }
            let pad = (32 - ((out.count - start) % 32)) % 32
            if pad > 0 { out.append(Data(count: pad)) }
        }
        try out.write(to: url)
    }

    private static func writeSyntheticFlareGGUF(to url: URL) throws {
        let eyeC = [32, 32, 32, 64]
        let eyeK = [7, 7, 5, 3]
        let d = 64, ff = 128, kvDim = 32, convK = 5, vocab = 8

        var rng: UInt32 = 0x2468_ACE0
        func nextFloat(_ scale: Float, _ bias: Float) -> Float {
            rng = rng &* 1_664_525 &+ 1_013_904_223
            return bias + scale * (Float(rng >> 8) * (1.0 / 16_777_216.0) - 0.5)
        }

        var tensors: [(name: String, nIn: Int, nOut: Int, values: [Float])] = []
        func add(_ name: String, _ nIn: Int, _ nOut: Int, scale: Float = 0.05, bias: Float = 0.0) {
            let count = nIn * nOut
            var vals = [Float](repeating: 0, count: count)
            for i in 0..<count { vals[i] = nextFloat(scale, bias) }
            tensors.append((name, nIn, nOut, vals))
        }
        func addLin(_ p: String, _ n: String, _ nIn: Int, _ nOut: Int, hasBias: Bool) {
            add("\(p)\(n).weight", nIn, nOut, scale: 0.05)
            if hasBias { add("\(p)\(n).bias", nOut, 1, scale: 0.01) }
        }

        for prefix in ["face.", "lip."] {
            add("\(prefix)stem.weight", 80, eyeC[0], scale: 0.05)
            add("\(prefix)stem_norm.weight", eyeC[0], 1, scale: 0.05, bias: 1.0)
            add("\(prefix)stem_norm.bias", eyeC[0], 1, scale: 0.01)
            for st in 0..<4 {
                if st > 0 {
                    let prevC = eyeC[st - 1]
                    let dp = "\(prefix)down.\(st)."
                    add("\(dp)norm.weight", prevC, 1, scale: 0.05, bias: 1.0)
                    add("\(dp)norm.bias", prevC, 1, scale: 0.01)
                    addLin(dp, "conv", 4 * prevC, eyeC[st], hasBias: true)
                }
                for b in 0..<2 {
                    let bp = "\(prefix)stages.\(st).\(b)."
                    add("\(bp)dwconv.weight", eyeC[st], eyeK[st] * eyeK[st], scale: 0.05)
                    add("\(bp)dwconv.bias", eyeC[st], 1, scale: 0.01)
                    add("\(bp)norm.weight", eyeC[st], 1, scale: 0.05, bias: 1.0)
                    add("\(bp)norm.bias", eyeC[st], 1, scale: 0.01)
                    add("\(bp)gamma", eyeC[st], 1, scale: 0.05, bias: 0.2)
                    addLin(bp, "pwconv1", eyeC[st], 4 * eyeC[st], hasBias: true)
                    addLin(bp, "pwconv2", 4 * eyeC[st], eyeC[st], hasBias: true)
                }
            }
            add("\(prefix)norm.weight", d, 1, scale: 0.05, bias: 1.0)
            add("\(prefix)norm.bias", d, 1, scale: 0.01)
            addLin(prefix, "proj", d, d, hasBias: true)
        }

        add("layer_norm.weight", 3 * d, 1, scale: 0.05, bias: 1.0)
        add("layer_norm.bias", 3 * d, 1, scale: 0.01)
        addLin("", "post_extract_proj", 3 * d, d, hasBias: true)

        let ep = "enc.0."
        add("\(ep)input_layernorm1.weight", d, 1, scale: 0.05, bias: 1.0)
        add("\(ep)input_layernorm2.weight", d, 1, scale: 0.05, bias: 1.0)
        add("\(ep)input_layernorm3.weight", d, 1, scale: 0.05, bias: 1.0)
        add("\(ep)post_layernorm.weight", d, 1, scale: 0.05, bias: 1.0)
        add("\(ep)conv.net.0.weight", d, 1, scale: 0.05, bias: 1.0)
        add("\(ep)conv.net.6.weight", d, 1, scale: 0.05, bias: 1.0)
        add("\(ep)conv.net.4.conv.weight", d, convK, scale: 0.05)
        add("\(ep)conv.net.4.conv.bias", d, 1, scale: 0.01)
        addLin(ep, "conv.net.1", d, 2 * d, hasBias: true)
        addLin(ep, "conv.net.8", d, d, hasBias: true)
        addLin(ep, "self_attn.q_proj", d, d, hasBias: true)
        addLin(ep, "self_attn.k_proj", d, kvDim, hasBias: true)
        addLin(ep, "self_attn.v_proj", d, kvDim, hasBias: true)
        addLin(ep, "self_attn.o_proj", d, d, hasBias: false)
        addLin(ep, "mlp1.gate_proj", d, ff, hasBias: false)
        addLin(ep, "mlp1.up_proj", d, ff, hasBias: false)
        addLin(ep, "mlp1.down_proj", ff, d, hasBias: false)
        addLin(ep, "mlp2.gate_proj", d, ff, hasBias: false)
        addLin(ep, "mlp2.up_proj", d, ff, hasBias: false)
        addLin(ep, "mlp2.down_proj", ff, d, hasBias: false)

        let dp = "dec.0."
        for att in ["self_attn", "encoder_attn"] {
            addLin("\(dp)\(att).", "q_proj", d, d, hasBias: true)
            addLin("\(dp)\(att).", "k_proj", d, d, hasBias: true)
            addLin("\(dp)\(att).", "v_proj", d, d, hasBias: true)
            addLin("\(dp)\(att).", "out_proj", d, d, hasBias: true)
            add("\(dp)\(att)_layer_norm.weight", d, 1, scale: 0.05, bias: 1.0)
            add("\(dp)\(att)_layer_norm.bias", d, 1, scale: 0.01)
        }
        addLin(dp, "fc1", d, ff, hasBias: true)
        addLin(dp, "fc2", ff, d, hasBias: true)
        add("\(dp)final_layer_norm.weight", d, 1, scale: 0.05, bias: 1.0)
        add("\(dp)final_layer_norm.bias", d, 1, scale: 0.01)
        add("dec.layer_norm.weight", d, 1, scale: 0.05, bias: 1.0)
        add("dec.layer_norm.bias", d, 1, scale: 0.01)
        add("dec.embed_tokens.weight", d, vocab, scale: 0.2)

        var out = Data()
        func putU8(_ v: UInt8) { out.append(v) }
        func putU32(_ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { out.append(contentsOf: $0) }
        }
        func putU64(_ v: UInt64) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { out.append(contentsOf: $0) }
        }
        func putF32(_ v: Float) { putU32(v.bitPattern) }
        func putStr(_ s: String) {
            let bytes = Array(s.utf8)
            putU64(UInt64(bytes.count))
            out.append(contentsOf: bytes)
        }

        let symbols = ["<s>", "<pad>", "</s>", "<unk>", "\u{2581}", "\u{2581}hello", "\u{2581}world", "s"]
        let spmScores: [Float] = [0, 0, 0, 0, -4.0, -2.0, -2.2, -2.5]
        let spmTypes: [UInt32] = [3, 3, 3, 2, 1, 1, 1, 1]

        out.append(contentsOf: [0x47, 0x47, 0x55, 0x46])
        putU32(3)
        putU64(UInt64(tensors.count))
        putU64(16)
        putStr("general.architecture"); putU32(8); putStr("flare-lips")
        putStr("general.alignment");    putU32(4); putU32(64)
        putStr("flare.head_dim");       putU32(4); putU32(32)
        putStr("flare.dec_heads");      putU32(4); putU32(2)
        putStr("flare.dict.pieces"); putU32(9); putU32(8); putU64(UInt64(symbols.count))
        for s in symbols { putStr(s) }
        putStr("flare.spm.pieces"); putU32(9); putU32(8); putU64(UInt64(symbols.count))
        for s in symbols { putStr(s) }
        putStr("flare.spm.scores"); putU32(9); putU32(6); putU64(UInt64(spmScores.count))
        for sc in spmScores { putF32(sc) }
        putStr("flare.spm.types"); putU32(9); putU32(4); putU64(UInt64(spmTypes.count))
        for ty in spmTypes { putU32(ty) }
        putStr("flare.spm.model_type");                 putU32(4); putU32(1)
        putStr("flare.spm.unk_id");                     putU32(4); putU32(3)
        putStr("flare.spm.byte_fallback");              putU32(7); putU8(0)
        putStr("flare.spm.add_dummy_prefix");           putU32(7); putU8(1)
        putStr("flare.spm.remove_extra_whitespaces");   putU32(7); putU8(1)
        putStr("flare.spm.escape_whitespaces");         putU32(7); putU8(1)
        putStr("flare.spm.treat_whitespace_as_suffix"); putU32(7); putU8(0)
        putStr("flare.spm.normalizer_name");            putU32(8); putStr("nmt_nfkc")

        var offset: UInt64 = 0
        for t in tensors {
            putStr(t.name)
            putU32(t.nOut > 1 ? 2 : 1)
            putU64(UInt64(t.nIn))
            if t.nOut > 1 { putU64(UInt64(t.nOut)) }
            putU32(0)
            putU64(offset)
            let bytes = UInt64(t.values.count * 4)
            offset += (bytes + 63) / 64 * 64
        }
        let padHeader = (64 - (out.count % 64)) % 64
        if padHeader > 0 { out.append(contentsOf: [UInt8](repeating: 0, count: padHeader)) }
        for t in tensors {
            for v in t.values { putF32(v) }
            let pad = (64 - ((t.values.count * 4) % 64)) % 64
            if pad > 0 { out.append(contentsOf: [UInt8](repeating: 0, count: pad)) }
        }
        try out.write(to: url)
    }
    #endif
}
