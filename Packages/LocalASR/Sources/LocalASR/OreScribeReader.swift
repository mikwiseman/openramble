#if os(macOS)
import DictationCore
import Foundation
import ORE

/// One top-K acoustic candidate token at an emitted Scribe decode step.
public struct ScribeTokenCandidate: Sendable, Equatable {
    public let tokenID: Int32
    /// Decoded piece text (SentencePiece U+2581 expanded to " "), or the raw
    /// piece label for control/unknown tokens.
    public let piece: String
    /// Log-softmax probability (<= 0).
    public let logprob: Float
    /// Whether this non-special piece starts a new word (begins with U+2581).
    public let startsWord: Bool
    /// Whether this piece is a control or unknown special token.
    public let isSpecial: Bool

    public init(
        tokenID: Int32,
        piece: String,
        logprob: Float,
        startsWord: Bool,
        isSpecial: Bool
    ) {
        self.tokenID = tokenID
        self.piece = piece
        self.logprob = logprob
        self.startsWord = startsWord
        self.isSpecial = isSpecial
    }
}

/// Per-emitted-token top-5 acoustic uncertainty from Scribe's decoder.
public struct ScribeTokenUncertainty: Sendable, Equatable {
    /// Emitted token ID (matches `candidates[0].tokenID` when non-empty).
    public let tokenID: Int32
    /// Top-K candidates (up to 5) sorted by descending `logprob`.
    public let candidates: [ScribeTokenCandidate]
    /// `candidates[0].logprob - candidates[1].logprob` (>= 0).
    public let margin: Float
    /// Full-vocabulary Shannon entropy in nats (>= 0).
    public let entropy: Float
    /// Cross-attention aligned 80 ms encoder frame index.
    public let pieceFrame: Float

    public init(
        tokenID: Int32,
        candidates: [ScribeTokenCandidate],
        margin: Float,
        entropy: Float,
        pieceFrame: Float
    ) {
        self.tokenID = tokenID
        self.candidates = candidates
        self.margin = margin
        self.entropy = entropy
        self.pieceFrame = pieceFrame
    }
}

/// Word-level acoustic uncertainty aggregated over the emitted Scribe tokens
/// forming one whitespace-delimited surface word in the transcript.
public struct ScribeWordUncertainty: Sendable, Equatable {
    /// Whitespace-delimited surface word matching Scribe's transcript.
    public let word: String
    /// Minimum top-1/top-2 logprob margin (nats) across constituent tokens.
    public let minTokenMargin: Float
    /// Minimum top-1 log-probability across constituent tokens.
    public let minTokenLogprob: Float
    /// Sum of top-1 log-probabilities across constituent tokens.
    public let sumTokenLogprob: Float
    /// Maximum full-vocabulary Shannon entropy (nats) across constituent tokens.
    public let maxTokenEntropy: Float
    /// Minimum aligned 80 ms encoder frame index across constituent tokens.
    public let startFrame: Float
    /// Maximum aligned 80 ms encoder frame index across constituent tokens.
    public let endFrame: Float
    /// Emitted token uncertainties contributing to this word (in decode order).
    public let tokens: [ScribeTokenUncertainty]

    public init(
        word: String,
        minTokenMargin: Float,
        minTokenLogprob: Float,
        sumTokenLogprob: Float,
        maxTokenEntropy: Float,
        startFrame: Float,
        endFrame: Float,
        tokens: [ScribeTokenUncertainty]
    ) {
        self.word = word
        self.minTokenMargin = minTokenMargin
        self.minTokenLogprob = minTokenLogprob
        self.sumTokenLogprob = sumTokenLogprob
        self.maxTokenEntropy = maxTokenEntropy
        self.startFrame = startFrame
        self.endFrame = endFrame
        self.tokens = tokens
    }

    /// Approximate word start time in milliseconds (80 ms per encoder frame).
    public var startMs: Int { max(0, Int((startFrame * 80.0).rounded())) }
    /// Approximate word end time in milliseconds (80 ms per encoder frame).
    public var endMs: Int { max(startMs, Int(((endFrame + 1.0) * 80.0).rounded())) }

