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
        private var finishDelay: Duration?
        private var finishGate: TestGate?
        private var headerGate: TestGate?
        private var _headerReads = 0
        var headerReads: Int { lock.withLock { _headerReads } }
        private var answersLeft = Int.max

        private var take: DictationSessionID?
        private var stopped = false
        private var fed: [UInt8] = []
        private var encodedFrames = 0
        private var nodes: [[Int]] = []

        private var _begins: [DictationSessionID] = []
        private var _finishCalls = 0
        private var film = 0
        private var _turns: [Range<Int>] = []
        /// The stretches of a long film that were turned to, one after the other.
        var turns: [Range<Int>] { lock.withLock { _turns } }
        private var _decodes = 0
        var decodes: Int { lock.withLock { _decodes } }
        private var _cancelled: [DictationSessionID] = []
        private var _restCalls = 0
        private var _prepares = 0
        var prepares: Int { lock.withLock { _prepares } }
        func prepare() { lock.withLock { _prepares += 1 } }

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
                // Only the scripted endings above should favor </s>. Otherwise
                // stray prefixes fill the finished beam before "sat" can end.
                defaultLogP: lp([:]),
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

        /// The takes that started reading from their first picture.
        var begins: [DictationSessionID] { lock.withLock { _begins } }
        /// The first pixel of every picture given since the last `begin`.
        var fedPictures: [UInt8] { lock.withLock { fed } }
        var finishCalls: Int { lock.withLock { _finishCalls } }
        var cancelled: [DictationSessionID] { lock.withLock { _cancelled } }
        var restCalls: Int { lock.withLock { _restCalls } }

        func setReady(_ value: Bool) { lock.withLock { ready = value } }
        func setFinishDelay(_ delay: Duration?) { lock.withLock { finishDelay = delay } }
        func setFinishGate(_ gate: TestGate?) { lock.withLock { finishGate = gate } }
        /// The reader is gone after this many more answers, as when memory runs out.
        func leave(after answers: Int) { lock.withLock { answersLeft = answers } }

        func blockHeader(on gate: TestGate?) { lock.withLock { headerGate = gate } }

        func isReady() async -> Bool {
            let gate = lock.withLock {
                _headerReads += 1
                return headerGate
            }
            if let gate { await gate.pass() }
            return lock.withLock { ready }
        }

        func begin(_ take: DictationSessionID) async -> Bool {
            lock.withLock {
                _begins.append(take)
                self.take = take
                stopped = _cancelled.contains(take)
                fed = []
                encodedFrames = 0
                nodes = []
                return !stopped
            }
        }

        func feed(lip: [UInt8], face: [UInt8], frameCount: Int, for take: DictationSessionID) async -> Bool {
            let pixels = LipCropSequence.pixelsPerFrame
            guard frameCount > 0, lip.count == frameCount * pixels, face == lip else { return false }
            return lock.withLock {
                guard take == self.take, !stopped else { return false }
                fed += (0..<frameCount).map { lip[$0 * pixels] }
                return true
            }
        }

        func finish(_ take: DictationSessionID, within deadline: Duration?) async -> Bool {
            if let deadline, deadline <= .zero { return false }
            let (delay, gate, finished): (Duration?, TestGate?, Bool) = lock.withLock {
                _finishCalls += 1
                guard take == self.take, !stopped, !fed.isEmpty else { return (nil, nil, false) }
                encodedFrames = fed.count
                return (finishDelay, finishGate, true)
            }
            // Delay delivery of a successful finish, after the pictures were encoded.
            if let gate { await gate.pass() }
            if let delay { try? await Task.sleep(for: delay) }
            return finished
        }

        var frameCount: Int { lock.withLock { encodedFrames } }

        func finishFilm(_ take: DictationSessionID, within deadline: Duration?) async -> Bool {
            guard await finish(take, within: deadline) else { return false }
            lock.withLock { (film, encodedFrames) = (encodedFrames, 0) }
            return true
        }

        func turn(to pictures: Range<Int>, of take: DictationSessionID) -> Bool {
            lock.withLock {
                guard take == self.take, !stopped, !pictures.isEmpty, pictures.upperBound <= film else { return false }
                _turns.append(pictures)
                encodedFrames = pictures.count
                return true
            }
        }

        func cancel(_ take: DictationSessionID) {
            lock.withLock {
                _cancelled.append(take)
                if take == self.take { stopped = true }
            }
        }

        func rest() {
            lock.withLock {
                _restCalls += 1
                stopped = true
                fed = []
                encodedFrames = 0
                nodes = []
            }
        }

        /// Only under `lock`.
        private func answers() -> Bool {
            guard !stopped, encodedFrames > 0, answersLeft > 0 else { return false }
            answersLeft -= 1
            return true
        }

        // MARK: LipJoin.LipDecoding

        var vocabSize: Int { vocab.count }

        func reset() {
            lock.withLock {
                _decodes += 1
                nodes = []
            }
        }

        func step(parentNode: Int, token: Int) -> (node: Int, logProbs: [Double]) {
            lock.withLock {
                guard answers() else { return (-1, []) }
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
            guard lock.withLock({ answers() }) else { return (-.infinity, prefix) }
            let key = prefix.joined(separator: " ") + "|" + word
            return (wordScores[key] ?? defaultWordScore, prefix + [word])
        }

        func end(after prefix: [String]) -> Double {
            guard lock.withLock({ answers() }) else { return -.infinity }
            return endScores[prefix.joined(separator: " ")] ?? defaultEndScore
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

        /// What the engine heard in each of its runs, and whether through Voice Lock.
        private let runs: [UInt64: (frames: [[Double]], usedVoiceLock: Bool)]
        private var ready: Bool

        private var _asked: [UInt64] = []
        private var _pieceCallsDuringJoin = 0
        private var _abortCallbacks: [@Sendable () -> Bool] = []

        /// Run 1 was heard without Voice Lock, run 2 with it.
        static func defaultBatVsCatEar(ready: Bool = true) -> FakeAcousticProvider {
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
                pieces: pieces, runs: [1: (uncond, false), 2: (locked, true)], ready: ready
            )
        }

        init(
            pieces: [LipJoin.Piece], runs: [UInt64: (frames: [[Double]], usedVoiceLock: Bool)], ready: Bool = true
        ) {
            self.pieces = pieces
            self.runs = runs
            self.ready = ready
            self.cachedIndex = LipJoin.AcousticIndex(
                ear: IndexSource(pieces: pieces, blankToken: 0, durations: [0, 1, 2, 3, 4])
            )
        }

        /// The runs that were asked for.
        var asked: [UInt64] { lock.withLock { _asked } }
        var pieceCallsDuringJoin: Int { lock.withLock { _pieceCallsDuringJoin } }
        var latestAbortTripped: Bool { lock.withLock { _abortCallbacks.last }?() ?? false }
        var firstAbortTripped: Bool { lock.withLock { _abortCallbacks.first }?() ?? false }

        func setReady(_ value: Bool) { lock.withLock { ready = value } }

        var isReady: Bool { lock.withLock { ready } }

        func prepareJointContext(
            run: UInt64,
            seconds: Range<Double>?,
            shouldAbort: @escaping @Sendable () -> Bool
        ) async -> FakeEarContext? {
            lock.withLock {
                _asked.append(run)
                _abortCallbacks.append(shouldAbort)
            }
            guard let heard = runs[run], !shouldAbort() else { return nil }
            return FakeEarContext(
                pieces: pieces,
                blankToken: blankToken,
                durations: durations,
                frames: heard.frames,
                usedVoiceLock: heard.usedVoiceLock,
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

    private func makeRequest(
        _ take: DictationSessionID,
        run: UInt64 = 1,
        crops: LipCropSequence? = nil,
        useVoiceLock: Bool = false,
        deadline: Duration = .seconds(5)
    ) -> LipPieceJoinRequest {
        LipPieceJoinRequest(
            engineRun: run,
            crops: crops ?? makeCrops(frameCount: 6),
            todayText: "the bat sat",
            useVoiceLock: useVoiceLock,
            sessionID: take,
            deadline: deadline
        )
    }

    private func makeJoiner() -> (
        joiner: OreLipPieceJoiner<FakeVisualReader, FakeAcousticProvider>,
        reader: FakeVisualReader, ear: FakeAcousticProvider
    ) {
        let reader = FakeVisualReader.defaultCatReader()
        let ear = FakeAcousticProvider.defaultBatVsCatEar()
        return (OreLipPieceJoiner(reader: reader, ear: ear), reader, ear)
    }

    // MARK: - 1. End-to-end join with fixed weights & cached AcousticIndex

    func testJoinsMadeUpEarAndMadeUpReaderAndReusesCachedAcousticIndex() async throws {
        let (joiner, reader, ear) = makeJoiner()
        let ready = await joiner.isReady
        XCTAssertTrue(ready)

        let first = DictationSessionID()
        let result1 = try await joiner.joinPiece(makeRequest(first))
        XCTAssertEqual(result1, LipPieceJoinResult(joinedText: "the cat sat", lipsBest: "the cat sat"))
        XCTAssertEqual(reader.begins, [first])
        XCTAssertEqual(ear.asked, [1])

        // Second take reuses the precomputed AcousticIndex cleanly.
        let second = DictationSessionID()
        let result2 = try await joiner.joinPiece(makeRequest(second))
        XCTAssertEqual(result2?.joinedText, "the cat sat")
        XCTAssertEqual(reader.begins, [first, second])
        // `LipJoin.choose` receives `earCtx.pieceIndex`, so it never rescans
        // all 6 non-blank pieces per take (only `write` touches emitted tokens).
        XCTAssertLessThanOrEqual(ear.pieceCallsDuringJoin, 10)
    }

    // MARK: - 2. The ear is the run that today's text came from

    func testEarThatWasNotHeardTheWayTodaysTextWasIsRefused() async throws {
        let (joiner, _, ear) = makeJoiner()
        // Heard through Voice Lock it is "hat", without it "bat".
        let locked = try await joiner.joinPiece(makeRequest(DictationSessionID(), run: 2, useVoiceLock: true))
        XCTAssertEqual(locked?.joinedText, "the hat sat")
        XCTAssertEqual(locked?.lipsBest, "the cat sat", "Voice Lock changes only what the ear heard")

        let withoutTheLock = try await joiner.joinPiece(makeRequest(DictationSessionID(), run: 1, useVoiceLock: true))
        XCTAssertNil(withoutTheLock, "a stranger may be in it")
        let withTheLock = try await joiner.joinPiece(makeRequest(DictationSessionID(), run: 2, useVoiceLock: false))
        XCTAssertNil(withTheLock)
        let anotherRun = try await joiner.joinPiece(makeRequest(DictationSessionID(), run: 3))
        XCTAssertNil(anotherRun, "the engine has heard something else since")
        XCTAssertEqual(ear.asked, [2, 1, 2, 3], "and nothing is heard a second time")
    }

    // MARK: - 3. Pictures are read while the key is held

    func testReaderGoesOnWithExactlyThePicturesOfTheFinishedTake() async throws {
        let (joiner, reader, _) = makeJoiner()
        let take = DictationSessionID()
        // A camera that wakes up late, sends two pictures into one slot, leaves
        // one out, for which the last one stands in, and loses the face for one.
        let cuts = [
            makeCut(at: 10.02, seen: false), makeCut(at: 10.05, seen: false),
            makeCut(at: 10.53, pixel: 1), makeCut(at: 10.545, pixel: 2), makeCut(at: 10.565, pixel: 3),
            makeCut(at: 10.60, pixel: 4), makeCut(at: 10.69, pixel: 5), makeCut(at: 10.72, seen: false),
            makeCut(at: 10.76, pixel: 6), makeCut(at: 10.79, pixel: 7),
        ]
        await joiner.beginTake(session: take, gridStart: 10)
        for cut in cuts.prefix(2) { await joiner.feedCut(cut, session: take) }
        XCTAssertEqual(reader.begins, [], "a camera that sees nobody opens no reader")
        for cut in cuts.dropFirst(2) { await joiner.feedCut(cut, session: take) }
        XCTAssertEqual(reader.begins, [take])
        XCTAssertEqual(reader.finishCalls, 0)
        let whileHeld = reader.fedPictures
        XCTAssertEqual(whileHeld, [1, 3, 4, 4, 5, 0, 6])

        let whole = try XCTUnwrap(LipCropAligner.align(cuts: cuts, windowStart: 10, windowEnd: 11, gridStart: 10))
        let first = try XCTUnwrap(whole.faceSeen.firstIndex(of: true))
        let crops = try XCTUnwrap(whole.slice(frameRange: first..<whole.frameCount))
        let shown = (0..<crops.frameCount).map { crops.lip[$0 * LipCropSequence.pixelsPerFrame] }
        XCTAssertEqual(whileHeld, Array(shown.prefix(whileHeld.count)))

        let result = try await joiner.joinPiece(makeRequest(take, crops: crops))
        XCTAssertEqual(result?.joinedText, "the cat sat")
        XCTAssertEqual(reader.begins, [take], "what was read while the key was held is not read again")
        XCTAssertEqual(reader.fedPictures, shown)
        XCTAssertEqual(reader.finishCalls, 1)
    }

    func testReaderStartsAgainWhenTheFinishedTakeShowsOtherPictures() async throws {
        let (joiner, reader, _) = makeJoiner()
        let take = DictationSessionID()
        await joiner.beginTake(session: take, gridStart: 20)
        for slot in 0..<10 {
            await joiner.feedCut(makeCut(at: 20 + Double(slot) / 25, pixel: 1), session: take)
        }
        // The plan left out what was said before 20.8.
        let result = try await joiner.joinPiece(
            makeRequest(take, crops: makeCrops(frameCount: 6, firstTimestamp: 20.8, pixel: 2))
        )
        XCTAssertEqual(result?.joinedText, "the cat sat")
        XCTAssertEqual(reader.begins, [take, take])
        XCTAssertEqual(reader.fedPictures, [2, 2, 2, 2, 2, 2])
    }

    func testTakeThatGetsTooLongIsGivenUp() async throws {
        let (joiner, reader, _) = makeJoiner()
        let take = DictationSessionID()
        await joiner.beginTake(session: take, gridStart: 0)
        for slot in 0..<760 {
            await joiner.feedCut(makeCut(at: Double(slot) / 25), session: take)
        }
        XCTAssertEqual(reader.cancelled, [take])
        XCTAssertLessThanOrEqual(reader.fedPictures.count, 751, "30 seconds")
        let result = try await joiner.joinPiece(makeRequest(take))
        XCTAssertNil(result)
        XCTAssertEqual(reader.begins, [take])
    }

    // MARK: - 4. One owner for each take

    func testOlderTakeNeitherReplacesNorStopsTheNewer() async throws {
        let (joiner, reader, _) = makeJoiner()
        let old = DictationSessionID()
        let new = DictationSessionID()
        await joiner.beginTake(session: old, gridStart: 0)
        await joiner.beginTake(session: new, gridStart: 0)
        for slot in 0..<3 {
            await joiner.feedCut(makeCut(at: Double(slot) / 25, pixel: 2), session: new)
        }
        // What was still on its way for the old take arrives now.
        await joiner.beginTake(session: old, gridStart: 0)
        for slot in 0..<3 {
            await joiner.feedCut(makeCut(at: Double(slot) / 25, pixel: 1), session: old)
        }
        let late = try await joiner.joinPiece(makeRequest(old))
        XCTAssertNil(late)
        await joiner.cancelTake(session: old)

        let result = try await joiner.joinPiece(makeRequest(new, crops: makeCrops(frameCount: 3, pixel: 2)))
        XCTAssertEqual(result?.joinedText, "the cat sat")
        XCTAssertEqual(reader.begins, [new])
        XCTAssertEqual(reader.fedPictures, [2, 2, 2])
    }

    func testBlockedHeaderCannotQueueAnotherReadOrModelOpen() async throws {
        let (joiner, reader, _) = makeJoiner()
        let gate = TestGate()
        reader.blockHeader(on: gate)
        let first = Task { await joiner.isReady }
        for _ in 0..<500 where reader.headerReads == 0 {
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertEqual(reader.headerReads, 1)
        first.cancel()
        reader.blockHeader(on: nil)
        let started = ContinuousClock.now
        let ready = await joiner.isReady
        let take = DictationSessionID()
        await joiner.beginTake(session: take, gridStart: 0)
        await joiner.feedCut(makeCut(at: 0), session: take)
        await joiner.feedCut(makeCut(at: 0.04), session: take)
        XCTAssertLessThan(started.duration(to: .now), .milliseconds(500))
        XCTAssertFalse(ready)
        XCTAssertEqual(reader.headerReads, 1)
        XCTAssertTrue(reader.begins.isEmpty)
        await gate.open()
        _ = await first.value
        let recovered = try await joiner.joinPiece(makeRequest(take))
        XCTAssertEqual(recovered?.joinedText, "the cat sat")
    }

    func testSecondTakeNeverWaitsBehindWedgedFirstTake() async throws {
        let (joiner, reader, ear) = makeJoiner()
        let gate = TestGate()
        reader.setFinishGate(gate)
        let first = DictationSessionID()
        let firstRequest = makeRequest(first)
        let firstTask = Task { try await joiner.joinPiece(firstRequest) }
        for _ in 0..<500 where reader.finishCalls == 0 || ear.asked.isEmpty {
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertEqual(reader.finishCalls, 1)

        // The first take is still wedged in the reader while the second is joined.
        reader.setFinishGate(nil)
        let started = ContinuousClock.now
        let result = try await joiner.joinPiece(makeRequest(DictationSessionID()))
        XCTAssertLessThan(started.duration(to: .now), .milliseconds(500))
        XCTAssertEqual(result?.joinedText, "the cat sat")
        XCTAssertEqual(reader.cancelled, [first])
        XCTAssertTrue(ear.firstAbortTripped)

        XCTAssertEqual(reader.decodes, 1)
        await gate.open()
        let superseded = try await firstTask.value
        XCTAssertEqual(reader.decodes, 1, "the first take must never decode the second take’s pictures")
        XCTAssertNil(superseded, "today's text stands")
    }

    func testALongWhisperIsReadStretchByStretch() async throws {
        let (joiner, reader, _) = makeJoiner()
        let take = DictationSessionID()
        let stretches: [LipStretches.Stretch] = [
            .init(pictures: 0..<4, end: 8), .init(pictures: 4..<4, end: 15), .init(pictures: 6..<9, end: 21),
        ]
        func request(_ deadline: Duration) -> LipLookRequest {
            LipLookRequest(crops: makeCrops(frameCount: 9), stretches: stretches, sessionID: take, deadline: deadline)
        }
        let seen = await joiner.look(request(.seconds(5)))
        let reading = try XCTUnwrap(seen)
        XCTAssertEqual(reading.sentence, "the cat sat the cat sat")
        XCTAssertEqual(reading.parts.map(\.sentence), ["the cat sat", "", "the cat sat"], "the mouth wasn't seen in the middle")
        XCTAssertEqual(reading.parts.map(\.end), [8, 15, 21])
        XCTAssertEqual(reader.turns, [0..<4, 6..<9])
        XCTAssertGreaterThan(reading.sureness, -.infinity)

        let chances = await reading.parts[0].chances(["the cat sat", "", "the hat"])
        XCTAssertEqual(chances?.map(\.count), [4, 0, 3], "one for each word and one for the end")
        XCTAssertEqual(reader.turns.last, 0..<4, "asked about the pictures in which it was said")
        let ofNothing = await reading.parts[1].chances(["the cat sat"])
        XCTAssertNil(ofNothing)
        XCTAssertEqual(reader.begins, [take], "the film is seen once")

        await joiner.cancelTake(session: take)
        let late = await reading.parts[2].chances(["the cat sat"])
        XCTAssertNil(late)
    }

    /// The key goes down again while the lips of a whisper are being read. The next take waits
    /// with its pictures, and if it is dropped, it doesn't take the reader along.
    func testAWhisperThatIsBeingReadKeepsTheReaderWhileTheNextTakeIsSaid() async throws {
        for isDropped in [true, false] {
            let (joiner, reader, _) = makeJoiner()
            let gate = TestGate()
            reader.setFinishGate(gate)
            let first = DictationSessionID(), next = DictationSessionID()
            let request = LipLookRequest(crops: makeCrops(frameCount: 6), sessionID: first, deadline: .seconds(5))
            let looking = Task { await joiner.look(request) }
            for _ in 0..<500 where reader.finishCalls == 0 { try await Task.sleep(for: .milliseconds(2)) }

            func sayTheNext(from slot: Int) async {
                await joiner.beginTake(session: next, gridStart: 0)
                for slot in slot..<slot + 3 {
                    await joiner.feedCut(makeCut(at: Double(slot) / 25, pixel: 2), session: next)
                }
            }
            await sayTheNext(from: 0)
            if isDropped { await joiner.cancelTake(session: next) }
            await gate.open()
            reader.setFinishGate(nil)
            let reading = await looking.value
            XCTAssertEqual(reading?.sentence, "the cat sat")
            let chances = await reading?.chances(["the cat sat"])
            XCTAssertEqual(chances?.count, 1, "asked about the sentences")
            XCTAssertEqual(reader.begins, [first])

            // The first is over. A dropped take doesn't come back, any other is read whole.
            await joiner.cancelTake(session: first)
            XCTAssertEqual(reader.cancelled, [first])
            if isDropped {
                await sayTheNext(from: 3)
                XCTAssertEqual(reader.begins, [first])
            } else {
                await joiner.feedCut(makeCut(at: 0.12, pixel: 2), session: next)
                let after = await joiner.look(
                    LipLookRequest(crops: makeCrops(frameCount: 4, pixel: 2), sessionID: next, deadline: .seconds(5))
                )
                XCTAssertEqual(after?.sentence, "the cat sat")
                XCTAssertEqual(reader.begins, [first, next])
                XCTAssertEqual(reader.fedPictures, [2, 2, 2, 2])
            }
        }
    }

    /// The file is brought back into memory while the person speaks, but only for whoever
    /// has whispered lately: everybody else's dictation loads nothing.
    func testWhoWhisperedLatelyFindsTheReaderAwake() async throws {
        let (joiner, reader, _) = makeJoiner()
        await joiner.wake()
        XCTAssertEqual(reader.prepares, 0)
        let take = DictationSessionID()
        _ = await joiner.look(LipLookRequest(crops: makeCrops(frameCount: 4), sessionID: take, deadline: .seconds(5)))
        await joiner.wake()
        XCTAssertEqual(reader.prepares, 1)
    }

    func testCancelledTakeIsOverForGood() async throws {
        let (joiner, reader, _) = makeJoiner()
        let take = DictationSessionID()
        await joiner.beginTake(session: take, gridStart: 0)
        await joiner.feedCut(makeCut(at: 0), session: take)
        await joiner.feedCut(makeCut(at: 0.04), session: take)
        await joiner.cancelTake(session: take)
        XCTAssertEqual(reader.cancelled, [take])

        await joiner.beginTake(session: take, gridStart: 0)
        await joiner.feedCut(makeCut(at: 0.08), session: take)
        await joiner.feedCut(makeCut(at: 0.12), session: take)
        let result = try await joiner.joinPiece(makeRequest(take))
        XCTAssertNil(result)
        XCTAssertEqual(reader.begins, [take])
    }

    // MARK: - 5. Nothing works on for nobody, and a broken reader writes nothing

    func testAnswerAfterTheDeadlineIsNoAnswer() async throws {
        let (joiner, reader, ear) = makeJoiner()
        reader.setFinishDelay(.milliseconds(200))
        let result = try await joiner.joinPiece(makeRequest(DictationSessionID(), deadline: .milliseconds(80)))
        XCTAssertNil(result)
        XCTAssertTrue(ear.latestAbortTripped)
        XCTAssertEqual(reader.decodes, 0)
    }

    func testReaderThatLeavesAnywhereInTheJoinKeepsTodaysText() async throws {
        for answers in [0, 1, 3, 8, 10, 12] {
            let (joiner, reader, _) = makeJoiner()
            reader.leave(after: answers)
            let result = try await joiner.joinPiece(makeRequest(DictationSessionID()))
            // Whoever needs fewer answers than that has written the whole sentence.
            if let result { XCTAssertEqual(result.joinedText, "the cat sat", "after \(answers) answers") }
            if answers < 3 { XCTAssertNil(result, "after \(answers) answers") }
        }
    }

    func testReadinessRestAndInvalidInputsFailClosedWithoutLoading() async throws {
        let (joiner, reader, ear) = makeJoiner()
        reader.setReady(false)
        let notReadyReader = await joiner.isReady
        XCTAssertFalse(notReadyReader)
        reader.setReady(true)
        ear.setReady(false)
        let notReadyEar = await joiner.isReady
        XCTAssertFalse(notReadyEar)
        ear.setReady(true)

        // Zero deadline and invalid crops return nil without touching reader or ear.
        let zeroDeadline = try await joiner.joinPiece(makeRequest(DictationSessionID(), deadline: .zero))
        XCTAssertNil(zeroDeadline)
        let invalidCrops = LipCropSequence(
            frameCount: 1,
            lip: [],
            face: [],
            faceSeen: [false],
            firstFrameTimestamp: 0
        )
        let badCrops = try await joiner.joinPiece(makeRequest(DictationSessionID(), crops: invalidCrops))
        XCTAssertNil(badCrops)
        XCTAssertEqual(reader.begins, [])
        XCTAssertEqual(ear.asked, [])

        joiner.rest()
        XCTAssertGreaterThanOrEqual(reader.restCalls, 1)
    }

    // MARK: - 6. Real OreAdapter + LocalTranscriber + OreLipsReader seam (macOS synthetic GGUFs)

    #if os(macOS)
    /// The real engine with made-up models. The ear can only write "hello", and
    /// only where the owner speaks.
    private struct MadeUpModels {
        let transcriber: LocalTranscriber
        let lips: LipReadingPolicy.LocalModelPath
        let clip: [Float]
        let owner: SpeakerConditioning

        func hear() async throws -> ASRResult {
            try await transcriber.transcribeTimed(
                samples: clip, speakerConditioning: owner, marks: true, shouldYield: { false }
            )
        }
    }

    private func withMadeUpModels(_ body: (MadeUpModels) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "ore-lip-joiner-e2e-\(UUID().uuidString)", directoryHint: .isDirectory)
        let earDir = root.appending(path: "ear", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: earDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let earModelURL = earDir.appending(path: "tiny-ts-parakeet.gguf", directoryHint: .notDirectory)
        try Self.writeSyntheticTSParakeetGGUF(to: earModelURL)
        let lipsModelURL = root.appending(path: "tiny-flare-lips.gguf", directoryHint: .notDirectory)
        try Self.writeSyntheticFlareGGUF(to: lipsModelURL)

        let transcriber = LocalTranscriber(engine: OreAdapter(threadCount: 1, gpuEnabled: false))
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
        var fddt = [Float](repeating: 0, count: 13 * 4)
        fddt[0] = 1.0
        fddt[3] = 1.0
        let owner = try XCTUnwrap(SpeakerConditioning(
            ownerEmbedding: [Float](repeating: 1.0 / 16.0, count: OreSpeakerEngine.embeddingDimension), fddt: fddt
        ))
        try await body(MadeUpModels(
            transcriber: transcriber,
            lips: try XCTUnwrap(LipReadingPolicy.LocalModelPath(lipsModelURL.path)),
            clip: clip,
            owner: owner
        ))
        await transcriber.unload()
    }

    func testEarContextIsTheRunThatWasAskedForAndKeepsItsOwnCopy() async throws {
        try await withMadeUpModels { models in
            let today = try await models.hear()
            XCTAssertTrue(today.usedSpeakerConditioning)
            let run = try XCTUnwrap(today.engineRun)

            let heard = await models.transcriber.lipJointContext(run: run, seconds: nil, shouldAbort: { false })
            let whole = try XCTUnwrap(heard)
            XCTAssertTrue(whole.usedVoiceLock)
            XCTAssertGreaterThan(whole.frameCount, 5)
            XCTAssertEqual(whole.tokenCount, 7)
            XCTAssertEqual(whole.blankToken, 6)
            XCTAssertEqual(whole.piece(0), LipJoin.Piece(text: "hello", startsWord: true))
            XCTAssertEqual(whole.piece(1), LipJoin.Piece(text: "world", startsWord: true))

            // A part begins and ends at the edges of its 80 ms frames.
            let cut = await models.transcriber.lipJointContext(run: run, seconds: 0.16..<0.4, shouldAbort: { false })
            let part = try XCTUnwrap(cut)
            XCTAssertEqual(part.frameCount, 3)
            let start = whole.step(state: nil, lastToken: nil).prediction
            XCTAssertEqual(
                part.joint(frameIndex: 0, predictions: [start]), whole.joint(frameIndex: 2, predictions: [start])
            )
            let outside = await models.transcriber.lipJointContext(run: run, seconds: 100..<101, shouldAbort: { false })
            XCTAssertNil(outside)

            // The next run ends that: a late question gets no answer about other sound.
            let before = whole.joint(frameIndex: 0, predictions: [start])
            let next = try await models.transcriber.transcribeTimed(
                samples: models.clip, speakerConditioning: nil, marks: true, shouldYield: { false }
            )
            XCTAssertNotEqual(next.engineRun, run)
            let late = await models.transcriber.lipJointContext(run: run, seconds: nil, shouldAbort: { false })
            XCTAssertNil(late)
            XCTAssertEqual(whole.joint(frameIndex: 0, predictions: [start]), before)
        }
    }

    func testCancellationDuringColdMetadataRefusesTheSession() async throws {
        final class AbortAfterCopy: @unchecked Sendable {
            private let lock = NSLock()
            private var polls = 0

            func shouldAbort() -> Bool {
                lock.withLock {
                    polls += 1
                    // Allow the copy and entry into cold metadata construction.
                    return polls > 2
                }
            }
        }

        try await withMadeUpModels { models in
            let today = try await models.hear()
            let run = try XCTUnwrap(today.engineRun)
            let stop = AbortAfterCopy()
            let cancelled = await models.transcriber.lipJointContext(
                run: run, seconds: nil, shouldAbort: { stop.shouldAbort() }
            )
            XCTAssertNil(cancelled)
            let next = await models.transcriber.lipJointContext(run: run, seconds: nil, shouldAbort: { false })
            XCTAssertNotNil(next)
        }
    }

    /// Whatever a join waits for or works on, the engine is free.
    func testDictationIsRecognizedWhileAJoinIsHeldUp() async throws {
        final class HeldUp: @unchecked Sendable {
            let release = DispatchSemaphore(value: 0)
            private let lock = NSLock()
            private var asked = 0
            var isHolding: Bool { lock.withLock { asked >= 2 } }
            /// Lets the copy be made and then holds the join.
            func shouldAbort() -> Bool {
                if lock.withLock({ asked += 1; return asked == 2 }) { release.wait() }
                return false
            }
        }
        try await withMadeUpModels { models in
            let today = try await models.hear()
            let run = try XCTUnwrap(today.engineRun)
            let heldUp = HeldUp()
            let transcriber = models.transcriber
            let join = Task {
                await transcriber.lipJointContext(run: run, seconds: nil, shouldAbort: { heldUp.shouldAbort() })
            }
            for _ in 0..<2_500 where !heldUp.isHolding {
                try await Task.sleep(for: .milliseconds(2))
            }
            XCTAssertTrue(heldUp.isHolding)
            // Nothing lets the join go before the next take has its words. Were it
            // on the engine's thread, this would run into the deadline below.
            let letGo = Task.detached {
                try? await Task.sleep(for: .seconds(20))
                heldUp.release.signal()
            }
            let started = ContinuousClock.now
            let next = try await models.hear()
            XCTAssertEqual(next.text, today.text)
            XCTAssertLessThan(started.duration(to: .now), .seconds(15))
            letGo.cancel()
            await letGo.value
            _ = await join.value
        }
    }

    func testJoinsWithTheRealEngineAndLeavesItsMemoryOfTheTake() async throws {
        try await withMadeUpModels { models in
            // Neither the factory nor asking for readiness opens the lips' file.
            let made = makeOreLipPieceJoiner(modelPath: models.lips, personal: nil, transcriber: models.transcriber)
            let isMadeReady = await made.isReady
            XCTAssertTrue(isMadeReady)
            (made as? any LipPieceJoinerResting)?.rest()
            let reader = OreLipsReader(modelPath: models.lips)
            let joiner = OreLipPieceJoiner(reader: reader, ear: LocalTranscriberLipEar(transcriber: models.transcriber))
            let ready = await joiner.isReady
            XCTAssertTrue(ready)
            let isLoadedBefore = await reader.isLoaded()
            XCTAssertFalse(isLoadedBefore)

            let today = try await models.hear()
            XCTAssertFalse(today.text.isEmpty)
            let score = try XCTUnwrap(models.transcriber.scoreSpanSynchronously("hello", startMs: 0, endMs: 400))

            let take = DictationSessionID()
            await joiner.beginTake(session: take, gridStart: 0)
            for slot in 0..<4 {
                await joiner.feedCut(makeCut(at: Double(slot) / 25, pixel: 20), session: take)
            }
            let isLoadedWhileHeld = await reader.isLoaded()
            XCTAssertTrue(isLoadedWhileHeld, "the pictures are read while the key is held")
            let request = LipPieceJoinRequest(
                engineRun: try XCTUnwrap(today.engineRun),
                crops: makeCrops(frameCount: 4, pixel: 20),
                todayText: today.text,
                useVoiceLock: true,
                sessionID: take,
                deadline: .seconds(30)
            )
            let answer = try await joiner.joinPiece(request)
            let joined = try XCTUnwrap(answer, "the made-up ear and lips have an answer")
            XCTAssertEqual(Set(joined.joinedText.split(separator: " ")), ["hello"])
            XCTAssertEqual(models.transcriber.scoreSpanSynchronously("hello", startMs: 0, endMs: 400), score)

            // A join that is refused leaves the spelling check what it needs, too.
            let refused = try await joiner.joinPiece(LipPieceJoinRequest(
                engineRun: request.engineRun, crops: request.crops, todayText: today.text, useVoiceLock: false,
                sessionID: DictationSessionID(), deadline: .seconds(30)
            ))
            XCTAssertNil(refused)
            XCTAssertEqual(models.transcriber.scoreSpanSynchronously("hello", startMs: 0, endMs: 400), score)

            joiner.rest()
            let isLoadedAfterRest = await reader.isLoaded()
            XCTAssertFalse(isLoadedAfterRest)
        }
    }

    private static func writeSyntheticTSParakeetGGUF(to url: URL) throws {
        // The decoder emits "hello" in one step, but the span scorer builds
        // it by merging the word marker with one more letter at a time.
        let tokens = ["hello", "world", "h", "he", "hel", "hell"].map { "\u{2581}" + $0 } + ["<blk>"]
        let D: UInt64 = 32, DFF: UInt64 = 64, C: UInt64 = 32, NMELS: UInt64 = 8, KK: UInt64 = 3
        let PH: UInt64 = 8, JH: UInt64 = 8, NVOCAB = UInt64(tokens.count), NDUR: UInt64 = 2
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
        putU32(&kv, 9); putU32(&kv, 8); putU64(&kv, NVOCAB)
        for token in tokens { putStr(&kv, token) }
        nKV += 1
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
        jOutB[0] = -10.0
        for id in 1..<(nv - 1) { jOutB[id] = -20.0 } // Keep only "hello" competitive with blank.
        jOutB[nv + 1] = 5.0 // Prefer a duration of one frame.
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
