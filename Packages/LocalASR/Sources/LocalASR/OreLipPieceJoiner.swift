import DictationCore
import Foundation

/// Optional lifecycle hook implemented by `OreLipPieceJoiner` so the Mac app
/// can release mapped weights and Metal buffers on idle unload or app quit.
public protocol LipPieceJoinerResting: Sendable {
    func rest()
}

/// The lip reader as `OreLipPieceJoiner` uses it: `OreLipsReader`, or a made-up
/// one in tests. Every call names its take; see `OreLipsReader` for the rules.
public protocol LipVisualReading: Sendable, LipJoin.LipDecoding, LipJoin.LipWordScoring {
    func isReady() async -> Bool
    func isLoaded() async -> Bool
    func begin(_ take: DictationSessionID) async -> Bool
    func feed(lip: [UInt8], face: [UInt8], frameCount: Int, for take: DictationSessionID) async -> Bool
    func finish(_ take: DictationSessionID, within deadline: Duration?) async -> Bool
    /// Ends the film of a take that is too long to be read at once. Then `turn(to:of:)` opens
    /// one stretch of it after another, and every answer is about that stretch alone.
    func finishFilm(_ take: DictationSessionID, within deadline: Duration?) async -> Bool
    func turn(to pictures: Range<Int>, of take: DictationSessionID) -> Bool
    var frameCount: Int { get }
    /// What it made of each picture of a film that `finish` ended, one picture after another.
    func numbers(of take: DictationSessionID) async -> LipRows?
    /// These sentences, word by word, will be asked for next. A reader that can
    /// computes them in one go; the answers stay the same.
    func expect(_ sentences: [[String]])
    func cancel(_ take: DictationSessionID)
    /// Has the file open and in memory for a take that is about to come. Returns at once.
    func prepare()
    func rest()
}

public extension LipVisualReading {
    func expect(_ sentences: [[String]]) {}
    func prepare() {}
    func isLoaded() async -> Bool { true }
    func finishFilm(_ take: DictationSessionID, within deadline: Duration?) async -> Bool { false }
    func turn(to pictures: Range<Int>, of take: DictationSessionID) -> Bool { false }
    func numbers(of take: DictationSessionID) async -> LipRows? { nil }
}

/// The ear as `OreLipPieceJoiner` uses it: `LocalTranscriberLipEar`, or a
/// made-up one in tests.
public protocol LipAcousticProviding: Sendable {
    associatedtype Context: LipEarJointContext & Sendable

    var isReady: Bool { get async }

    /// What was heard in run `run` of the engine, or in a part of it. Nil when
    /// that run is gone: nothing is ever heard a second time for the lips.
    func prepareJointContext(
        run: UInt64,
        seconds: Range<Double>?,
        shouldAbort: @escaping @Sendable () -> Bool
    ) async -> Context?
}

private let earNBest = 8
private let lipBeam = 10
/// A take that has shown more pictures than this is too long for the lips.
private let mostLivePictures = Int(LipReadingPolicy.longestWhisperSeconds * LipCropSequence.targetFPS) + 1

/// Joins what the lips said with what the ear heard: `earSentences` and `say`
/// side by side, then `slots` and `choose`.
///
/// - The newest take has the reader. It stops the work of an older one at once,
///   and an older or cancelled take is refused from then on. Only a finished whisper
///   that is being read (`look`) keeps it while the next take is still said, even if that
///   one is dropped: the next one's pictures are read when its key is up.
/// - Pictures are read while the key is held. The finished take goes on from
///   there when the reader was given exactly the pictures the take turned out
///   to have; otherwise the reader starts again from the first one.
/// - The caller holds the clock. Here every step looks whether it is still
///   wanted, so that nothing works on long after the answer was given up.
/// - Never writes pictures, crops, words or scores to disk or to a log.
public final class OreLipPieceJoiner<
    Reader: LipVisualReading,
    Ear: LipAcousticProviding