    /// Runner-up surface word alternatives produced by substituting the weakest
    /// (minimum-margin) token in this word with its non-special top-2..5 candidates.
    public var alternatives: [String] {
        guard !tokens.isEmpty else { return [] }
        var weakestIndex = 0
        for idx in 1..<tokens.count {
            let cur = tokens[idx], best = tokens[weakestIndex]
            if cur.margin < best.margin || (cur.margin == best.margin && cur.entropy > best.entropy) {
                weakestIndex = idx
            }
        }
        let weakest = tokens[weakestIndex]
        var seen: Set<String> = [word]
        var out: [String] = []
        for cand in weakest.candidates.dropFirst() where !cand.isSpecial {
            var joined = ""
            for (idx, tok) in tokens.enumerated() {
                let piece = idx == weakestIndex ? cand.piece : (tok.candidates.first?.piece ?? "")
                joined.append(piece)
            }
            let trimmed = joined.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, seen.insert(trimmed).inserted {
                out.append(trimmed)
            }
            if tokens.count > 1, weakestIndex == 0 {
                let standalone = cand.piece.trimmingCharacters(in: .whitespacesAndNewlines)
                if !standalone.isEmpty, seen.insert(standalone).inserted {
                    out.append(standalone)
                }
            }
        }
        return out
    }

    struct RawPiece: Sendable, Equatable {
        let bytes: [UInt8]
        let isSpecial: Bool
    }

    /// Groups emitted token uncertainties into whitespace-delimited surface words
    /// matching `ore_scribe.c`'s `text_piece` + `text_tidy` word boundaries.
    static func group(
        tokens: [ScribeTokenUncertainty],
        rawPiece: (Int32) -> RawPiece
    ) -> [ScribeWordUncertainty] {
        var words: [ScribeWordUncertainty] = []
        var curBytes: [UInt8] = []
        var curTokens: [ScribeTokenUncertainty] = []

        func flush() {
            guard !curBytes.isEmpty, !curTokens.isEmpty else {
                curBytes.removeAll(keepingCapacity: true)
                curTokens.removeAll(keepingCapacity: true)
                return
            }
            let surface = String(decoding: curBytes, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !surface.isEmpty {
                var minMargin = Float.greatestFiniteMagnitude
                var minLogprob = Float.greatestFiniteMagnitude
                var sumLogprob: Float = 0
                var maxEntropy: Float = 0
                var startFrame = Float.greatestFiniteMagnitude
                var endFrame: Float = 0
                for tok in curTokens {
                    if tok.margin < minMargin { minMargin = tok.margin }
                    let lp0 = tok.candidates.first?.logprob ?? -Float.greatestFiniteMagnitude
                    if lp0 < minLogprob { minLogprob = lp0 }
                    sumLogprob += lp0
                    if tok.entropy > maxEntropy { maxEntropy = tok.entropy }
                    if tok.pieceFrame < startFrame { startFrame = tok.pieceFrame }
                    if tok.pieceFrame > endFrame { endFrame = tok.pieceFrame }
                }
                words.append(ScribeWordUncertainty(
                    word: surface,
                    minTokenMargin: minMargin.isFinite ? minMargin : 0,
                    minTokenLogprob: minLogprob.isFinite ? minLogprob : 0,
                    sumTokenLogprob: sumLogprob,
                    maxTokenEntropy: maxEntropy,
                    startFrame: startFrame.isFinite ? startFrame : 0,
                    endFrame: endFrame,
                    tokens: curTokens
                ))
            }
            curBytes.removeAll(keepingCapacity: true)
            curTokens.removeAll(keepingCapacity: true)
        }

        for tok in tokens {
            let piece = rawPiece(tok.tokenID)
            if piece.isSpecial { continue }
            var addedTokenToCurrent = false
            for byte in piece.bytes {
                if byte <= 0x20 || byte == 0x7F {
                    if !curBytes.isEmpty { flush() }
                    addedTokenToCurrent = false
                } else {
                    curBytes.append(byte)
                    if !addedTokenToCurrent {
                        curTokens.append(tok)
                        addedTokenToCurrent = true
                    }
                }
            }
        }
        flush()
        return words
    }
}

/// Ramble's own engine; see ore_scribe.h. It reads the same file as
/// `CohereEarReader`, and the app needs no other library for it.
final class OreScribeReader: CohereReader {
    private let model: OpaquePointer
    private let scribe: OpaquePointer
    private let requireMetal: Bool
    /// Pre-encoded audio state produced while Voice 5.1 ran its CPU TDT
    /// decoder; touched only on `CohereSecondEar.queue`.
    private var preEncodedFingerprint: OreAudioFingerprint?
    private var preEncodedConditioning: Owner?
    private var preEncodedAddonEnabled = false
    private var preEncodedGraphics: Int32 = 0

