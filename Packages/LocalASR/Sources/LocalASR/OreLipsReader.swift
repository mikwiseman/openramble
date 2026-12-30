import DictationCore
import Foundation

#if os(macOS)
import ORE

/// Mac-only wrapper around the engine's `ore_lips` FLARE lip reader.
///
/// Off and hidden: only opens a local GGUF file explicitly pointed to by a
/// developer (`LipReadingPolicy.LocalModelPath`). Never downloads, bundles, or
/// contacts any address. On non-macOS platforms `ore_lips` is compiled into
/// `ORE` for portability but never called.
///
/// Reads one take at a time: `begin(_:)`, then `feed(...)` while the dictation
/// key is held, then `finish(_:within:)`. Fulfills `LipJoin.LipDecoding` and
/// `LipJoin.LipWordScoring` using the `dict.wrd.txt` and `spm.model` tables
/// embedded in the same GGUF.
///
/// Every call names its take. A newer take stops the work of an older one at
/// once and takes the reader over; an older or cancelled take is refused, so
/// whatever it still asks for can neither wait in line nor disturb the newer.
public final class OreLipsReader: @unchecked Sendable, LipJoin.LipDecoding, LipJoin.LipWordScoring {
    public typealias Prefix = [Int]

    public struct Timings: Sendable, Equatable {
        public let frontendMs: Double
        public let encoderMs: Double
        public let decoderMs: Double

        public init(frontendMs: Double, encoderMs: Double, decoderMs: Double) {
            self.frontendMs = frontendMs
            self.encoderMs = encoderMs
            self.decoderMs = decoderMs
        }
    }

    public let modelPath: LipReadingPolicy.LocalModelPath
    private let personal: PersonalLips?
    private let fallbackDictPieces: [String]?
    private let fallbackCutter: SentencePieceCutter?
    private let queue = DispatchQueue(label: "is.waiwai.dictation.lip-reader", qos: .userInitiated)
    private let takeState = TakeCoordinator()
    private var open: Open?
    private var pressure: DispatchSourceMemoryPressure?
    private var isShortOfMemory = false
    /// The Mac wants its memory back, and the take that is being read may still end.
    private var closesAfterTake = false

    /// Root token expected by Fairseq's FLARE Transformer decoder (`</s>`).
    private static let decoderStartToken = 2
    /// `<unk>` token ID in Fairseq's FLARE dictionary.
    private static let dictUnkToken = 3
    /// What a reader that can't answer says; `LipJoin` then writes no sentence.
    private static let noAnswer = -Double.infinity
    /// Per-piece log-probability floor matching `files/scripts/fuse.py` line 45.
    private static let pieceFloor = -12.0
    /// Per-word log-probability floor matching `files/scripts/fuse.py` line 49.
    private static let wordFloor = -20.0
    /// End-of-sentence log-probability floor matching `files/scripts/fuse.py` line 51.
    private static let endFloor = -12.0

    public init(
        modelPath: LipReadingPolicy.LocalModelPath,
        personal: PersonalLips? = nil,
        fallbackDictPieces: [String]? = nil,
        fallbackCutter: SentencePieceCutter? = nil
    ) {
        self.modelPath = modelPath
        self.personal = personal
        self.fallbackDictPieces = fallbackDictPieces
        self.fallbackCutter = fallbackCutter
        let source = DispatchSource.makeMemoryPressureSource(eventMask: .all, queue: queue)
        source.setEventHandler { [weak self, weak source] in
            guard let self, let event = source?.data else { return }
            self.memoryPressure(event)
        }
        source.activate()
        self.pressure = source
    }

    deinit {
        takeState.cancelActive()
        pressure?.cancel()
    }