>: LipPieceJoining, LipPieceJoinerResting, @unchecked Sendable {
    private let reader: Reader
    private let ear: Ear
    private let lock = NSLock()
    /// The newest take. Its `live` is only touched under `lock`.
    private var turn: LipTurn?
    /// The last take that was over before it got the reader.
    private var dropped: DictationSessionID?
    private var readerBusy = false
    /// When the lips were last asked about a take.
    private var lookedAt: ContinuousClock.Instant?
    /// Whoever whispered so lately is likely to whisper again.
    private static var staysAwake: Duration { .seconds(600) }

    public init(reader: Reader, ear: Ear) {
        self.reader = reader
        self.ear = ear
    }

    deinit {
        rest()
    }

    // A file read or model open cannot be interrupted. A new take skips
    // that attempt immediately and can try again once the reader is free.
    // Keep the same reservation during synchronous decoding: begin must
    // never swap the pictures under a running search.
    private func reserveReader(for owner: LipTurn? = nil) -> Bool {
        lock.withLock {
            guard !readerBusy else { return false }
            if let owner, owner !== turn || owner.isStopped { return false }
            readerBusy = true
            return true
        }
    }

    private func releaseReader() { lock.withLock { readerBusy = false } }

    private func beginReading(_ owner: LipTurn) async -> Bool {
        guard reserveReader(for: owner) else { return false }
        defer { releaseReader() }
        return await reader.begin(owner.take)
    }

    public var isReady: Bool {
        get async {
            guard reserveReader() else { return false }
            let ready = await reader.isReady()
            releaseReader()
            guard ready, !Task.isCancelled else { return false }
            return await ear.isReady
        }
    }

    public var isOpen: Bool { get async { await reader.isLoaded() } }

    /// The system drops the pages of an open file within seconds when memory is short, and
    /// closes the reader when it warns. Brought back while the person speaks, they cost no
    /// time after the key. Who doesn't whisper loads nothing.
    public func wake() async {
        let isWanted = lock.withLock {
            !readerBusy && lookedAt.map { $0.duration(to: .now) < Self.staysAwake } ?? false
        }
        if isWanted { reader.prepare() }
    }

    public func beginTake(session: DictationSessionID, gridStart: Double) async {
        guard let turn = admit(session, isStillSaid: true) else { return }
        lock.withLock {
            if turn.live == nil { turn.live = LiveLipPictures(grid: LipPictureGrid(start: gridStart)) }
        }
    }

    public func feedCut(_ cut: LipCutFrame, session: DictationSessionID) async {
        guard let turn = admit(session, isStillSaid: true) else { return }
        let step = lock.withLock { turn.live?.add(cut) ?? .wait }
        switch step {
        case .wait:
            return
        case .tooLong:
            end(session)
        case let .feed(pictures, isFirst):
            var isRead = true
            if isFirst { isRead = await beginReading(turn) }
            if isRead {
                isRead = await reader.feed(
                    lip: pictures.lip, face: pictures.face, frameCount: pictures.count, for: session
                )
            }
            if !isRead { lock.withLock { turn.live = nil } }
        }
    }

    public func cancelTake(session: DictationSessionID) async {
        end(session)
    }

    public func rest() {
        lock.withLock {
            turn?.stop()
            turn?.live = nil
        }
        reader.rest()
    }

    public func joinPiece(_ request: LipPieceJoinRequest) async throws -> LipPieceJoinResult? {
        let end = ContinuousClock.now.advanced(by: request.deadline)
        guard request.deadline > .zero, request.crops.isValid, !Task.isCancelled,
              let turn = admit(request.sessionID) else { return nil }
        let isUnwanted: @Sendable () -> Bool = { turn.isStopped || ContinuousClock.now >= end }
        return await withTaskCancellationHandler {
            async let looked = look(at: request.crops, turn: turn, until: end)
            async let listened = listen(request, isUnwanted: isUnwanted)
            let (seen, heard) = await (looked, listened)
            guard let heard, !seen.isEmpty, !isUnwanted() else { return nil }
            let joined = await awayFromThePool { [self] () -> String? in
                let slots = LipJoin.slots(heard.sentences + seen.map(\.text))
                guard !slots.isEmpty, !isUnwanted(), reserveReader(for: turn) else { return nil }
                defer { releaseReader() }
                return LipJoin.choose(
                    ear: heard.context,
                    frameCount: heard.context.frameCount,
                    lips: reader,
                    slots: slots,
                    lipWeight: request.lipWeight,
                    wordBonus: request.wordBonus,
                    index: heard.context.pieceIndex
                ).first?.text
            }
            let lipsBest = seen[0].text.trimmingCharacters(in: .whitespacesAndNewlines)
            // Lips that moved without a word can't show whose they are.
            guard !isUnwanted(), !lipsBest.isEmpty,
                  let text = joined?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            return LipPieceJoinResult(joinedText: text, lipsBest: lipsBest)
        } onCancel: {
            self.end(request.sessionID)
        }
    }

    public func look(_ request: LipLookRequest) async -> LipReading? {
        let end = ContinuousClock.now.advanced(by: request.deadline)
        guard request.deadline > .zero, request.crops.isValid, !Task.isCancelled,
              let turn = admit(request.sessionID) else { return nil }
        lock.withLock {
            turn.isAsked = true
            lookedAt = .now
        }
        return await withTaskCancellationHandler {
            if !request.stretches.isEmpty { return await look(at: request.crops, in: request.stretches, turn: turn, until: end) }
            let seen = await look(at: request.crops, turn: turn, until: end)
            guard !turn.isStopped, let best = seen.first(where: { !$0.text.allSatisfy(\.isWhitespace) }) else { return nil }
            var reading = LipReading(sentence: best.text, sureness: best.sureness) { [weak self] in await self?.chances(of: $0, turn: turn) }
            let seenPictures = request.crops.faceSeen.map { $0 ? UInt8(1) : 0 }
            reading.sight = { [weak self] in await self?.sight(of: turn, seen: seenPictures) }
            return reading
        } onCancel: {
            self.end(request.sessionID)
        }
    }

    /// Reads a long film stretch by stretch. A stretch without a word says nothing, and where that
    /// is so of all of them, there is no answer.
    private func look(
        at crops: LipCropSequence, in stretches: [LipStretches.Stretch], turn: LipTurn, until end: ContinuousClock.Instant
    ) async -> LipReading? {
        guard await give(crops, to: turn),
              await reader.finishFilm(turn.take, within: ContinuousClock.now.duration(to: end)) else { return nil }
        var parts: [LipReading.Part] = [], sureness = 0.0, letters = 0.0
        for stretch in stretches {
            guard !stretch.pictures.isEmpty else {
                parts.append(LipReading.Part(sentence: "", end: stretch.end) { _ in nil })
                continue
            }
            let best = await awayFromThePool { [self] () -> LipJoin.LipSentence? in
                guard ContinuousClock.now < end, reserveReader(for: turn) else { return nil }
                defer { releaseReader() }
                guard reader.turn(to: stretch.pictures, of: turn.take) else { return nil }
                return LipJoin.say(decoder: reader, frameCount: reader.frameCount, beam: lipBeam)
                    .first { !$0.text.allSatisfy(\.isWhitespace) }
            }
            guard !turn.isStopped, ContinuousClock.now < end else { return nil }
            if let best {
                sureness += best.sureness * Double(best.text.count)
                letters += Double(best.text.count)
            }
            parts.append(LipReading.Part(sentence: best?.text ?? "", end: stretch.end) { [weak self] in
                await self?.chances(of: $0, in: stretch.pictures, turn: turn)
            })
        }
        guard letters > 0 else { return nil }
        return LipReading(parts: parts, sureness: sureness / letters)
    }

    /// The numbers of a short film. They need the reader for a moment only.
    private func sight(of turn: LipTurn, seen: [UInt8]) async -> LipSight? {
        guard reserveReader(for: turn) else { return nil }
        defer { releaseReader() }
        guard let rows = await reader.numbers(of: turn.take), rows.numbers.count == rows.width * seen.count else { return nil }
        return LipSight(rows: rows.numbers, seen: seen, reader: rows.reader)
    }

    /// How likely the lips find each word of each sentence, and its end.
    /// - Parameter stretch: the pictures of a long film in which they were said.
    private func chances(of sentences: [String], in stretch: Range<Int>? = nil, turn: LipTurn) async -> [[Double]]? {
        await awayFromThePool { [self] in
            guard reserveReader(for: turn) else { return nil }
            defer { releaseReader() }
            if let stretch, !reader.turn(to: stretch, of: turn.take) { return nil }
            var told: [[Double]] = []
            let spoken = sentences.map { $0.split(whereSeparator: \.isWhitespace).flatMap { LipJoin.spoken(String($0)) } }
            reader.expect(spoken)
            for words in spoken {
                var before = reader.initialPrefix, chances: [Double] = []
                for word in words {
                    let said = reader.word(after: before, word: word)
                    guard said.score.isFinite, !turn.isStopped else { return nil }
                    chances.append(said.score)
                    before = said.next
                }
                if !chances.isEmpty {
                    let end = reader.end(after: before)
                    guard end.isFinite else { return nil }
                    chances.append(end)
                }
                told.append(chances)
            }
            return told
        }
    }

    // MARK: - Whose turn it is

    /// Nil for a take that was cancelled or that a newer one has followed, and for one that
    /// is still said while the last one is being read.
    private func admit(_ take: DictationSessionID, isStillSaid: Bool = false) -> LipTurn? {
        lock.withLock {
            if take == dropped { return nil }
            if let turn {
                if turn.take == take { return turn.isStopped ? nil : turn }
                if take < turn.take || isStillSaid && turn.isBeingRead { return nil }
                turn.stop()
                turn.live = nil
                reader.cancel(turn.take)
            }
            let next = LipTurn(take: take)
            turn = next
            return next
        }
    }

    private func end(_ take: DictationSessionID) {
        let mayHaveTheReader = lock.withLock {
            if let turn, turn.take < take, turn.isBeingRead {
                dropped = take
                return false
            }
            if turn.map({ $0.take < take }) ?? true { turn = LipTurn(take: take) }
            guard let turn, turn.take == take else { return true }
            turn.stop()
            turn.live = nil
            return true
        }
        if mayHaveTheReader { reader.cancel(take) }
    }

    // MARK: - The two halves

    /// What the lips may have said, the best first. Empty when the reader
    /// couldn't say or was stopped.
    private func look(
        at crops: LipCropSequence, turn: LipTurn, until end: ContinuousClock.Instant
    ) async -> [LipJoin.LipSentence] {
        guard await give(crops, to: turn),
              await reader.finish(turn.take, within: ContinuousClock.now.duration(to: end)) else { return [] }
        return await awayFromThePool { [self] in
            guard ContinuousClock.now < end, reserveReader(for: turn) else { return [] }
            defer { releaseReader() }
            return LipJoin.say(decoder: reader, frameCount: reader.frameCount, beam: lipBeam)
        }
    }

    /// The reader has these pictures afterwards: what it was given while the key was held, if they
    /// are the same ones, and the rest.
    private func give(_ crops: LipCropSequence, to turn: LipTurn) async -> Bool {
        let given = lock.withLock {
            defer { turn.live = nil }
            return turn.live?.given(of: crops) ?? 0
        }
        if given == 0 {
            guard await beginReading(turn) else { return false }
        }
        guard given < crops.frameCount else { return true }
        let rest = (given * LipCropSequence.pixelsPerFrame)...
        return await reader.feed(
            lip: Array(crops.lip[rest]), face: Array(crops.face[rest]),
            frameCount: crops.frameCount - given, for: turn.take
        )
    }

    /// What the ear may have heard, from the run that today's text came from.
    private func listen(
        _ request: LipPieceJoinRequest, isUnwanted: @escaping @Sendable () -> Bool
    ) async -> (context: Ear.Context, sentences: [String])? {
        guard let context = await ear.prepareJointContext(
            run: request.engineRun, seconds: request.seconds, shouldAbort: isUnwanted
        ), context.usedVoiceLock == request.useVoiceLock, context.frameCount > 0 else { return nil }
        let sentences = await awayFromThePool {
            LipJoin.earSentences(ear: context, frameCount: context.frameCount, nbest: earNBest)
        }
        return sentences.isEmpty ? nil : (context, sentences)
    }
}