    var supportsSharedMelPreEncode: Bool { true }
    var hearsVoices: Bool { ore_scribe_model_has_lock(model) != 0 }
    var hasAddon: Bool { ore_scribe_model_has_addon(model) != 0 }
    var isAddonEnabled: Bool { ore_scribe_addon_enabled(scribe) != 0 }
    var baseHash: Data? {
        var out = [UInt8](repeating: 0, count: 32)
        let ok = out.withUnsafeMutableBufferPointer { buf in
            ore_scribe_model_base_hash(model, buf.baseAddress) != 0
        }
        return ok ? Data(out) : nil
    }
    var writesClean: Bool { ore_scribe_model_writes_clean(model) != 0 }
    func setClean(_ clean: Bool) { ore_scribe_set_clean(scribe, clean ? 1 : 0) }
    private var language: String? = "en"
    /// Every network that this engine opens can find a language out.
    func setLanguage(_ language: String?) -> Bool {
        if let language, ore_scribe_model_knows(model, language) == 0 { return false }
        self.language = language
        return true
    }

    /// Only the speed comparison must reject a successful CPU fallback.
    init?(_ file: URL, requireMetal: Bool = false) {
        guard let model = ore_scribe_model_open(file.path, nil) else { return nil }
        guard let scribe = ore_scribe_open(model, 0) else {
            ore_scribe_model_close(model)
            return nil
        }
        self.model = model
        self.scribe = scribe
        self.requireMetal = requireMetal
    }

    deinit {
        ore_scribe_close(scribe)
        ore_scribe_model_close(model)
    }

    func loadLock(from file: URL?) -> Bool {
        preEncodedFingerprint = nil
        preEncodedConditioning = nil
        preEncodedAddonEnabled = false
        preEncodedGraphics = 0
        _ = ore_scribe_open_mouth(scribe, nil)
        return ore_scribe_model_load_lock(model, file?.path, nil) == ORE_OK
    }

    func loadAddon(from file: URL?) -> Bool {
        preEncodedFingerprint = nil
        preEncodedConditioning = nil
        preEncodedAddonEnabled = false
        preEncodedGraphics = 0
        return ore_scribe_model_load_addon(model, file?.path, nil) == ORE_OK
    }

    func setAddonEnabled(_ enabled: Bool) {
        // `preEncodedAddonEnabled` tracks the state used during encoding so per-take
        // toggling preserves matching `hearAhead` caches while rejecting mismatches.
        ore_scribe_set_addon(scribe, enabled ? 1 : 0)
    }

    func loadMouth(from file: URL?, eyesSHA256: Data? = nil) -> Bool {
        preEncodedFingerprint = nil
        preEncodedConditioning = nil
        preEncodedAddonEnabled = false
        preEncodedGraphics = 0
        guard let file else {
            return ore_scribe_open_mouth(scribe, nil) == ORE_OK
        }
        guard FileManager.default.fileExists(atPath: file.path) else {
            _ = ore_scribe_open_mouth(scribe, nil)
            return false
        }
        if let eyesSHA256, eyesSHA256.count == 32 {
            return eyesSHA256.withUnsafeBytes { raw in
                let ptr = raw.bindMemory(to: UInt8.self).baseAddress
                return ore_scribe_open_mouth_ex(scribe, file.path, ptr, nil) == ORE_OK
            }
        }
        return ore_scribe_open_mouth_ex(scribe, file.path, nil, nil) == ORE_OK
    }