    /// Lightweight readiness check: verifies there is no critical memory
    /// pressure and that the model is either already open or a readable local
    /// file with a GGUF header, WITHOUT mapping weights, spawning worker
    /// threads, or compiling Metal pipelines on quiet takes.
    public func isReady() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                guard !isShortOfMemory else {
                    open = nil
                    continuation.resume(returning: false)
                    return
                }
                if open != nil {
                    continuation.resume(returning: true)
                    return
                }
                continuation.resume(returning: Self.hasReadableGGUFHeader(atPath: modelPath.path))
            }
        }
    }

    /// Whether the GGUF model and session are currently mapped and initialized.
    public func isLoaded() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                continuation.resume(returning: open != nil)
            }
        }
    }

    /// Whether the last take was read with what a lesson taught about this person's lips.
    public func isPersonal() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                continuation.resume(returning: open?.isPersonal == true)
            }
        }
    }

    /// Whether the opened GGUF (or supplied fallback) carries both the decoder
    /// dictionary and SentencePiece cutter needed for `say` and `choose`.
    public func hasVocabulary() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                guard let state = opened() else {
                    continuation.resume(returning: false)
                    return
                }
                continuation.resume(returning: state.hasVocabulary)
            }
        }
    }

    /// Maps the local file and faults pages into memory before key release.
    public func prepare() {
        queue.async { [self] in
            if let state = opened() {
                ore_lips_model_read_ahead(state.model)
            }
        }
    }

    /// Ends `take` for good: stops what is being computed for it, refuses what
    /// it still asks for and frees its buffers. Never touches a newer take.
    public func cancel(_ take: DictationSessionID) {
        guard let gen = takeState.end(take) else { return }
        queue.async { [self] in
            guard takeState.isCurrent(gen), let state = open else { return }
            state.streamingGeneration = nil
            state.activeStop = nil
            state.clearDecodeCache()
            state.forgetFilm()
            ore_lips_trim(state.session)
            if closesAfterTake { open = nil }
            closesAfterTake = false
        }
    }

    // MARK: - Incremental front-end streaming (begin / feed / finish)

    /// Starts reading pictures for `take`, from the first one: what it was fed
    /// before is forgotten. `false` when the take is over or a newer one has
    /// the reader.
    public func begin(_ take: DictationSessionID) async -> Bool {
        guard let (gen, stop) = takeState.start(take) else { return false }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async { [self] in
                    guard takeState.isCurrent(gen), !stop.isAsked, let state = opened(), !stop.isAsked else {
                        continuation.resume(returning: false)
                        return
                    }
                    state.clearDecodeCache()
                    state.wear(personal?.part())
                    state.streamingGeneration = nil
                    state.activeStop = stop
                    state.forgetFilm()
                    let status = ore_lips_begin(state.session)
                    if status == ORE_OK {
                        state.streamingGeneration = gen
                        continuation.resume(returning: true)
                    } else {
                        continuation.resume(returning: false)
                    }
                }
            }
        } onCancel: {
            stop.now()
        }
    }

    /// Feeds `frameCount` aligned 96 x 96 grayscale `lip` and `face` frames
    /// (`frameCount * 9216` bytes each) into a take that `begin(_:)` started.
    public func feed(
        lip: [UInt8], face: [UInt8], frameCount: Int, for take: DictationSessionID
    ) async -> Bool {
        guard frameCount >= 0, frameCount <= LipCropSequence.maxFrames else { return false }
        let expectedBytes = frameCount * LipCropSequence.pixelsPerFrame
        guard lip.count == expectedBytes, face.count == expectedBytes else { return false }
        guard let (gen, stop) = takeState.current(take), !stop.isAsked else { return false }
        if frameCount == 0 {
            return await withCheckedContinuation { continuation in
                queue.async { [self] in
                    let ok = takeState.isCurrent(gen) && !stop.isAsked && open?.streamingGeneration == gen
                    continuation.resume(returning: ok)
                }
            }
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async { [self] in
                    continuation.resume(
                        returning: feedOnQueue(
                            lip: lip,
                            face: face,
                            frameCount: frameCount,
                            generation: gen,
                            until: stop
                        )
                    )
                }
            }
        } onCancel: {
            stop.now()
        }
    }

    /// Flushes the ConvNeXt tail, runs the bidirectional Conformer encoder, and
    /// precomputes decoder cross-attention K/V for the frames fed since `begin(_:)`.
    /// If `deadline` is provided and expires, aborts `ore_lips_finish` promptly.
    public func finish(_ take: DictationSessionID, within deadline: Duration? = nil) async -> Bool {
        guard let (gen, stop) = takeState.current(take), !stop.isAsked else { return false }
        if let deadline, deadline <= .zero {
            stop.now()
            return false
        }
        let timer = deadline.map { DeadlineTimer(after: $0) { stop.now() } }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async { [self] in
                    defer { timer?.cancel() }
                    continuation.resume(returning: finishOnQueue(generation: gen, until: stop))
                }
            }
        } onCancel: {
            stop.now()
            timer?.cancel()
        }
    }

    // MARK: - A film that is too long to be read at once

    /// Ends the film of a long take that `begin(_:)` started. Nothing is read yet: `turn(to:of:)`
    /// opens one stretch of it after another.
    public func finishFilm(_ take: DictationSessionID, within deadline: Duration?) async -> Bool {
        guard let (gen, stop) = takeState.current(take), !stop.isAsked else { return false }
        if let deadline, deadline <= .zero {
            stop.now()
            return false
        }
        let timer = deadline.map { DeadlineTimer(after: $0) { stop.now() } }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async { [self] in
                    defer { timer?.cancel() }
                    continuation.resume(returning: finishFilmOnQueue(generation: gen, until: stop))
                }
            }
        } onCancel: {
            stop.now()
            timer?.cancel()
        }
    }

    /// From now on every answer is about these pictures of the film, as if there were no others.
    public func turn(to pictures: Range<Int>, of take: DictationSessionID) -> Bool {
        guard let (gen, stop) = takeState.current(take), !stop.isAsked else { return false }
        return queue.sync { [self] in
            guard takeState.isCurrent(gen), !stop.isAsked, let state = open, let film = state.film else { return false }
            if state.stretch == pictures { return true }
            let width = Int(ore_lips_model_dim(state.model))
            guard !pictures.isEmpty, pictures.lowerBound >= 0, pictures.upperBound * width <= film.count else { return false }
            state.stretch = nil
            state.clearDecodeCache()
            installAbort(on: state.session, stop: stop)
            defer {
                ore_lips_set_abort(state.session, nil, nil)
                withExtendedLifetime(stop) {}
            }
            let status = film[(pictures.lowerBound * width)..<(pictures.upperBound * width)].withUnsafeBufferPointer {
                ore_lips_encode_rows(state.session, $0.baseAddress, Int32(pictures.count), nil)
            }
            if status == ORE_ERR_MEMORY { open = nil }
            guard status == ORE_OK, takeState.isCurrent(gen) else { return false }
            state.stretch = pictures
            return true
        }
    }

    /// What the eyes made of the film that `finishFilm(_:within:)` ended.
    var filmRows: LipRows? {
        queue.sync { [self] in
            guard let state = open, let film = state.film else { return nil }
            return LipRows(reader: ore_lips_model_mark(state.model), width: Int(ore_lips_model_dim(state.model)), numbers: film)
        }
    }

    /// What the reader made of each picture of the film that `finish(_:within:)` ended, for the model that hears
    /// and sees at once (`LipListeners.seeing`). That one learned from the reader as everybody gets it, so where a
    /// part learned this person's lips, the film is read once more without it. The pictures are not.
    public func numbers(of take: DictationSessionID) async -> LipRows? {
        guard let (gen, stop) = takeState.current(take), !stop.isAsked else { return nil }
        return await withCheckedContinuation { continuation in
            queue.async { [self] in
                guard takeState.isCurrent(gen), !stop.isAsked, let state = open, state.film == nil else {
                    return continuation.resume(returning: nil)
                }
                guard state.isPersonal else { return continuation.resume(returning: state.numbers) }
                installAbort(on: state.session, stop: stop)
                defer {
                    ore_lips_set_abort(state.session, nil, nil)
                    withExtendedLifetime(stop) {}
                }
                state.readAsEverybodyDoes { continuation.resume(returning: $0) }
            }
        }
    }

    /// Number of encoded 25 fps frames ready for `say` and `choose`.
    public var frameCount: Int {
        queue.sync { [self] in
            guard let state = open else { return 0 }
            return Int(ore_lips_frames(state.session))
        }
    }

    /// Stage timings (ms) recorded by `ore_lips` for the current/last take.
    public func lastTimings() async -> Timings {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                guard let state = open else {
                    continuation.resume(returning: Timings(frontendMs: 0, encoderMs: 0, decoderMs: 0))
                    return
                }
                var t = ore_lips_timings()
                ore_lips_last_timings(state.session, &t)
                continuation.resume(
                    returning: Timings(
                        frontendMs: t.frontend_ms,
                        encoderMs: t.encoder_ms,
                        decoderMs: t.decoder_ms
                    )
                )
            }
        }
    }

    /// Cancels any active take and releases session buffers and mapped model.
    public func rest() {
        takeState.cancelActive()
        queue.async { [self] in
            open = nil
        }
    }

    // MARK: - LipJoin.LipDecoding

    public var vocabSize: Int {
        queue.sync { [self] in
            guard let state = open else { return 0 }
            return state.vocabSize
        }
    }

    /// Resets beam-search traversal state for `LipJoin.say` while preserving
    /// cached decoder KV-tree nodes computed for the current encoded take so
    /// subsequent `LipJoin.choose` word queries reuse them without recomputation.
    public func reset() {
        queue.sync { [self] in
            guard let state = open else { return }
            if ore_lips_frames(state.session) <= 0 {
                state.clearDecodeCache()
            }
        }
    }

    public func step(parentNode: Int, token: Int) -> (node: Int, logProbs: [Double]) {
        queue.sync { [self] in
            guard let state = open,
                  state.activeStop?.isAsked != true,
                  ore_lips_frames(state.session) > 0
            else {
                return (-1, [])
            }
            let key: [Int]
            if parentNode < 0 {
                key = [token]
            } else if let parentKey = state.nodeToKey[parentNode] {
                key = parentKey + [token]
            } else {
                return (-1, [])
            }
            if let cached = state.decoderTree[key] {
                return cached
            }
            return stepNodeOnQueue(state: state, parentNode: parentNode, token: token, key: key)
                ?? (-1, [])
        }
    }

    /// Several sentences of the search at once. What is known already isn't computed again.
    public func steps(_ asked: [(parentNode: Int, token: Int)]) -> [(node: Int, logProbs: [Double])] {
        queue.sync { [self] in
            guard let state = open,
                  state.activeStop?.isAsked != true,
                  ore_lips_frames(state.session) > 0
            else {
                return asked.map { _ in (-1, []) }
            }
            var missing: [NewNode] = []
            var isNew = Set<[Int]>()
            let keys = asked.map { parentNode, token -> [Int]? in
                guard let parent = parentNode < 0 ? [] : state.nodeToKey[parentNode] else { return nil }
                let key = parent + [token]
                if state.decoderTree[key] == nil, isNew.insert(key).inserted {
                    missing.append(NewNode(parent: parentNode, token: token, key: key))
                }
                return key
            }
            _ = addNodesOnQueue(state: state, missing)
            return keys.map { $0.flatMap { state.decoderTree[$0] } ?? (-1, []) }
        }
    }

    public func piece(_ id: Int) -> String {
        queue.sync { [self] in
            guard let state = open, id >= 0, id < state.dictPieces.count else { return "" }
            return state.dictPieces[id]
        }
    }

    // MARK: - LipJoin.LipWordScoring

    public var initialPrefix: [Int] { [] }

    /// Scores `word` after decoder piece prefix `prefix`, matching
    /// `files/scripts/fuse.py`'s `Lips.word` (`-12.0` per-piece/unk floor and
    /// `-20.0` per-word floor, memoized on `(prefix, word)`).
    public func word(after prefix: [Int], word: String) -> (score: Double, next: [Int]) {
        queue.sync { [self] in
            guard let state = open,
                  state.activeStop?.isAsked != true,
                  ore_lips_frames(state.session) > 0,
                  let cutter = state.cutter,
                  !state.dictLookup.isEmpty
            else {
                return (Self.noAnswer, prefix)
            }
            let memoKey = WordMemoKey(prefix: prefix, word: word)
            if let cached = state.wordMemo[memoKey] {
                return cached
            }
            let ids = Self.pieces(of: word, state: state, cutter: cutter)

            var total = 0.0
            var cur = prefix
            for tokenID in ids {
                guard let curEntry = ensurePrefixOnQueue(state: state, prefix: cur) else {
                    return (Self.noAnswer, cur)
                }
                if tokenID != Self.dictUnkToken && tokenID >= 0 && tokenID < curEntry.logProbs.count {
                    total += max(curEntry.logProbs[tokenID], Self.pieceFloor)
                } else {
                    total += Self.pieceFloor
                }
                let nextPrefix = cur + [tokenID]
                let nextKey = [Self.decoderStartToken] + nextPrefix
                if state.decoderTree[nextKey] == nil {
                    guard stepNodeOnQueue(state: state, parentNode: curEntry.node, token: tokenID, key: nextKey) != nil
                    else {
                        return (Self.noAnswer, cur)
                    }
                }
                cur = nextPrefix
            }
            let result = (max(total, Self.wordFloor), cur)
            state.wordMemo[memoKey] = result
            return result
        }
    }

    private static func pieces(of word: String, state: Open, cutter: SentencePieceCutter) -> [Int] {
        if let known = state.wordIDsCache[word] { return known }
        let encoded = cutter.encodeDictIDs(word, dict: state.dictLookup, unkID: dictUnkToken)
        state.wordIDsCache[word] = encoded
        return encoded
    }

    /// Every place in these sentences that `word(after:word:)` and `end(after:)` will
    /// ask for, computed together.
    public func expect(_ sentences: [[String]]) {
        queue.sync { [self] in
            guard let state = open,
                  state.activeStop?.isAsked != true,
                  ore_lips_frames(state.session) > 0,
                  let cutter = state.cutter,
                  !state.dictLookup.isEmpty
            else { return }
            let most = Int(ORE_LIPS_MAX_NEXT)
            var fresh: [NewNode] = []
            var places: [[Int]: Int] = [:]
            for sentence in sentences {
                var key: [Int] = [], parent = -1
                for token in [Self.decoderStartToken] + sentence.flatMap({ Self.pieces(of: $0, state: state, cutter: cutter) }) {
                    guard token >= 0, token < state.vocabSize else { break }
                    key.append(token)
                    if let known = state.decoderTree[key]?.node ?? places[key] {
                        parent = known
                        continue
                    }
                    if fresh.count == most {
                        guard addNodesOnQueue(state: state, fresh) else { return }
                        (fresh, places) = ([], [:])
                    }
                    let node = Int(ore_lips_next_node(state.session)) + fresh.count
                    fresh.append(NewNode(parent: parent, token: token, key: key))
                    places[key] = node
                    parent = node
                }
            }
            _ = addNodesOnQueue(state: state, fresh)
        }
    }

    /// Scores end-of-sentence (`</s>`, token 2) after `prefix`, matching
    /// `files/scripts/fuse.py`'s `Lips.end` (`-12.0` floor).
    public func end(after prefix: [Int]) -> Double {
        queue.sync { [self] in
            guard let state = open,
                  state.activeStop?.isAsked != true,
                  ore_lips_frames(state.session) > 0,
                  let entry = ensurePrefixOnQueue(state: state, prefix: prefix),
                  entry.logProbs.count > Self.decoderStartToken
            else {
                return Self.noAnswer
            }
            return max(entry.logProbs[Self.decoderStartToken], Self.endFloor)
        }
    }

    // MARK: - Queue-confined helpers

    private func feedOnQueue(
        lip: [UInt8],
        face: [UInt8],
        frameCount: Int,
        generation: UInt64,
        until stop: Stop
    ) -> Bool {
        guard takeState.isCurrent(generation),
              !stop.isAsked,
              let state = open,
              state.streamingGeneration == generation
        else {
            return false
        }
        installAbort(on: state.session, stop: stop)
        defer {
            ore_lips_set_abort(state.session, nil, nil)
            withExtendedLifetime(stop) {}
        }
        let status = lip.withUnsafeBufferPointer { lipBuf in
            face.withUnsafeBufferPointer { faceBuf in
                ore_lips_feed(state.session, lipBuf.baseAddress, faceBuf.baseAddress, Int32(frameCount))
            }
        }
        if status == ORE_ERR_MEMORY {
            open = nil
            return false
        }
        if status != ORE_OK {
            state.streamingGeneration = nil
            return false
        }
        state.received += frameCount
        return takeState.isCurrent(generation)
    }

    private func finishOnQueue(generation: UInt64, until stop: Stop) -> Bool {
        guard takeState.isCurrent(generation),
              !stop.isAsked,
              let state = open,
              state.streamingGeneration == generation
        else {
            return false
        }
        state.streamingGeneration = nil
        state.clearDecodeCache()
        installAbort(on: state.session, stop: stop)
        defer {
            ore_lips_set_abort(state.session, nil, nil)
            withExtendedLifetime(stop) {}
        }
        let status = ore_lips_finish(state.session, nil)
        if status == ORE_ERR_MEMORY {
            open = nil
            return false
        }
        return status == ORE_OK && takeState.isCurrent(generation)
    }

    private func finishFilmOnQueue(generation: UInt64, until stop: Stop) -> Bool {
        guard takeState.isCurrent(generation), !stop.isAsked, let state = open,
              state.streamingGeneration == generation else { return false }
        state.streamingGeneration = nil
        state.clearDecodeCache()
        installAbort(on: state.session, stop: stop)
        defer {
            ore_lips_set_abort(state.session, nil, nil)
            withExtendedLifetime(stop) {}
        }
        let count = state.received, width = Int(ore_lips_model_dim(state.model))
        var rows = [Float](repeating: 0, count: count * width)
        let status = ore_lips_finish_rows(state.session, &rows, Int32(count))
        if status == ORE_ERR_MEMORY {
            open = nil
            return false
        }
        guard status == ORE_OK, count > 0, takeState.isCurrent(generation) else { return false }
        state.film = rows
        return true
    }

    private func installAbort(on session: OpaquePointer, stop: Stop) {
        ore_lips_set_abort(session, { user in
            guard let user else { return 0 }
            return Unmanaged<Stop>.fromOpaque(user).takeUnretainedValue().isAsked ? 1 : 0
        }, Unmanaged.passUnretained(stop).toOpaque())
    }

    private func ensurePrefixOnQueue(state: Open, prefix: [Int]) -> (node: Int, logProbs: [Double])? {
        let fullKey = [Self.decoderStartToken] + prefix
        if let existing = state.decoderTree[fullKey] {
            return existing
        }
        var ancestorLen = 0
        var curEntry: (node: Int, logProbs: [Double])
        if let root = state.decoderTree[[Self.decoderStartToken]] {
            curEntry = root
        } else {
            guard let root = stepNodeOnQueue(
                state: state,
                parentNode: -1,
                token: Self.decoderStartToken,
                key: [Self.decoderStartToken]
            ) else {
                return nil
            }
            curEntry = root
        }
        for len in stride(from: prefix.count - 1, through: 1, by: -1) {
            let subKey = [Self.decoderStartToken] + Array(prefix.prefix(len))
            if let hit = state.decoderTree[subKey] {
                curEntry = hit
                ancestorLen = len
                break
            }
        }
        for idx in ancestorLen..<prefix.count {
            let tok = prefix[idx]
            let stepKey = [Self.decoderStartToken] + Array(prefix.prefix(idx + 1))
            guard let nextEntry = stepNodeOnQueue(
                state: state,
                parentNode: curEntry.node,
                token: tok,
                key: stepKey
            ) else {
                return nil
            }
            curEntry = nextEntry
        }
        return curEntry
    }

    private struct NewNode {
        /// A node there is, or one that stands before this one in the same call.
        let parent: Int
        let token: Int
        let key: [Int]
    }

    private func stepNodeOnQueue(
        state: Open,
        parentNode: Int,
        token: Int,
        key: [Int]
    ) -> (node: Int, logProbs: [Double])? {
        guard addNodesOnQueue(state: state, [NewNode(parent: parentNode, token: token, key: key)]) else { return nil }
        return state.decoderTree[key]
    }

    /// Computes these places of the decoder in one go. All of them or none.
    private func addNodesOnQueue(state: Open, _ fresh: [NewNode]) -> Bool {
        let vocab = state.vocabSize
        guard vocab > 0, !fresh.isEmpty, fresh.allSatisfy({ $0.token >= 0 && $0.token < vocab }) else { return false }
        if let stop = state.activeStop {
            if stop.isAsked { return false }
            installAbort(on: state.session, stop: stop)
        }
        defer {
            if state.activeStop != nil {
                ore_lips_set_abort(state.session, nil, nil)
            }
        }
        let parents = fresh.map { Int32($0.parent) }, tokens = fresh.map { Int32($0.token) }
        var chances = [Float](repeating: 0, count: vocab * fresh.count)
        var nodes = [Int32](repeating: -1, count: fresh.count)
        let status = ore_lips_next_many(state.session, Int32(fresh.count), parents, tokens, &chances, &nodes)
        if status == ORE_ERR_MEMORY { open = nil }
        guard status == ORE_OK else { return false }
        for (row, new) in fresh.enumerated() {
            let node = Int(nodes[row])
            state.decoderTree[new.key] = (node, chances[row * vocab ..< (row + 1) * vocab].map(Double.init))
            state.nodeToKey[node] = new.key
        }
        return true
    }

    private func opened() -> Open? {
        guard !isShortOfMemory else {
            open = nil
            return nil
        }
        if open == nil {
            guard Self.isRegularFile(modelPath.path) else { return nil }
            open = Open(
                path: modelPath.path,
                fallbackDictPieces: fallbackDictPieces,
                fallbackCutter: fallbackCutter
            )
        }
        return open
    }

    /// The system asks for memory back, as it does whenever something big is built. The take
    /// that is being read keeps the reader until it is over, unless the Mac is at its limit.
    func memoryPressure(_ event: DispatchSource.MemoryPressureEvent) {
        isShortOfMemory = event.contains(.critical)
        closesAfterTake = event.contains(.warning) && takeState.isBusy
        if !event.contains(.normal), !closesAfterTake || isShortOfMemory {
            takeState.cancelActive()
            open = nil
        }
    }

    private static func isRegularFile(_ path: String) -> Bool {
        let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isRegularFileKey])
        return values?.isRegularFile == true
    }

    private static func hasReadableGGUFHeader(atPath path: String) -> Bool {
        guard isRegularFile(path),
              let handle = FileHandle(forReadingAtPath: path)
        else {
            return false
        }
        defer { try? handle.close() }
        guard let magic = try? handle.read(upToCount: 4), magic.count == 4 else {
            return false
        }
        return magic.elementsEqual([0x47, 0x47, 0x55, 0x46])  // "GGUF"
    }

    private static func dispatchDeadline(after duration: Duration) -> DispatchTime {
        let (sec, atto) = duration.components
        let nsFromSec = max(0, sec).multipliedReportingOverflow(by: 1_000_000_000)
        let nsFromAtto = max(0, atto / 1_000_000_000)
        if nsFromSec.overflow { return .now() + .seconds(3600) }
        let total = nsFromSec.partialValue.addingReportingOverflow(nsFromAtto)
        if total.overflow || total.partialValue > Int64(Int.max) {
            return .now() + .seconds(3600)
        }
        return .now() + .nanoseconds(Int(max(1, total.partialValue)))
    }

    private struct WordMemoKey: Hashable {
        let prefix: [Int]
        let word: String
    }

    private final class Open {
        let model: OpaquePointer
        let session: OpaquePointer
        let vocabSize: Int
        let dictPieces: [String]
        let dictLookup: [String: Int]
        let cutter: SentencePieceCutter?

        var streamingGeneration: UInt64?
        var activeStop: Stop?
        /// How many pictures the running film has.
        var received = 0
        /// What the eyes made of a long film, and the stretch of it that is open.
        var film: [Float]?
        var stretch: Range<Int>?

        // What learned this person's lips: the part that was asked for last, and what the engine made of it.
        private var personal: PersonalLips.Part?
        private var learned: OpaquePointer?

        // Per-model word -> Fairseq token IDs cache (valid for model lifetime).
        var wordIDsCache: [String: [Int]] = [:]

        // Per-take decoder KV-cache index & word-score memo (cleared on each take).
        var decoderTree: [[Int]: (node: Int, logProbs: [Double])] = [:]
        var nodeToKey: [Int: [Int]] = [:]
        var wordMemo: [WordMemoKey: (score: Double, next: [Int])] = [:]

        var hasVocabulary: Bool {
            dictPieces.count == vocabSize && vocabSize > 0 && cutter != nil
        }

        init?(path: String, fallbackDictPieces: [String]?, fallbackCutter: SentencePieceCutter?) {
            guard let model = ore_lips_model_open(path, nil) else { return nil }
            guard let session = ore_lips_open(model, 0) else {
                ore_lips_model_close(model)
                return nil
            }
            self.model = model
            self.session = session
            let v = Int(ore_lips_model_vocab(model))
            self.vocabSize = v

            if ore_lips_model_has_dict(model) != 0 {
                var pieces: [String] = []
                pieces.reserveCapacity(v)
                var ok = true
                for i in 0..<v {
                    if let p = Self.readDictPiece(model: model, id: Int32(i)) {
                        pieces.append(p)
                    } else {
                        ok = false
                        break
                    }
                }
                self.dictPieces = ok ? pieces : []
            } else if let fallbackDictPieces, fallbackDictPieces.count == v {
                self.dictPieces = fallbackDictPieces
            } else {
                self.dictPieces = []
            }
            self.dictLookup = SentencePieceCutter.buildDictTable(self.dictPieces)

            var spmInfo = ore_lips_spm_info()
            if ore_lips_model_spm_info(model, &spmInfo) == ORE_OK, spmInfo.count > 0 {
                let count = Int(spmInfo.count)
                var entries: [SentencePieceCutter.Entry] = []
                entries.reserveCapacity(count)
                var ok = true
                for i in 0..<count {
                    if let entry = Self.readSpmPiece(model: model, index: Int32(i)) {
                        entries.append(entry)
                    } else {
                        ok = false
                        break
                    }
                }
                if ok {
                    let normName = withUnsafePointer(to: spmInfo.normalizer_name) { ptr in
                        ptr.withMemoryRebound(to: CChar.self, capacity: 64) { cstr in
                            String(cString: cstr)
                        }
                    }
                    let spec = SentencePieceCutter.Spec(
                        modelType: SentencePieceCutter.ModelType(rawValue: Int(spmInfo.model_type)) ?? .unigram,
                        unkID: Int(spmInfo.unk_id),
                        byteFallback: spmInfo.byte_fallback != 0,
                        addDummyPrefix: spmInfo.add_dummy_prefix != 0,
                        removeExtraWhitespaces: spmInfo.remove_extra_whitespaces != 0,
                        escapeWhitespaces: spmInfo.escape_whitespaces != 0,
                        treatWhitespaceAsSuffix: spmInfo.treat_whitespace_as_suffix != 0,
                        normalizerName: normName
                    )
                    self.cutter = SentencePieceCutter(entries: entries, spec: spec)
                } else {
                    self.cutter = fallbackCutter
                }
            } else {
                self.cutter = fallbackCutter
            }
        }

        func forgetFilm() {
            (received, film, stretch) = (0, nil, nil)
        }

        deinit {
            takeOff()
            ore_lips_close(session)
            ore_lips_model_close(model)
        }

        /// Reads with this part from now on, or as everybody does if there is none. One that is
        /// broken or belongs to another reader is refused, once, until another takes its place.
        func wear(_ part: PersonalLips.Part?) {
            guard part != personal else { return }
            takeOff()
            personal = part
            guard let part, part.isWhole(), let learned = ore_lips_learned_open(model, part.file.path, nil) else { return }
            self.learned = learned
            if ore_lips_wear(session, learned) != ORE_OK { takeOff() }
        }

        var isPersonal: Bool { learned != nil }

        /// What was made of the film that is open.
        var numbers: LipRows? { copy(ore_lips_enc(session)) }

        private func copy(_ first: UnsafePointer<Float>?) -> LipRows? {
            let width = Int(ore_lips_model_dim(model)), count = Int(ore_lips_frames(session)) * width
            guard let first, count > 0 else { return nil }
            return LipRows(reader: ore_lips_model_mark(model), width: width, numbers: Array(UnsafeBufferPointer(start: first, count: count)))
        }

        /// The same without the part. Whoever waits for it has it before the part is on again, and then the film is open as before.
        func readAsEverybodyDoes(_ answer: (LipRows?) -> Void) {
            guard let learned, let eyes = copy(ore_lips_rows(session))?.numbers else { return answer(nil) }
            let count = Int32(ore_lips_frames(session))
            clearDecodeCache()
            let isRead = ore_lips_wear(session, nil) == ORE_OK && ore_lips_encode_rows(session, eyes, count, nil) == ORE_OK
            answer(isRead ? numbers : nil)
            if ore_lips_wear(session, learned) != ORE_OK { takeOff() }
            _ = ore_lips_encode_rows(session, eyes, count, nil)
        }

        private func takeOff() {
            guard let learned else { return }
            ore_lips_wear(session, nil)
            ore_lips_learned_close(learned)
            self.learned = nil
        }

        func clearDecodeCache() {
            decoderTree.removeAll(keepingCapacity: true)
            nodeToKey.removeAll(keepingCapacity: true)
            wordMemo.removeAll(keepingCapacity: true)
        }

        private static func readDictPiece(model: OpaquePointer, id: Int32) -> String? {
            let len = Int(ore_lips_model_dict_piece(model, id, nil, 0))
            guard len >= 0 else { return nil }
            var buf = [CChar](repeating: 0, count: len + 1)
            let written = buf.withUnsafeMutableBufferPointer { ptr in
                ore_lips_model_dict_piece(model, id, ptr.baseAddress, ptr.count)
            }
            guard Int(written) == len else { return nil }
            return buf.withUnsafeBufferPointer { ptr in
                guard let base = ptr.baseAddress else { return "" }
                return String(cString: base)
            }
        }

        private static func readSpmPiece(model: OpaquePointer, index: Int32) -> SentencePieceCutter.Entry? {
            var score: Float = 0
            var rawType: UInt32 = 1
            let len = Int(ore_lips_model_spm_piece(model, index, nil, 0, &score, &rawType))
            guard len >= 0 else { return nil }
            var buf = [CChar](repeating: 0, count: len + 1)
            let written = buf.withUnsafeMutableBufferPointer { ptr in
                ore_lips_model_spm_piece(model, index, ptr.baseAddress, ptr.count, &score, &rawType)
            }
            guard Int(written) == len else { return nil }
            let text = buf.withUnsafeBufferPointer { ptr in
                guard let base = ptr.baseAddress else { return "" }
                return String(cString: base)
            }
            let kind = SentencePieceCutter.PieceType(rawValue: rawType) ?? .normal
            return SentencePieceCutter.Entry(piece: text, score: score, type: kind)
        }
    }

    private final class Stop: @unchecked Sendable {
        private let lock = NSLock()
        private var asked = false
        var isAsked: Bool { lock.withLock { asked } }
        func now() { lock.withLock { asked = true } }
    }

    /// Whose turn it is. `generation` moves on with every start and every end.
    private final class TakeCoordinator: @unchecked Sendable {
        private let lock = NSLock()
        private var generation: UInt64 = 0
        private var take: DictationSessionID?
        private var ended: DictationSessionID?
        private var activeStop: Stop?

        func start(_ newTake: DictationSessionID) -> (generation: UInt64, stop: Stop)? {
            lock.withLock {
                if let ended, newTake <= ended { return nil }
                if let take, newTake < take { return nil }
                activeStop?.now()
                generation &+= 1
                let stop = Stop()
                take = newTake
                activeStop = stop
                return (generation, stop)
            }
        }

        func current(_ asked: DictationSessionID) -> (generation: UInt64, stop: Stop)? {
            lock.withLock {
                guard asked == take, let activeStop else { return nil }
                return (generation, activeStop)
            }
        }

        /// Nil when the reader isn't this take's, so there is nothing to free.
        func end(_ asked: DictationSessionID) -> UInt64? {
            lock.withLock {
                if ended.map({ $0 < asked }) ?? true { ended = asked }
                guard asked == take else { return nil }
                activeStop?.now()
                generation &+= 1
                take = nil
                activeStop = nil
                return generation
            }
        }

        @discardableResult
        func cancelActive() -> UInt64 {
            lock.withLock {
                activeStop?.now()
                generation &+= 1
                take = nil
                activeStop = nil
                return generation
            }
        }

        var isBusy: Bool { lock.withLock { take != nil } }

        func isCurrent(_ gen: UInt64) -> Bool {
            lock.withLock { generation == gen }
        }
    }

    private final class DeadlineTimer: @unchecked Sendable {
        private let lock = NSLock()
        private var source: DispatchSourceTimer?

        init(after duration: Duration, onExpire: @escaping @Sendable () -> Void) {
            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInitiated))
            timer.schedule(deadline: OreLipsReader.dispatchDeadline(after: duration))
            timer.setEventHandler {
                onExpire()
            }
            self.source = timer
            timer.resume()
        }

        func cancel() {
            let src = lock.withLock { () -> DispatchSourceTimer? in
                let current = source
                source = nil
                return current
            }
            src?.cancel()
        }

        deinit {
            cancel()
        }
    }
}
#endif
