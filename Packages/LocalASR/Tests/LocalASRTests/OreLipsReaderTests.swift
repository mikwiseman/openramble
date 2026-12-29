#if os(macOS)
import Darwin
import DictationCore
import Foundation
import XCTest
@testable import LocalASR

/// Verifies `OreLipsReader` against a tiny synthetic `flare-lips` GGUF with
/// embedded `dict` and `spm` metadata (zero bundled real weights, zero network).
final class OreLipsReaderTests: XCTestCase {
    private var directory: URL!
    private var modelURL: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appending(path: "ore-lips-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        modelURL = directory.appending(path: "tiny-flare-lips.gguf", directoryHint: .notDirectory)
        try SyntheticFlareGGUF.build().write(to: modelURL)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testIsReadyDoesNotEagerlyLoadAndRejectsBadFiles() async throws {
        // Missing file -> not ready.
        let missingPath = try XCTUnwrap(
            LipReadingPolicy.LocalModelPath(directory.appending(path: "missing.gguf").path)
        )
        let missingReader = OreLipsReader(modelPath: missingPath)
        let missingReady = await missingReader.isReady()
        XCTAssertFalse(missingReady)

        // Non-GGUF junk file -> not ready.
        let junkURL = directory.appending(path: "junk.bin")
        try Data("not a gguf".utf8).write(to: junkURL)
        let junkPath = try XCTUnwrap(LipReadingPolicy.LocalModelPath(junkURL.path))
        let junkReader = OreLipsReader(modelPath: junkPath)
        let junkReady = await junkReader.isReady()
        XCTAssertFalse(junkReady)

        // Valid GGUF header -> ready WITHOUT eagerly mapping/loading the model.
        let validPath = try XCTUnwrap(LipReadingPolicy.LocalModelPath(modelURL.path))
        let reader = OreLipsReader(modelPath: validPath)
        let ready = await reader.isReady()
        let loadedBefore = await reader.isLoaded()
        XCTAssertTrue(ready)
        XCTAssertFalse(loadedBefore)

        // Calling hasVocabulary loads the GGUF and exposes embedded dict + spm tables.
        let hasVocab = await reader.hasVocabulary()
        let loadedAfter = await reader.isLoaded()
        XCTAssertTrue(hasVocab)
        XCTAssertTrue(loadedAfter)
        XCTAssertEqual(reader.vocabSize, 8)
        XCTAssertEqual(reader.piece(2), "</s>")
        XCTAssertEqual(reader.piece(5), "\u{2581}cat")

        reader.rest()
        let loadedAfterRest = await reader.isLoaded()
        XCTAssertFalse(loadedAfterRest)
    }

    func testPipeIsRejectedEvenWithAValidHeader() async throws {
        let path = directory.appending(path: "pipe").path
        guard mkfifo(path, 0o600) == 0 else { return XCTFail("could not create pipe") }
        let fd = Darwin.open(path, O_RDWR | O_NONBLOCK)
        guard fd >= 0 else { return XCTFail("could not open pipe") }
        defer { Darwin.close(fd) }
        let sent = "GGUF".withCString { Darwin.write(fd, $0, 4) }
        guard sent == 4 else { return XCTFail("could not write header") }
        let reader = OreLipsReader(modelPath: try XCTUnwrap(LipReadingPolicy.LocalModelPath(path)))
        let ready = await reader.isReady()
        XCTAssertFalse(ready)
    }

    func testPicturesGivenInPartsAreReadLikeAllAtOnceAndScoreWords() async throws {
        let validPath = try XCTUnwrap(LipReadingPolicy.LocalModelPath(modelURL.path))
        let reader = OreLipsReader(modelPath: validPath)

        let totalFrames = 6
        let crops = Self.makeCrops(frameCount: totalFrames)

        // 1. All at once + LipJoin.say + LipWordScoring.
        let whole = DictationSessionID()
        let wholeBegan = await reader.begin(whole)
        let wholeFed = await reader.feed(lip: crops.lip, face: crops.face, frameCount: totalFrames, for: whole)
        let wholeFinished = await reader.finish(whole)
        XCTAssertTrue(wholeBegan && wholeFed && wholeFinished)
        XCTAssertEqual(reader.frameCount, totalFrames)
        let sayOnce = LipJoin.say(decoder: reader, frameCount: reader.frameCount, beam: 2)
        let wordOnce = reader.word(after: reader.initialPrefix, word: "cats")
        let endOnce = reader.end(after: wordOnce.next)

        XCTAssertEqual(wordOnce.next, [5, 7])  // "▁cat" (5) + "s" (7)
        XCTAssertGreaterThanOrEqual(wordOnce.score, -20.0)
        XCTAssertLessThanOrEqual(wordOnce.score, 0.0)
        XCTAssertGreaterThanOrEqual(endOnce, -12.0)
        XCTAssertLessThanOrEqual(endOnce, 0.0)

        // Unknown word maps missing piece to <unk> (3) with -12.0 per-piece floor.
        let unkWord = reader.word(after: reader.initialPrefix, word: "xyz")
        XCTAssertEqual(unkWord.next, [4, 3])  // "▁" (4) + "xyz" -> unk (3)
        XCTAssertLessThanOrEqual(unkWord.score, -12.0)
        XCTAssertGreaterThanOrEqual(unkWord.score, -20.0)

        // 2. The next take, given in uneven parts, must match exactly.
        let take = DictationSessionID()
        let began = await reader.begin(take)
        XCTAssertTrue(began)
        let chunkSizes = [2, 1, 3]
        var offset = 0
        for count in chunkSizes {
            let startByte = offset * LipCropSequence.pixelsPerFrame
            let endByte = (offset + count) * LipCropSequence.pixelsPerFrame
            let fed = await reader.feed(
                lip: Array(crops.lip[startByte..<endByte]),
                face: Array(crops.face[startByte..<endByte]),
                frameCount: count,
                for: take
            )
            XCTAssertTrue(fed)
            offset += count
        }
        let finished = await reader.finish(take)
        XCTAssertTrue(finished)
        XCTAssertEqual(reader.frameCount, totalFrames)

        let sayStream = LipJoin.say(decoder: reader, frameCount: reader.frameCount, beam: 2)
        let wordStream = reader.word(after: reader.initialPrefix, word: "cats")
        let endStream = reader.end(after: wordStream.next)

        XCTAssertEqual(sayStream, sayOnce)
        XCTAssertEqual(wordStream.next, wordOnce.next)
        XCTAssertEqual(wordStream.score, wordOnce.score, accuracy: 1e-5)
        XCTAssertEqual(endStream, endOnce, accuracy: 1e-5)

        let timings = await reader.lastTimings()
        XCTAssertGreaterThanOrEqual(timings.frontendMs, 0.0)
        XCTAssertGreaterThanOrEqual(timings.encoderMs, 0.0)
        XCTAssertGreaterThanOrEqual(timings.decoderMs, 0.0)
    }

    func testCancelledAndOlderTakesAreRefusedAndTheirReaderAnswersNothing() async throws {
        let validPath = try XCTUnwrap(LipReadingPolicy.LocalModelPath(modelURL.path))
        let reader = OreLipsReader(modelPath: validPath)
        let crops = Self.makeCrops(frameCount: 2)
        func give(_ take: DictationSessionID) async -> Bool {
            await reader.feed(lip: crops.lip, face: crops.face, frameCount: crops.frameCount, for: take)
        }

        let old = DictationSessionID()
        let new = DictationSessionID()
        let oldBegan = await reader.begin(old)
        let newBegan = await reader.begin(new)
        XCTAssertTrue(oldBegan && newBegan)

        // The older take is over, whatever it still asks for.
        let oldFed = await give(old)
        let oldFinished = await reader.finish(old)
        let oldBeganAgain = await reader.begin(old)
        reader.cancel(old)
        XCTAssertFalse(oldFed || oldFinished || oldBeganAgain)

        // Invalid byte lengths are refused, and the newer take goes on.
        let badFeed = await reader.feed(lip: [0, 1, 2], face: [0, 1, 2], frameCount: 1, for: new)
        XCTAssertFalse(badFeed)
        let newFed = await give(new)
        let newFinished = await reader.finish(new)
        XCTAssertTrue(newFed && newFinished)
        XCTAssertGreaterThanOrEqual(reader.word(after: [], word: "cat").score, -20)

        // Given up, also after it was finished: no floor that looks like an answer.
        reader.cancel(new)
        XCTAssertEqual(reader.word(after: [], word: "cat").score, -Double.infinity)
        XCTAssertEqual(reader.end(after: []), -Double.infinity)
        XCTAssertEqual(LipJoin.say(decoder: reader, frameCount: 2, beam: 2), [])
        let newBeganAgain = await reader.begin(new)
        XCTAssertFalse(newBeganAgain)

        // An expired deadline ends the take before anything is computed.
        let late = DictationSessionID()
        let lateBegan = await reader.begin(late)
        let lateFed = await give(late)
        XCTAssertTrue(lateBegan && lateFed)
        let lateFinished = await reader.finish(late, within: .zero)
        XCTAssertFalse(lateFinished)
    }

    /// A build in the background is enough for the first of the two warnings. It used to cost
    /// the whisper that was just being read.
    func testAWarningAboutMemoryLetsTheTakeEndAndTheLimitDoesNot() async throws {
        let reader = OreLipsReader(modelPath: try XCTUnwrap(LipReadingPolicy.LocalModelPath(modelURL.path)))
        let crops = Self.makeCrops(frameCount: 2)
        for isAtItsLimit in [false, true] {
            let take = DictationSessionID()
            let began = await reader.begin(take)
            let fed = await reader.feed(lip: crops.lip, face: crops.face, frameCount: crops.frameCount, for: take)
            XCTAssertTrue(began && fed)
            reader.memoryPressure(isAtItsLimit ? .critical : .warning)
            let finished = await reader.finish(take)
            XCTAssertEqual(finished, !isAtItsLimit)
            reader.cancel(take)
            let isLoaded = await reader.isLoaded()
            XCTAssertFalse(isLoaded, "the memory is given back when the take is over")
            reader.memoryPressure(.normal)
        }
        // Nobody is reading: it goes at once.
        let isOpen = await reader.hasVocabulary()
        XCTAssertTrue(isOpen)
        reader.memoryPressure(.warning)
        let isLoaded = await reader.isLoaded()
        XCTAssertFalse(isLoaded)
    }

    static func makeCrops(frameCount: Int) -> LipCropSequence {
        let n = frameCount * LipCropSequence.pixelsPerFrame
        var lip = [UInt8](repeating: 0, count: n)
        var face = [UInt8](repeating: 0, count: n)
        for i in 0..<n {
            lip[i] = UInt8((i &* 31 &+ 7) & 0xFF)
            face[i] = UInt8((i &* 17 &+ 13) & 0xFF)
        }
        return LipCropSequence(
            frameCount: frameCount,
            lip: lip,
            face: face,
            faceSeen: Array(repeating: true, count: frameCount),
            firstFrameTimestamp: 0.0
        )
    }
}

/// Minimal valid `flare-lips` GGUF generator for unit tests (1 enc layer,
/// 1 dec layer, D=64, vocab=8, F32 weights, embedded dict + spm metadata).
enum SyntheticFlareGGUF {
    private struct TensorSpec {
        let name: String
        let nIn: Int
        let nOut: Int
        let values: [Float]
    }