    private func activeMouth(
        _ mouth: MouthConditioning?, speakerCond: Owner?
    ) -> MouthConditioning? {
        let dim = Int(ore_scribe_mouth_dim(scribe))
        guard speakerCond != nil,
              dim > 0,
              let mouth,
              mouth.pictureCount > 0,
              mouth.seen.count == mouth.pictureCount,
              mouth.pictures.count == mouth.pictureCount * dim,
              mouth.seen.contains(where: { $0 != 0 }) else {
            return nil
        }
        return mouth
    }

    private func applyMouth(_ mouth: MouthConditioning?) -> Bool {
        guard let mouth else {
            ore_scribe_set_mouth_offset(scribe, 0)
            return ore_scribe_set_mouth(scribe, nil, nil, 0) == ORE_OK
        }
        let ok = mouth.pictures.withUnsafeBufferPointer { fBuf in
            mouth.seen.withUnsafeBufferPointer { sBuf in
                ore_scribe_set_mouth(
                    scribe, fBuf.baseAddress, sBuf.baseAddress, Int32(clamping: mouth.pictureCount)
                ) == ORE_OK
            }
        }
        guard ok else { return false }
        ore_scribe_set_mouth_offset(scribe, Int32(clamping: mouth.sampleOffset))
        return true
    }

    /// Whom the encoder listens for: all it takes of a `SpeakerConditioning`.
    private struct Owner: Equatable {
        let mark: [Float], rows: [Float]
        /// Instead of the rows, where the voices weren't looked at yet.
        let look: VoiceLook?
    }

    private func activeConditioning(_ cond: SpeakerConditioning?) -> Owner? {
        guard let cond,
              ore_scribe_model_has_lock(model) != 0,
              cond.ownerEmbedding.count == Int(ORE_SPEAKER_DIM),
              cond.steps > 0 && cond.fddt.count >= cond.steps * Int(ORE_SPEAKER_FDDT_DIM) || cond.look != nil else {
            return nil
        }
        return Owner(mark: cond.ownerEmbedding, rows: cond.fddt, look: cond.steps > 0 ? nil : cond.look)
    }

    private func applyConditioning(_ owner: Owner?) -> Bool {
        guard let owner, owner.look == nil else {
            return ore_scribe_set_speaker_cond(scribe, nil, nil, 0) == ORE_OK
        }
        return owner.mark.withUnsafeBufferPointer { emb in
            owner.rows.withUnsafeBufferPointer { fddt in
                ore_scribe_set_speaker_cond(
                    scribe, emb.baseAddress, fddt.baseAddress,
                    Int32(clamping: owner.rows.count / Int(ORE_SPEAKER_FDDT_DIM))
                ) == ORE_OK
            }
        }
    }

    /// Runs Scribe's GPU encoder on Voice 5.1's exact normalized mel while
    /// Voice 5.1 runs its CPU decoder, leaving the encoded frames ready for
    /// immediate speculative decoding at `read(_:knowing:speakerConditioning:until:)`.
    func preEncode(
        mel: [Float],
        nMels: Int32,
        nFrames: Int32,
        sampleCount: Int,
        fingerprint: OreAudioFingerprint,
        speakerConditioning: SpeakerConditioning?,
        until stop: CohereSecondEar.Stop
    ) -> CohereReading {
        // The shared mel contains no speaker rows. A deferred VoiceLook
        // needs the original samples, so leave it to the fused read.
        if let speakerConditioning, speakerConditioning.steps == 0 { return .nothing }
        return encode(fingerprint, speakerConditioning, until: stop) { scribe in
            mel.withUnsafeBufferPointer { buf in
                ore_scribe_encode_mel(scribe, buf.baseAddress, nMels, nFrames, Int32(clamping: sampleCount))
            }
        }
    }

