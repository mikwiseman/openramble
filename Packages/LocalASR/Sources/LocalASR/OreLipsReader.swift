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
/// Supports both one-shot (`encode(_:within:)`) and incremental front-end
/// feeding (`begin()` -> `feed(...)` while the dictation key is held ->
/// `finish(within:)` on release), and fulfills `LipJoin.LipDecoding` and
/// `LipJoin.LipWordScoring` using the `dict.wrd.txt` and `spm.model` tables
/// embedded in the same GGUF.
///
/// Starting a new take (`begin()` or `encode(...)`) or calling
/// `cancelCurrentTake()` immediately signals the engine's abort callback for
/// any in-flight take and advances a take generation counter so stale work
/// cannot queue behind or corrupt the newer take.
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
    private let fallbackDictPieces: [String]?
    private let fallbackCutter: SentencePieceCutter?
    private let queue = DispatchQueue(label: "is.waiwai.dictation.lip-reader", qos: .userInitiated)
    private let takeState = TakeCoordinator()
    private var open: Open?
    private var pressure: DispatchSourceMemoryPressure?
    private var isShortOfMemory = false

    /// Root token expected by Fairseq's FLARE Transformer decoder (`</s>`).
    private static let decoderStartToken = 2
    /// `<unk>` token ID in Fairseq's FLARE dictionary.
    private static let dictUnkToken = 3
    /// Per-piece log-probability floor matching `files/scripts/fuse.py` line 45.
    private static let pieceFloor = -12.0
    /// Per-word log-probability floor matching `files/scripts/fuse.py` line 49.
    private static let wordFloor = -20.0
    /// End-of-sentence log-probability floor matching `files/scripts/fuse.py` line 51.
    private static let endFloor = -12.0

    public init(
        modelPath: LipReadingPolicy.LocalModelPath,
        fallbackDictPieces: [String]? = nil,
        fallbackCutter: SentencePieceCutter? = nil
    ) {
        self.modelPath = modelPath
        self.fallbackDictPieces = fallbackDictPieces
        self.fallbackCutter = fallbackCutter
        let source = DispatchSource.makeMemoryPressureSource(eventMask: .all, queue: queue)
        source.setEventHandler { [weak self, weak source] in
            guard let self, let event = source?.data else { return }
            self.handleMemoryPressure(event)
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

    /// Immediately aborts any in-flight encode/feed/finish/decode work,
    /// invalidates the active take generation so stale callbacks are ignored,
    /// and trims temporary session scratch if no newer take has begun.
    public func cancelCurrentTake() {
        let gen = takeState.cancelActive()
        queue.async { [self] in
            guard takeState.isCurrent(gen), let state = open else { return }
            state.streamingGeneration = nil
            state.activeStop = nil
            state.clearDecodeCache()
            ore_lips_trim(state.session)
        }
    }

    // MARK: - Incremental front-end streaming (begin / feed / finish)

    /// Starts an incremental take so ConvNeXt front-end work runs while the
    /// dictation key is held. Immediately cancels any earlier in-flight take.
    public func begin() async -> Bool {
        let (gen, stop) = takeState.startNewTake()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async { [self] in
                    guard takeState.isCurrent(gen), !stop.isAsked, let state = opened() else {
                        continuation.resume(returning: false)
                        return
                    }
                    state.clearDecodeCache()
                    state.streamingGeneration = nil
                    state.activeStop = stop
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
    /// (`frameCount * 9216` bytes each) into an active `begin()` take.
    public func feed(lip: [UInt8], face: [UInt8], frameCount: Int) async -> Bool {
        guard frameCount >= 0, frameCount <= LipCropSequence.maxFrames else { return false }
        let expectedBytes = frameCount * LipCropSequence.pixelsPerFrame
        guard lip.count == expectedBytes, face.count == expectedBytes else { return false }
        let (gen, activeStop) = takeState.currentTake()
        guard let stop = activeStop, !stop.isAsked else { return false }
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

    /// Convenience overload feeding a `LipCropSequence` chunk into an active
    /// `begin()` take (does not require every chunk to contain a detected face).
    public func feed(_ crops: LipCropSequence) async -> Bool {
        await feed(lip: crops.lip, face: crops.face, frameCount: crops.frameCount)
    }

    /// Flushes the ConvNeXt tail, runs the bidirectional Conformer encoder, and
    /// precomputes decoder cross-attention K/V for the frames fed since `begin()`.
    /// If `deadline` is provided and expires, aborts `ore_lips_finish` promptly.
    public func finish(within deadline: Duration? = nil) async -> Bool {
        let (gen, activeStop) = takeState.currentTake()
        guard let stop = activeStop, !stop.isAsked else { return false }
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

    /// Encodes a validated crop sequence at once in memory. Produces
    /// bit-identical encoder output to `begin()` + `feed(...)` + `finish()`.
    /// Immediately cancels any earlier in-flight take.
    public func encode(_ crops: LipCropSequence, within deadline: Duration? = nil) async -> Bool {
        guard crops.isValid else { return false }
        if let deadline, deadline <= .zero { return false }
        let (gen, stop) = takeState.startNewTake()
        let timer = deadline.map { DeadlineTimer(after: $0) { stop.now() } }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async { [self] in
                    defer { timer?.cancel() }
                    continuation.resume(returning: encodeOnQueue(crops, generation: gen, until: stop))
                }
            }
        } onCancel: {
            stop.now()
            timer?.cancel()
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
                return (Self.wordFloor, prefix)
            }
            let memoKey = WordMemoKey(prefix: prefix, word: word)
            if let cached = state.wordMemo[memoKey] {
                return cached
            }
            let ids: [Int]
            if let cachedIDs = state.wordIDsCache[word] {
                ids = cachedIDs
            } else {
                let encoded = cutter.encodeDictIDs(word, dict: state.dictLookup, unkID: Self.dictUnkToken)
                state.wordIDsCache[word] = encoded
                ids = encoded
            }

            var total = 0.0
            var cur = prefix
            for tokenID in ids {
                guard let curEntry = ensurePrefixOnQueue(state: state, prefix: cur) else {
                    return (Self.wordFloor, cur)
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
                        return (Self.wordFloor, cur)
                    }
                }
                cur = nextPrefix
            }
            let result = (max(total, Self.wordFloor), cur)
            state.wordMemo[memoKey] = result
            return result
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
                return Self.endFloor
            }
            return max(entry.logProbs[Self.decoderStartToken], Self.endFloor)
        }
    }

    // MARK: - Queue-confined helpers

    private func encodeOnQueue(_ crops: LipCropSequence, generation: UInt64, until stop: Stop) -> Bool {
        guard takeState.isCurrent(generation), !stop.isAsked, let state = opened() else { return false }
        state.clearDecodeCache()
        state.streamingGeneration = nil
        state.activeStop = stop
        installAbort(on: state.session, stop: stop)
        defer {
            ore_lips_set_abort(state.session, nil, nil)
            withExtendedLifetime(stop) {}
        }
        let status = crops.lip.withUnsafeBufferPointer { lipBuf in
            crops.face.withUnsafeBufferPointer { faceBuf in
                ore_lips_encode(state.session, lipBuf.baseAddress, faceBuf.baseAddress, Int32(crops.frameCount), nil)
            }
        }
        if status == ORE_ERR_MEMORY {
            open = nil
            return false
        }
        return status == ORE_OK && takeState.isCurrent(generation)
    }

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

    private func stepNodeOnQueue(
        state: Open,
        parentNode: Int,
        token: Int,
        key: [Int]
    ) -> (node: Int, logProbs: [Double])? {
        let v = state.vocabSize
        guard v > 0, token >= 0, token < v else { return nil }
        if let stop = state.activeStop {
            if stop.isAsked { return nil }
            installAbort(on: state.session, stop: stop)
        }
        defer {
            if state.activeStop != nil {
                ore_lips_set_abort(state.session, nil, nil)
            }
        }
        var logpFloat = Array<Float>(repeating: 0, count: v)
        var outNode: Int32 = -1
        let status = logpFloat.withUnsafeMutableBufferPointer { ptr in
            ore_lips_next(state.session, Int32(parentNode), Int32(token), ptr.baseAddress, &outNode)
        }
        if status == ORE_ERR_MEMORY {
            open = nil
            return nil
        }
        guard status == ORE_OK, outNode >= 0 else { return nil }
        let nodeID = Int(outNode)
        let logProbs = logpFloat.map { Double($0) }
        let entry = (node: nodeID, logProbs: logProbs)
        state.decoderTree[key] = entry
        state.nodeToKey[nodeID] = key
        return entry
    }

    private func opened() -> Open? {
        guard !isShortOfMemory else {
            open = nil
            return nil
        }
        if open == nil {
            open = Open(
                path: modelPath.path,
                fallbackDictPieces: fallbackDictPieces,
                fallbackCutter: fallbackCutter
            )
        }
        return open
    }

    private func handleMemoryPressure(_ event: DispatchSource.MemoryPressureEvent) {
        isShortOfMemory = event.contains(.critical)
        if !event.contains(.normal) {
            takeState.cancelActive()
            open = nil
        }
    }

    private static func hasReadableGGUFHeader(atPath path: String) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir),
              !isDir.boolValue,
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

        deinit {
            ore_lips_close(session)
            ore_lips_model_close(model)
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

    private final class TakeCoordinator: @unchecked Sendable {
        private let lock = NSLock()
        private var generation: UInt64 = 0
        private var activeStop: Stop?

        func startNewTake() -> (generation: UInt64, stop: Stop) {
            lock.withLock {
                activeStop?.now()
                generation &+= 1
                let stop = Stop()
                activeStop = stop
                return (generation, stop)
            }
        }

        func currentTake() -> (generation: UInt64, stop: Stop?) {
            lock.withLock { (generation, activeStop) }
        }

        @discardableResult
        func cancelActive() -> UInt64 {
            lock.withLock {
                activeStop?.now()
                generation &+= 1
                activeStop = nil
                return generation
            }
        }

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