/// Keep long searches off the cooperative executor used by dictation.
private func awayFromThePool<Value: Sendable>(_ work: @escaping @Sendable () -> Value) async -> Value {
    await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: work()) }
    }
}

/// One take's time with the reader.
private final class LipTurn: @unchecked Sendable {
    let take: DictationSessionID
    /// What the reader was given while the key was held. Only under the lock of
    /// the joiner; nil when that can't be gone on with.
    var live: LiveLipPictures?
    /// Its key is up, and somebody waits for what the lips say. Only under that lock, too.
    var isAsked = false
    var isBeingRead: Bool { isAsked && !isStopped }
    private let lock = NSLock()
    private var stopped = false

    init(take: DictationSessionID) {
        self.take = take
    }

    var isStopped: Bool { lock.withLock { stopped } }
    func stop() { lock.withLock { stopped = true } }
}

/// Puts the pictures of a running take on the clock that the finished take is
/// cut by (`LipPictureGrid`, `LipCropAligner`), so that both name the same ones.
///
/// The reader starts with the first picture that shows a face. A picture goes to
/// it when the next one has come, because until then a nearer one may follow; a
/// gap goes with the picture after it, filled as `LipCropAligner` fills it.
private struct LiveLipPictures: Sendable {
    struct Pictures: Sendable {
        let lip: [UInt8]
        let face: [UInt8]
        let count: Int
    }