    func hearAhead(
        _ samples: [Float], speakerConditioning: SpeakerConditioning?, until stop: CohereSecondEar.Stop
    ) -> CohereReading {
        let owner = activeConditioning(speakerConditioning)
        return encode(OreAudioFingerprint(samples: samples), speakerConditioning, until: stop) { scribe in
            let count = Int32(clamping: samples.count)
            guard let owner, let look = owner.look else { return ore_scribe_encode(scribe, samples, count) }
            return look.use {
                ore_scribe_encode_locked(
                    scribe, $0, samples, count, owner.mark, look.marks, look.handicaps, Int32(look.handicaps.count)
                )
            }
        }
    }

    private func encode(
        _ fingerprint: OreAudioFingerprint, _ speakerConditioning: SpeakerConditioning?,
        until stop: CohereSecondEar.Stop, _ encoded: (OpaquePointer) -> ore_status
    ) -> CohereReading {
        let effectiveCond = activeConditioning(speakerConditioning)
        let effectiveAddon = hasAddon && isAddonEnabled
        guard !stop.isAsked, speakerConditioning == nil || effectiveCond != nil else { return .nothing }
        if preEncodedFingerprint == fingerprint,
           preEncodedConditioning == effectiveCond,
           preEncodedAddonEnabled == effectiveAddon {
            return .text("")
        }
        preEncodedFingerprint = nil
        preEncodedConditioning = nil
        preEncodedAddonEnabled = false
        preEncodedGraphics = 0
        guard !stop.isAsked, applyConditioning(effectiveCond), applyMouth(nil) else { return .nothing }
        ore_scribe_set_abort(scribe, { stop in
            guard let stop else { return 0 }
            return Unmanaged<CohereSecondEar.Stop>.fromOpaque(stop).takeUnretainedValue().isAsked ? 1 : 0
        }, Unmanaged.passUnretained(stop).toOpaque())
        defer {
            // Clear per-take conditioning while keeping the folded owner cache warm.
            _ = ore_scribe_set_speaker_cond(scribe, nil, nil, 0)
            _ = ore_scribe_set_mouth(scribe, nil, nil, 0)
            ore_scribe_set_mouth_offset(scribe, 0)
            ore_scribe_set_abort(scribe, nil, nil)
            withExtendedLifetime(stop) {}
        }
        switch encoded(scribe) {
        case ORE_OK:
            guard !stop.isAsked else { return .nothing }
            var timings = ore_scribe_timings()
            ore_scribe_last_timings(scribe, &timings)
            preEncodedFingerprint = fingerprint
            preEncodedConditioning = effectiveCond
            preEncodedAddonEnabled = effectiveAddon
            preEncodedGraphics = timings.graphics
            return .text("")
        case ORE_ERR_MEMORY:
            return .broken
        default:
            return .nothing
        }
    }

    /// Up to 35 seconds; there is nothing to say about a longer one.
    func read(_ samples: [Float], knowing first: String, until stop: CohereSecondEar.Stop) -> CohereReading {
        read(samples, knowing: first, speakerConditioning: nil, mouthConditioning: nil, until: stop)
    }

    func read(
        _ samples: [Float],
        knowing first: String,
        speakerConditioning: SpeakerConditioning?,
        until stop: CohereSecondEar.Stop
    ) -> CohereReading {
        read(samples, knowing: first, speakerConditioning: speakerConditioning, mouthConditioning: nil, until: stop)
    }