    static func build() -> Data {
        let eyeC = [32, 32, 32, 64]
        let eyeK = [7, 7, 5, 3]
        let d = 64
        let ff = 128
        let kvDim = 32
        let convK = 5
        let vocab = 8

        var rng: UInt32 = 0x1234_5678
        func nextFloat(_ scale: Float, _ bias: Float) -> Float {
            rng = rng &* 1_664_525 &+ 1_013_904_223
            let u = Float(rng >> 8) * (1.0 / 16_777_216.0) - 0.5
            return bias + scale * u
        }

        var tensors: [TensorSpec] = []
        func add(_ name: String, _ nIn: Int, _ nOut: Int, scale: Float = 0.05, bias: Float = 0.0) {
            let count = nIn * nOut
            var vals = [Float](repeating: 0, count: count)
            for i in 0..<count { vals[i] = nextFloat(scale, bias) }
            tensors.append(TensorSpec(name: name, nIn: nIn, nOut: nOut, values: vals))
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

        // Serialize GGUF v3 header + 16 metadata KV pairs + 64-byte aligned F32 tensors.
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

        let symbols = ["<s>", "<pad>", "</s>", "<unk>", "\u{2581}", "\u{2581}cat", "\u{2581}bat", "s"]
        let spmScores: [Float] = [0, 0, 0, 0, -4.0, -2.0, -2.2, -2.5]
        let spmTypes: [UInt32] = [3, 3, 3, 2, 1, 1, 1, 1]

        out.append(contentsOf: [0x47, 0x47, 0x55, 0x46])  // "GGUF"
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
            putU32(0)  // ORE_T_F32
            putU64(offset)
            let bytes = UInt64(t.values.count * 4)
            offset += (bytes + 63) / 64 * 64
        }
        let padHeader = (64 - (out.count % 64)) % 64
        if padHeader > 0 { out.append(contentsOf: [UInt8](repeating: 0, count: padHeader)) }
        for t in tensors {
            for v in t.values { putF32(v) }
            let bytes = t.values.count * 4
            let pad = (64 - (bytes % 64)) % 64
            if pad > 0 { out.append(contentsOf: [UInt8](repeating: 0, count: pad)) }
        }
        return out
    }
}
#endif