    enum Step: Sendable {
        case wait
        case feed(Pictures, isFirst: Bool)
        case tooLong
    }

    let grid: LipPictureGrid
    private var newest: (slot: Int, distance: Double, cut: LipCutFrame)?
    /// The picture before `newest`.
    private var before: (slot: Int, cut: LipCutFrame)?
    private var first: Int?
    /// What comes after `seen`. Nil is a place without a face.
    private var waiting: [LipCutFrame?] = []
    /// What the reader was given from `first` on: a face, or a gap.
    private var seen: [Bool] = []

    init(grid: LipPictureGrid) {
        self.grid = grid
    }

    mutating func add(_ cut: LipCutFrame) -> Step {
        guard cut.isValid, let slot = grid.slot(at: cut.timestampSeconds) else { return .wait }
        let picture = (slot: slot, distance: grid.distance(of: cut.timestampSeconds, from: slot), cut: cut)
        guard let last = newest, slot >= last.slot else {
            if newest == nil { newest = picture }
            return .wait
        }
        if slot == last.slot {
            if picture.distance < last.distance { newest = picture }
            return .wait
        }
        newest = picture
        guard first != nil || last.cut.hasReaderCrops else { return .wait }
        let start = first ?? last.slot
        guard last.slot - start < mostLivePictures else { return .tooLong }
        first = start
        for slot in (start + seen.count + waiting.count)..<last.slot {
            guard let before, before.cut.hasReaderCrops,
                  let other = LipPictureGrid.standIn(for: slot, after: before.slot, before: last.slot) else {
                waiting.append(nil)
                continue
            }
            waiting.append(other == before.slot ? before.cut : last.cut)
        }
        waiting.append(last.cut)
        before = (last.slot, last.cut)

        guard last.cut.hasReaderCrops else { return .wait }
        let isFirst = seen.isEmpty, blank = [UInt8](repeating: 0, count: LipCropSequence.pixelsPerFrame)
        let shown = waiting.map { $0.flatMap { $0.hasReaderCrops ? $0 : nil } }
        waiting = []
        seen += shown.map { $0 != nil }
        return .feed(
            Pictures(
                lip: shown.flatMap { $0?.lip ?? blank }, face: shown.flatMap { $0?.face ?? blank }, count: shown.count
            ), isFirst: isFirst
        )
    }