    func read(
        _ samples: [Float],
        knowing first: String,
        speakerConditioning: SpeakerConditioning?,
        mouthConditioning: MouthConditioning?,
        until stop: CohereSecondEar.Stop
    ) -> CohereReading {
        let effectiveCond = activeConditioning(speakerConditioning)
        // An unavailable voice must never fall back to a cached room reading.
        guard !stop.isAsked, !samples.isEmpty,
              speakerConditioning == nil || effectiveCond != nil else { return .nothing }
        let effectiveMouth = activeMouth(mouthConditioning, speakerCond: effectiveCond)
        if let mouthConditioning, mouthConditioning.pictureCount > 0, effectiveMouth == nil { return .nothing }
        // Even a hint can elicit words from an entirely digital gap. Use
        // exact zero so a real whisper is never subject to a volume floor.
        if samples.allSatisfy({ $0 == 0 }) { return .text("") }
        ore_scribe_expect(scribe, first)
        // Where it listens for one person, its silence says that he didn't speak.
        ore_scribe_must_speak(scribe, effectiveCond == nil && first.contains { !$0.isWhitespace } ? 1 : 0)
        ore_scribe_set_abort(scribe, { stop in
            guard let stop else { return 0 }
            return Unmanaged<CohereSecondEar.Stop>.fromOpaque(stop).takeUnretainedValue().isAsked ? 1 : 0
        }, Unmanaged.passUnretained(stop).toOpaque())
        defer {
            _ = ore_scribe_set_speaker_cond(scribe, nil, nil, 0)
            _ = ore_scribe_set_mouth(scribe, nil, nil, 0)
            ore_scribe_set_mouth_offset(scribe, 0)
            ore_scribe_set_abort(scribe, nil, nil)
            withExtendedLifetime(stop) {}
        }
        let effectiveAddon = hasAddon && isAddonEnabled
        let status: ore_status
        let preHit = preEncodedFingerprint?.matches(samples) == true
            && preEncodedConditioning == effectiveCond
            && preEncodedAddonEnabled == effectiveAddon
            && effectiveMouth == nil
        let cachedGraphics = preEncodedGraphics
        preEncodedFingerprint = nil
        preEncodedConditioning = nil
        preEncodedAddonEnabled = false
        preEncodedGraphics = 0
        if preHit {
            if requireMetal && cachedGraphics == 0 { return .nothing }
            status = ore_scribe_decode(scribe, language)
        } else {
            guard applyConditioning(effectiveCond), applyMouth(effectiveMouth) else { return .nothing }
            if let owner = effectiveCond, let look = owner.look {
                status = look.use {
                    ore_scribe_run_locked(
                        scribe, $0, samples, Int32(clamping: samples.count),
                        owner.mark, look.marks, look.handicaps, Int32(look.handicaps.count), language
                    )
                }
            } else if let shared = OreTeamBridge.shared.matchingSharedMel(for: samples) {
                status = shared.mel.withUnsafeBufferPointer { buf in
                    ore_scribe_run_mel(
                        scribe, buf.baseAddress, shared.nMels, shared.nFrames,
                        Int32(clamping: samples.count), language
                    )
                }
            } else {
                status = ore_scribe_run(scribe, samples, Int32(clamping: samples.count), language)
            }
        }
        switch status {
        case ORE_OK:
            guard !stop.isAsked else { return .nothing }
            var timings = ore_scribe_timings()
            ore_scribe_last_timings(scribe, &timings)
            if requireMetal && timings.graphics == 0 { return .nothing }
            // Never keep a camera take in the cache for a second style.
            if effectiveMouth == nil {
                preEncodedFingerprint = OreAudioFingerprint(samples: samples)
                preEncodedConditioning = effectiveCond
                preEncodedAddonEnabled = effectiveAddon
                preEncodedGraphics = timings.graphics
            }
            let text = ore_scribe_text(scribe).map { String(cString: $0) } ?? ""
            // If it wrote without an end, the engine kept none of it.
            return ore_scribe_hit_limit(scribe) != 0 ? .nothing : .text(text)
        case ORE_ERR_MEMORY: return .broken
        default: return .nothing
        }
    }

    /// Result of an optional uncertainty-instrumented Scribe reading.
    struct UncertaintyReading: Equatable {
        let reading: CohereReading
        let tokens: [ScribeTokenUncertainty]
        let words: [ScribeWordUncertainty]
    }

    /// Runs the exact same Scribe decode as `read(...)`, while optionally
    /// extracting per-emitted-token top-5 logprobs and word-level uncertainties.
    /// Regular `read(...)` leaves the C sink `NULL` with zero overhead.
    func readWithUncertainty(
        _ samples: [Float],
        knowing first: String,
        speakerConditioning: SpeakerConditioning? = nil,
        mouthConditioning: MouthConditioning? = nil,
        until stop: CohereSecondEar.Stop
    ) -> UncertaintyReading {
        let maxTokens = 512
        var raw = [ore_scribe_token_uncertainty](
            repeating: ore_scribe_token_uncertainty(), count: maxTokens
        )
        var written: Int32 = 0
        let reading: CohereReading = raw.withUnsafeMutableBufferPointer { buf in
            ore_scribe_set_uncertainty_out(scribe, buf.baseAddress, Int32(buf.count), &written)
            defer { ore_scribe_set_uncertainty_out(scribe, nil, 0, nil) }
            return read(
                samples, knowing: first, speakerConditioning: speakerConditioning,
                mouthConditioning: mouthConditioning, until: stop
            )
        }
        guard case .text = reading, written > 0 else {
            return UncertaintyReading(reading: reading, tokens: [], words: [])
        }
        let count = min(Int(written), maxTokens)
        var pieceCache: [Int32: (bytes: [UInt8], text: String, startsWord: Bool, isSpecial: Bool)] = [:]
        func lookupPiece(_ id: Int32) -> (bytes: [UInt8], text: String, startsWord: Bool, isSpecial: Bool) {
            if let cached = pieceCache[id] { return cached }
            var stackBuf = [CChar](repeating: 0, count: 128)
            var sw: Int32 = 0
            var spec: Int32 = 0
            let fullLen = Int(ore_scribe_model_piece_info(model, id, &stackBuf, stackBuf.count, &sw, &spec))
            guard fullLen >= 0 else {
                let empty = (bytes: [UInt8](), text: "", startsWord: false, isSpecial: true)
                pieceCache[id] = empty
                return empty
            }
            let bytes: [UInt8]
            if fullLen < stackBuf.count {
                bytes = stackBuf.prefix(fullLen).map { UInt8(bitPattern: $0) }
            } else {
                var heapBuf = [CChar](repeating: 0, count: fullLen + 1)
                _ = ore_scribe_model_piece_info(model, id, &heapBuf, heapBuf.count, &sw, &spec)
                bytes = heapBuf.prefix(fullLen).map { UInt8(bitPattern: $0) }
            }
            let text = String(decoding: bytes, as: UTF8.self)
            let entry = (bytes: bytes, text: text, startsWord: sw != 0, isSpecial: spec != 0)
            pieceCache[id] = entry
            return entry
        }

        var tokens: [ScribeTokenUncertainty] = []
        tokens.reserveCapacity(count)
        for i in 0..<count {
            let item = raw[i]
            let ids: [Int32] = withUnsafeBytes(of: item.token_ids) { Array($0.bindMemory(to: Int32.self)) }
            let lps: [Float] = withUnsafeBytes(of: item.logprobs) { Array($0.bindMemory(to: Float.self)) }
            var cands: [ScribeTokenCandidate] = []
            cands.reserveCapacity(ids.count)
            for k in 0..<min(ids.count, lps.count) where ids[k] >= 0 {
                let info = lookupPiece(ids[k])
                cands.append(ScribeTokenCandidate(
                    tokenID: ids[k],
                    piece: info.text,
                    logprob: lps[k],
                    startsWord: info.startsWord,
                    isSpecial: info.isSpecial
                ))
            }
            let topID = ids.first ?? -1
            tokens.append(ScribeTokenUncertainty(
                tokenID: topID,
                candidates: cands,
                margin: item.margin,
                entropy: item.entropy,
                pieceFrame: item.piece_frame
            ))
        }
        let words = ScribeWordUncertainty.group(tokens: tokens) { id in
            let info = lookupPiece(id)
            return ScribeWordUncertainty.RawPiece(bytes: info.bytes, isSpecial: info.isSpecial)
        }
        return UncertaintyReading(reading: reading, tokens: tokens, words: words)
    }

    /// The words with the certainty of their letters (`TwoReaders`).
    func readWithCertainty(_ samples: [Float], until stop: CohereSecondEar.Stop) -> (CohereReading, [TwoReaders.Word]) {
        let read = readWithUncertainty(samples, knowing: "", until: stop)
        guard case .text(let text) = read.reading else { return (read.reading, []) }
        let words = read.words.map { word in
            let sure = word.tokens.compactMap { token -> Double? in
                guard let best = token.candidates.first, best.piece.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
                return min(1, exp(Double(best.logprob)))
            }.min() ?? 0
            let start = max(0, Double(word.startFrame) * 0.08)
            return TwoReaders.Word(text: word.word, certainty: sure, start: start, end: max(start, Double(word.endFrame) * 0.08))
        }
        // Words that aren't the text's would be judged by somebody else's certainty.
        guard words.map(\.text) == text.split(whereSeparator: \.isWhitespace).map(String.init) else { return (.nothing, []) }
        return (read.reading, words)
    }