    /// How many of `crops` the reader has already, when they are the same ones.
    func given(of crops: LipCropSequence) -> Int {
        guard let first, first == grid.slot(at: crops.firstFrameTimestamp),
              seen.count <= crops.frameCount, crops.faceSeen.starts(with: seen) else { return 0 }
        return seen.count
    }
}

#if os(macOS)
extension OreLipsReader: LipVisualReading {}

/// The ear of the engine that dictation uses.
public struct LocalTranscriberLipEar: LipAcousticProviding {
    private let transcriber: LocalTranscriber

    public init(transcriber: LocalTranscriber) {
        self.transcriber = transcriber
    }

    public var isReady: Bool {
        get async {
            guard transcriber.isLipJointAvailable else { return false }
            return await transcriber.isPrepared
        }
    }

    public func prepareJointContext(
        run: UInt64,
        seconds: Range<Double>?,
        shouldAbort: @escaping @Sendable () -> Bool
    ) async -> OreAdapter.LipJointContext? {
        await transcriber.lipJointContext(run: run, seconds: seconds, shouldAbort: shouldAbort)
    }
}

/// The Mac app's joiner. Cheap to make: it opens no file and compiles nothing
/// until a take is worth looking at.
///
/// - Parameter personal: what a lesson taught about this person's lips, or `nil` to read as everybody has it.
public func makeOreLipPieceJoiner(
    modelPath: LipReadingPolicy.LocalModelPath,
    personal: PersonalLips?,
    transcriber: LocalTranscriber
) -> any LipPieceJoining {
    OreLipPieceJoiner(
        reader: OreLipsReader(modelPath: modelPath, personal: personal),
        ear: LocalTranscriberLipEar(transcriber: transcriber)
    )
}
#endif