    /// What it thinks of each of these sentences (`LipTeam`). The engine judges the
    /// sound that it heard last, so after another one, or a voice it followed, it hears
    /// these samples again and writes nothing.
    func judge(
        _ sentences: [String], in samples: [Float], until stop: CohereSecondEar.Stop
    ) -> (CohereReading, [LipListeners.Judged]?) {
        let heard = hearAhead(samples, speakerConditioning: nil, until: stop)
        guard case .text = heard else { return (heard, nil) }
        guard !stop.isAsked, !requireMetal || preEncodedGraphics != 0 else { return (.nothing, nil) }
        ore_scribe_set_abort(scribe, { stop in
            guard let stop else { return 0 }
            return Unmanaged<CohereSecondEar.Stop>.fromOpaque(stop).takeUnretainedValue().isAsked ? 1 : 0
        }, Unmanaged.passUnretained(stop).toOpaque())
        defer {
            ore_scribe_set_abort(scribe, nil, nil)
            withExtendedLifetime(stop) {}
        }
        // A word has at least one letter, and gets at most a mark.
        let room = (sentences.map(\.utf8.count).max() ?? 0) + 1
        let texts = sentences.map { strdup($0) }
        let chances = sentences.map { _ in UnsafeMutablePointer<Float>.allocate(capacity: room) }
        let written = sentences.map { _ in UnsafeMutablePointer<CChar>.allocate(capacity: 2 * room) }
        defer {
            texts.forEach { free($0) }
            chances.forEach { $0.deallocate() }
            written.forEach { $0.deallocate() }
        }
        guard texts.allSatisfy({ $0 != nil }) else { return (.broken, nil) }
        var opinions = sentences.indices.map { index in
            ore_scribe_opinion(
                sentence: UnsafePointer(texts[index]), chances: chances[index], most: Int32(clamping: room),
                written: written[index], room: 2 * room, n_words: 0, end: 0
            )
        }
        let status = ore_scribe_judge(scribe, "en", &opinions, Int32(clamping: opinions.count))
        guard status == ORE_OK else { return (status == ORE_ERR_MEMORY ? .broken : .nothing, nil) }
        let judged = opinions.map { opinion -> LipListeners.Judged in
            guard opinion.n_words >= 0 else { return .init(chances: [], written: "") }
            let words = UnsafeBufferPointer(start: opinion.chances, count: Int(opinion.n_words)).map { Double($0) }
            return .init(chances: words + [Double(opinion.end)], written: String(cString: opinion.written))
        }
        return (heard, judged)
    }

    /// Releases CPU and shared Metal scratch buffers while keeping weights open.
    func trim() {
        preEncodedFingerprint = nil
        preEncodedConditioning = nil
        preEncodedAddonEnabled = false
        preEncodedGraphics = 0
        ore_scribe_trim(scribe)
    }

    func readAhead() { ore_scribe_model_read_ahead(model) }

    /// The file is brought back from the disk where the system dropped it, and
    /// half a second without speech has the graphics processor look at all of it.
    func warmUp() -> CohereReading {
        preEncodedFingerprint = nil
        preEncodedConditioning = nil
        preEncodedAddonEnabled = false
        preEncodedGraphics = 0
        _ = ore_scribe_set_speaker_cond(scribe, nil, nil, 0)
        _ = ore_scribe_set_mouth(scribe, nil, nil, 0)
        ore_scribe_set_mouth_offset(scribe, 0)
        ore_scribe_model_read_ahead(model)
        let result = ore_scribe_run(scribe, [Float](repeating: 0, count: 8000), 8000, "en")
        return result == ORE_ERR_MEMORY ? .broken : .nothing
    }
}
#endif
