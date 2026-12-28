#if os(macOS)
import CryptoKit
import DictationCore
import XCTest
@testable import LocalASR

final class ScribeCafeAddonTests: XCTestCase {
    private var directory: URL!
    private var modelURL: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appending(path: "scribe-cafe-addon-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        modelURL = directory.appending(path: "second-ear-en-Q3_K_S.gguf", directoryHint: .notDirectory)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func manifestEntry(_ data: Data, path: String = "second-ear-en-Q3_K_S.gguf") -> ModelManifest.File {
        ModelManifest.File(
            path: path,
            byteCount: Int64(data.count),
            sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        )
    }

    private func makeQuietClip(count: Int = 32_000) -> [Float] {
        var out = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let phase = Float(i) * 2 * .pi * 380 / 16_000
            out[i] = (8_000..<24_000).contains(i) ? 0.25 * sin(phase) : 0.0004 * sin(phase)
        }
        return out
    }

    private func makeNoisyCafeClip(count: Int = 32_000) -> [Float] {
        var out = [Float](repeating: 0, count: count)
        var rng: UInt32 = 0x2468_ace1
        for i in 0..<count {
            rng = rng &* 1_664_525 &+ 1_013_904_223
            let bed = (Float(rng >> 8) / Float(1 << 24) - 0.5) * 0.16
            let voice: Float = (6_000..<26_000).contains(i) ? 0.18 * sin(Float(i) * 2 * .pi * 300 / 16_000) : 0
            out[i] = bed + voice
        }
        return out
    }

    // MARK: (a) Absent file safely no-ops

    func testAbsentSidecarSafelyNoOpsAndLeavesAddonOff() async throws {
        let gguf = SyntheticScribeGGUF.build()
        try gguf.write(to: modelURL)
        let ear = CohereSecondEar(file: modelURL, published: [manifestEntry(gguf)]) { OreScribeReader($0) }

        let noisy = makeNoisyCafeClip()
        let quiet = makeQuietClip()

        let baseQuiet = await ear.read(quiet)
        let baseNoisy = await ear.read(noisy)
        XCTAssertNotNil(baseQuiet)
        XCTAssertNotNil(baseNoisy)

        let hasAddon = await ear.hasAddon()
        let enabled = await ear.isAddonEnabled()
        XCTAssertFalse(hasAddon, "absent sidecar must leave hasAddon false")
        XCTAssertFalse(enabled, "default addon state must stay OFF when absent")
        XCTAssertEqual(ScribeCafeAddon.candidateURLs(beside: modelURL).first?.lastPathComponent, "second-ear-en-cafe.orlora")
    }

    // MARK: (b) Hash mismatch, corrupt CRC, truncated, and wrong arch safely skip without crashing

    func testHashMismatchAndCorruptSidecarsSafelySkipWithoutCrashing() async throws {
        let gguf = SyntheticScribeGGUF.build()
        try gguf.write(to: modelURL)
        let ear = CohereSecondEar(file: modelURL, published: [manifestEntry(gguf)]) { OreScribeReader($0) }

        let noisy = makeNoisyCafeClip()
        let rawBaseline = await ear.read(noisy)
        let baseline = try XCTUnwrap(rawBaseline)
        let rawBaseHash = await ear.baseHash()
        let baseHash = try XCTUnwrap(rawBaseHash)
        XCTAssertEqual(baseHash.count, 32)

        let sidecar = ScribeCafeAddon.sidecarURL(beside: modelURL)
        let valid = SyntheticScribeGGUF.buildOrlora(arch: 1, baseSHA: baseHash)

        var wrongHash = baseHash
        wrongHash[0] ^= 0x01
        let hashMismatch = SyntheticScribeGGUF.buildOrlora(arch: 1, baseSHA: wrongHash)

        var badCRC = valid
        badCRC[badCRC.count - 1] ^= 0xff

        let wrongArch = SyntheticScribeGGUF.buildOrlora(arch: 2, baseSHA: baseHash)
        let truncated = Data(valid.prefix(64))
        let garbage = Data("not-an-orlora".utf8)

        for (label, blob) in [
            ("hashMismatch", hashMismatch),
            ("badCRC", badCRC),
            ("wrongArch", wrongArch),
            ("truncated", truncated),
            ("garbage", garbage),
        ] {
            try blob.write(to: sidecar, options: .atomic)
            ear.rest()
            let heard = await ear.read(noisy)
            let has = await ear.hasAddon()
            let on = await ear.isAddonEnabled()
            XCTAssertFalse(has, "\(label) must be refused")
            XCTAssertFalse(on, "\(label) must leave addon OFF")
            XCTAssertEqual(heard, baseline, "\(label) must leave base output untouched")
        }
    }

    // MARK: (c) Valid .orlora attaches & toggles cleanly (scale = 0 vs 1, quiet vs noisy vs whisper)

    func testValidCafeOrloraAttachesAndTogglesCleanlyOnNativeOreScribe() async throws {
        let gguf = SyntheticScribeGGUF.build()
        try gguf.write(to: modelURL)
        let ear = CohereSecondEar(file: modelURL, published: [manifestEntry(gguf)]) { OreScribeReader($0) }

        let quiet = makeQuietClip()
        let noisy = makeNoisyCafeClip()

        let rawBaselineQuiet = await ear.read(quiet)
        let baselineQuiet = try XCTUnwrap(rawBaselineQuiet)
        let rawBaselineNoisy = await ear.read(noisy)
        let baselineNoisy = try XCTUnwrap(rawBaselineNoisy)
        let rawBaseHash = await ear.baseHash()
        let baseHash = try XCTUnwrap(rawBaseHash)

        // Write a valid ORLORA01 sidecar beside the GGUF as `second-ear-en-cafe.orlora`.
        let sidecar = ScribeCafeAddon.sidecarURL(beside: modelURL)
        let valid = SyntheticScribeGGUF.buildOrlora(arch: 1, baseSHA: baseHash)
        try valid.write(to: sidecar, options: .atomic)

        // Should attach cleanly on next read (no restart needed).
        let rawQuietWithSidecar = await ear.read(quiet)
        let quietWithSidecar = try XCTUnwrap(rawQuietWithSidecar)
        let hasAfterAttach = await ear.hasAddon()
        let enabledAfterQuiet = await ear.isAddonEnabled()
        XCTAssertTrue(hasAfterAttach, "valid second-ear-en-cafe.orlora must attach automatically")
        XCTAssertFalse(enabledAfterQuiet, "persistent addon flag must remain OFF")
        XCTAssertEqual(quietWithSidecar, baselineQuiet, "quiet take must stay bit-identical to base")

        // Noisy non-whisper take activates addon for that take and restores OFF afterwards.
        let rawNoisyWithSidecar = await ear.read(noisy)
        let noisyWithSidecar = try XCTUnwrap(rawNoisyWithSidecar)
        let enabledAfterNoisy = await ear.isAddonEnabled()
        XCTAssertFalse(enabledAfterNoisy, "per-take activation must restore OFF state afterwards")
        XCTAssertNotNil(noisyWithSidecar)

        // Whispered noisy take keeps addon OFF (matches baseline bit-for-bit).
        let rawWhisperedNoisy = await ear.read(noisy, isWhispered: true)
        let whisperedNoisy = try XCTUnwrap(rawWhisperedNoisy)
        XCTAssertEqual(whisperedNoisy, baselineNoisy, "whispered take must never enable cafe addon")

        // Explicit toggle: OFF vs ON (`scale = 0` vs `1`) via `setAddonEnabled`.
        await ear.setAddonEnabled(true)
        let isExplicitOn = await ear.isAddonEnabled()
        XCTAssertTrue(isExplicitOn)
        _ = await ear.read(quiet)

        await ear.setAddonEnabled(false)
        let isExplicitOff = await ear.isAddonEnabled()
        XCTAssertFalse(isExplicitOff)
        let rawQuietRestored = await ear.read(quiet)
        let quietRestored = try XCTUnwrap(rawQuietRestored)
        XCTAssertEqual(quietRestored, baselineQuiet, "toggling back to scale=0 must restore exact baseline")

        // Removing sidecar from disk detaches cleanly on next take.
        try FileManager.default.removeItem(at: sidecar)
        let rawNoisyAfterRemoval = await ear.read(noisy)
        let noisyAfterRemoval = try XCTUnwrap(rawNoisyAfterRemoval)
        let hasAfterRemoval = await ear.hasAddon()
        XCTAssertFalse(hasAfterRemoval)
        XCTAssertEqual(noisyAfterRemoval, baselineNoisy)
    }

    func testStandInVerifiesExactPerTakeToggleCalls() async throws {
        let model = Data("scribe-stand-in".utf8)
        try model.write(to: modelURL)
        let spy = AddonSpyReader()
        let ear = CohereSecondEar(file: modelURL, published: [manifestEntry(model)]) { _ in spy }

        let sidecar = ScribeCafeAddon.sidecarURL(beside: modelURL)
        try Data("ORLORA01-stub".utf8).write(to: sidecar)

        let quiet = makeQuietClip()
        let noisy = makeNoisyCafeClip()

        // Quiet -> scale=0 (OFF)
        _ = await ear.read(quiet)
        // Noisy non-whisper -> scale=1 (ON), restored to OFF afterwards
        _ = await ear.read(noisy)
        // Noisy whisper -> scale=0 (OFF)
        _ = await ear.read(noisy, isWhispered: true)
        // Mode .off -> noisy stays OFF
        ear.setCafeAddonMode(.off)
        _ = await ear.read(noisy)
        // Mode .always -> quiet turns ON, whisper still OFF
        ear.setCafeAddonMode(.always)
        _ = await ear.read(quiet)
        _ = await ear.read(quiet, isWhispered: true)

        // hearAhead respects the same per-take policy and restores OFF afterwards.
        ear.setCafeAddonMode(.noisyNonWhisper)
        await ear.hearAhead(noisy)
        await ear.hearAhead(noisy, isWhispered: true)

        XCTAssertEqual(spy.loadedPaths, [sidecar.path])
        XCTAssertEqual(spy.readAddonStates, [false, true, false, false, true, false])
        XCTAssertEqual(spy.hearAheadAddonStates, [true, false])
        XCTAssertFalse(spy.isAddonEnabled, "must always restore OFF after per-take toggle")
    }

    // MARK: (d) Deleted cleanly on model removal

    func testCafeOrloraIsPreservedAsOptionalSidecarAndDeletedOnModelRemoval() async throws {
        let root = directory.appending(path: "models", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let modelBytes = Data("second-ear-en-Q3_K_S".utf8)
        let file = manifestEntry(modelBytes, path: "second-ear-en-Q3_K_S.gguf")
        let manifest = ModelManifest(
            modelID: "second-ear-english-test",
            repository: "example/openramble-test",
            revision: String(repeating: "a", count: 40),
            runtimeVersion: "ore 1.0",
            quantization: "Q3_K_S",
            license: "Apache-2.0",
            files: [file]
        )
        let layout = try ModelInstallLayout(manifest: manifest, root: root)
        let sourceDir = directory.appending(path: "import-src", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try modelBytes.write(to: sourceDir.appending(path: file.path))

        let store = ModelStore(manifest: manifest, layout: layout)
        await store.importModel(from: sourceDir)
        let stateAfterImport = await store.currentState()
        XCTAssertTrue(stateAfterImport.isReady)

        // Place optional `second-ear-en-cafe.orlora` sidecar inside managed `engine/`.
        let installedGGUF = layout.engineDirectory.appending(path: file.path)
        let sidecar = ScribeCafeAddon.sidecarURL(beside: installedGGUF)
        try Data("ORLORA01-sidecar".utf8).write(to: sidecar)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sidecar.path))

        // Inventory validation must stay `.ready` with the optional sidecar present.
        let stateWithSidecar = await store.refreshState()
        XCTAssertTrue(stateWithSidecar.isReady, "optional cafe sidecar must not trip repairRequired: \(stateWithSidecar)")

        // A symlink disguised as the optional sidecar must still be rejected.
        let target = directory.appending(path: "outside.orlora")
        try Data("outside".utf8).write(to: target)
        try FileManager.default.removeItem(at: sidecar)
        try FileManager.default.createSymbolicLink(at: sidecar, withDestinationURL: target)
        let stateWithSymlink = await store.refreshState()
        XCTAssertTrue(stateWithSymlink.requiresRepair, "symlinked sidecar must still trigger repairRequired")
        try FileManager.default.removeItem(at: sidecar)
        try Data("ORLORA01-sidecar".utf8).write(to: sidecar)
        let stateRestored = await store.refreshState()
        XCTAssertTrue(stateRestored.isReady)

        // Removing the model must delete both the GGUF and `second-ear-en-cafe.orlora`.
        await store.delete()
        let stateAfterDelete = await store.currentState()
        XCTAssertEqual(stateAfterDelete, .notInstalled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sidecar.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: layout.modelDirectory.path))

        // Direct standalone sidecar cleanup helper removes all candidate sidecars cleanly.
        let standalone = directory.appending(path: "standalone-en.gguf")
        let s1 = ScribeCafeAddon.sidecarURL(beside: standalone)
        let s2 = URL(fileURLWithPath: standalone.path + ".orlora")
        try Data("a".utf8).write(to: s1)
        try Data("b".utf8).write(to: s2)
        let removed = try ScribeCafeAddon.removeSidecars(beside: standalone)
        XCTAssertEqual(removed, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: s1.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: s2.path))
    }
}

private final class AddonSpyReader: CohereReader, @unchecked Sendable {
    private let lock = NSLock()
    private var _hasAddon = false
    private var _isAddonEnabled = false
    private var _loadedPaths: [String] = []
    private var _readAddonStates: [Bool] = []
    private var _hearAheadAddonStates: [Bool] = []

    var supportsSharedMelPreEncode: Bool { true }
    var hasAddon: Bool { lock.withLock { _hasAddon } }
    var isAddonEnabled: Bool { lock.withLock { _isAddonEnabled } }
    var loadedPaths: [String] { lock.withLock { _loadedPaths } }
    var readAddonStates: [Bool] { lock.withLock { _readAddonStates } }
    var hearAheadAddonStates: [Bool] { lock.withLock { _hearAheadAddonStates } }

    func loadAddon(from file: URL?) -> Bool {
        lock.withLock {
            if let file {
                _loadedPaths.append(file.path)
                _hasAddon = true
            } else {
                _hasAddon = false
            }
            return true
        }
    }

    func setAddonEnabled(_ enabled: Bool) {
        lock.withLock { _isAddonEnabled = enabled }
    }

    func hearAhead(
        _: [Float], speakerConditioning _: SpeakerConditioning?, until _: CohereSecondEar.Stop
    ) -> CohereReading {
        lock.withLock { _hearAheadAddonStates.append(_isAddonEnabled) }
        return .text("")
    }

    func read(_ samples: [Float], knowing _: String, until _: CohereSecondEar.Stop) -> CohereReading {
        let on = lock.withLock { () -> Bool in
            _readAddonStates.append(_isAddonEnabled)
            return _isAddonEnabled
        }
        return .text(on ? "cafe-\(samples.count)" : "base-\(samples.count)")
    }

    func warmUp() -> CohereReading { .nothing }
}

/// Minimal valid 1-layer F32 `cohere_v2` GGUF and matching `ORLORA01` generator
/// for exercising real `OreScribeReader` + `ore_addon.c` without model downloads.
private enum SyntheticScribeGGUF {
    static let ch = 32
    static let width = 256
    static let heads = 4
    static let head = 64
    static let wide = 512
    static let taps = 5
    static let layers = 1
    static let wWidth = 256
    static let wHeads = 4
    static let wKV = 2
    static let wHead = 64
    static let wWide = 512
    static let writers = 1
    static let words = 256
    static let eos = 3

    static func build() -> Data {
        struct Tensor {
            let name: String
            let dims: [Int]
            let values: [Float]
        }
        var tensors: [Tensor] = []
        var seed: UInt32 = 0x1357_9bdf
        func nextF(_ spread: Float, _ level: Float) -> Float {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let u = Float(seed >> 8) / Float(1 << 24) - 0.5
            return level + spread * u
        }
        func add(_ name: String, _ dims: [Int], _ spread: Float = 0.1, _ level: Float = 0.0) {
            let n = dims.reduce(1, *)
            tensors.append(Tensor(name: name, dims: dims, values: (0..<n).map { _ in nextF(spread, level) }))
        }
        func addLin(_ p: String, _ k: Int, _ o: Int, bias: Bool, scale: Float = 0.25) {
            add(p + ".weight", [k, o], scale / sqrtf(Float(k)), 0)
            if bias { add(p + ".bias", [o], 0.02, 0) }
        }

        add("enc.pre_encode.conv.0.weight", [3, 3, 1, ch], 0.2)
        add("enc.pre_encode.conv.0.bias", [ch], 0.02)
        for i in 0..<2 {
            add("enc.pre_encode.conv.\(2 + 3 * i).weight", [3, 3, 1, ch], 0.2)
            add("enc.pre_encode.conv.\(2 + 3 * i).bias", [ch], 0.02)
            add("enc.pre_encode.conv.\(3 + 3 * i).weight", [1, 1, ch, ch], 0.2)
            add("enc.pre_encode.conv.\(3 + 3 * i).bias", [ch], 0.02)
        }
        addLin("enc.pre_encode.out", 16 * ch, width, bias: true)
        for l in 0..<layers {
            let b = "enc.blocks.\(l)."
            for f in 1...2 {
                add("\(b)norm_ff\(f).weight", [width], 0.05, 1.0)
                addLin("\(b)ff\(f).gate_proj", width, wide, bias: true)
                addLin("\(b)ff\(f).up_proj", width, wide, bias: true)
                addLin("\(b)ff\(f).down_proj", wide, width, bias: true)
            }
            add("\(b)norm_attn.weight", [width], 0.05, 1.0)
            addLin("\(b)attn.linear_q", width, heads * head, bias: false)
            addLin("\(b)attn.linear_k", width, heads * head, bias: false)
            addLin("\(b)attn.linear_v", width, heads * head, bias: false)
            addLin("\(b)attn.linear_out", heads * head, width, bias: true)
            add("\(b)attn.q_norm.weight", [head], 0.05, 1.0)
            add("\(b)attn.k_norm.weight", [head], 0.05, 1.0)
            add("\(b)norm_conv.weight", [width], 0.05, 1.0)
            addLin("\(b)conv.pointwise1", width, 2 * width, bias: true)
            add("\(b)conv.depthwise.weight", [taps, 1, width], 0.2)
            add("\(b)conv.depthwise.bias", [width], 0.02)
            add("\(b)conv.bn.weight", [width], 0.05, 1.0)
            add("\(b)conv.bn.bias", [width], 0.02)
            add("\(b)conv.bn.running_mean", [width], 0.02)
            add("\(b)conv.bn.running_var", [width], 0.02, 1.0)
            addLin("\(b)conv.pointwise2", width, width, bias: true)
        }
        add("enc.final_norm.weight", [width], 0.05, 1.0)
        addLin("enc_dec_proj", width, wWidth, bias: false, scale: 0.05)

        // Bias EOS (token 3) so greedy decode terminates cleanly (`hit_limit == 0`).
        var embed = [Float](repeating: 0, count: wWidth * words)
        for tok in 0..<words {
            let base = tok * wWidth
            if tok == eos {
                for j in 0..<wWidth { embed[base + j] = 0.5 }
            } else if tok < 12 {
                for j in 0..<wWidth { embed[base + j] = 0.15 }
            } else {
                for j in 0..<wWidth { embed[base + j] = nextF(0.02, 0.0) }
            }
        }
        tensors.append(Tensor(name: "dec.embed.token.weight", dims: [wWidth, words], values: embed))

        for l in 0..<writers {
            let b = "dec.blocks.\(l)."
            let a = wHeads * wHead, kv = wKV * wHead
            add("\(b)norm_self.weight", [wWidth], 0.02, 1.0)
            addLin("\(b)self_attn.q", wWidth, a, bias: false, scale: 0.05)
            addLin("\(b)self_attn.k", wWidth, kv, bias: false, scale: 0.05)
            addLin("\(b)self_attn.v", wWidth, kv, bias: false, scale: 0.05)
            addLin("\(b)self_attn.out", a, wWidth, bias: false, scale: 0.05)
            add("\(b)self_attn.q_norm.weight", [wHead], 0.02, 1.0)
            add("\(b)self_attn.k_norm.weight", [wHead], 0.02, 1.0)
            add("\(b)norm_cross.weight", [wWidth], 0.02, 1.0)
            addLin("\(b)cross_attn.q", wWidth, a, bias: false, scale: 0.05)
            addLin("\(b)cross_attn.k", wWidth, a, bias: false, scale: 0.05)
            addLin("\(b)cross_attn.v", wWidth, a, bias: false, scale: 0.05)
            addLin("\(b)cross_attn.out", a, wWidth, bias: false, scale: 0.05)
            add("\(b)cross_attn.q_norm.weight", [wHead], 0.02, 1.0)
            add("\(b)cross_attn.k_norm.weight", [wHead], 0.02, 1.0)
            add("\(b)norm_ff.weight", [wWidth], 0.02, 1.0)
            addLin("\(b)ffn.gate_proj", wWidth, wWide, bias: false, scale: 0.05)
            addLin("\(b)ffn.up_proj", wWidth, wWide, bias: false, scale: 0.05)
            addLin("\(b)ffn.down_proj", wWide, wWidth, bias: false, scale: 0.05)
        }
        add("dec.final_norm.weight", [wWidth], 0.02, 1.0)

        var b = Data()
        func putU32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { b.append(contentsOf: $0) } }
        func putU64(_ v: UInt64) { var x = v.littleEndian; withUnsafeBytes(of: &x) { b.append(contentsOf: $0) } }
        func putF32(_ v: Float) { putU32(v.bitPattern) }
        func putStr(_ s: String) { let d = Data(s.utf8); putU64(UInt64(d.count)); b.append(d) }

        b.append(contentsOf: "GGUF".utf8)
        putU32(3)
        putU64(UInt64(tensors.count))
        let kvCountOffset = b.count
        putU64(0)
        var kvCount: UInt64 = 0
        func kvS(_ k: String, _ v: String) { putStr(k); putU32(8); putStr(v); kvCount += 1 }
        func kvU(_ k: String, _ v: Int) { putStr(k); putU32(4); putU32(UInt32(v)); kvCount += 1 }
        func kvF(_ k: String, _ v: Float) { putStr(k); putU32(6); putF32(v); kvCount += 1 }

        kvS("general.architecture", "cohere_v2")
        kvU("general.alignment", 32)
        kvU("stt.frontend.num_mels", 128)
        kvU("stt.frontend.sample_rate", 16_000)
        kvU("stt.frontend.n_fft", 512)
        kvU("stt.frontend.win_length", 400)
        kvU("stt.frontend.hop_length", 160)
        kvF("stt.frontend.pre_emphasis", 0.97)
        kvF("stt.frontend.f_min", 0.0)
        kvF("stt.frontend.f_max", 8_000.0)
        kvU("stt.cohere_v2.encoder.n_layers", layers)
        kvU("stt.cohere_v2.encoder.d_model", width)
        kvU("stt.cohere_v2.encoder.n_heads", heads)
        kvU("stt.cohere_v2.encoder.head_dim", head)
        kvS("stt.cohere_v2.encoder.ffn_act", "swiglu_silu")
        kvF("stt.cohere_v2.encoder.ffn_residual_scale", 0.5)
        kvS("stt.cohere_v2.encoder.norm", "rms_norm")
        kvF("stt.cohere_v2.encoder.rms_norm_eps", 1e-6)
        kvF("stt.cohere_v2.encoder.rope_theta", 10_000.0)
        kvS("stt.cohere_v2.encoder.rope_style", "neox")
        kvU("stt.cohere_v2.encoder.conv_kernel", taps)
        kvS("stt.cohere_v2.encoder.conv_act", "silu")
        kvU("stt.cohere_v2.encoder.subsampling_factor", 8)
        kvU("stt.cohere_v2.encoder.subsampling_channels", ch)
        kvS("stt.cohere_v2.encoder.subsampling_act", "silu")
        kvU("stt.cohere_v2.decoder.n_layers", writers)
        kvU("stt.cohere_v2.decoder.d_model", wWidth)
        kvU("stt.cohere_v2.decoder.n_heads", wHeads)
        kvU("stt.cohere_v2.decoder.n_kv_heads", wKV)
        kvU("stt.cohere_v2.decoder.cross_n_heads", wHeads)
        kvU("stt.cohere_v2.decoder.head_dim", wHead)
        kvS("stt.cohere_v2.decoder.ffn_act", "swiglu_silu")
        kvF("stt.cohere_v2.decoder.rms_norm_eps", 1e-6)
        kvF("stt.cohere_v2.decoder.rope_theta", 10_000.0)
        kvS("stt.cohere_v2.decoder.rope_style", "neox")
        kvU("stt.cohere_v2.generation.max_length", 16)
        for (k, vals) in [
            ("stt.cohere_v2.prompt.prefix_token_ids", [9, 7, 4, 5]),
            ("stt.cohere_v2.prompt.transcript_style_token_ids", [6, 8]),
            ("stt.cohere_v2.prompt.language_token_ids", [10, 11]),
        ] {
            putStr(k); putU32(9); putU32(5); putU64(UInt64(vals.count))
            for v in vals { putU32(UInt32(v)) }
            kvCount += 1
        }
        kvU("stt.cohere_v2.prompt.auto_language_token_id", 2)
        putStr("stt.cohere_v2.prompt.languages"); putU32(9); putU32(8); putU64(2); putStr("en"); putStr("fr"); kvCount += 1
        kvU("tokenizer.ggml.eos_token_id", eos)
        putStr("tokenizer.ggml.tokens"); putU32(9); putU32(8); putU64(UInt64(words)); kvCount += 1
        for i in 0..<words {
            if i == 0 { putStr("<unk>") }
            else if i < 12 { putStr("<|p\(i)|>") }
            else { putStr("\u{2581}w\(i)") }
        }
        putStr("tokenizer.ggml.token_type"); putU32(9); putU32(5); putU64(UInt64(words)); kvCount += 1
        for i in 0..<words { putU32(i == 0 ? 2 : i < 12 ? 3 : 1) }

        var leKV = kvCount.littleEndian
        withUnsafeBytes(of: &leKV) { raw in b.replaceSubrange(kvCountOffset..<kvCountOffset + 8, with: raw) }

        var off: UInt64 = 0
        for t in tensors {
            putStr(t.name)
            putU32(UInt32(t.dims.count))
            for d in t.dims { putU64(UInt64(d)) }
            putU32(0) // F32
            putU64(off)
            let bytes = UInt64(t.values.count * 4)
            off += (bytes + 31) & ~31
        }
        let pad0 = (32 - (b.count & 31)) & 31
        if pad0 > 0 { b.append(Data(count: pad0)) }
        for t in tensors {
            for v in t.values { putF32(v) }
            let pad = (32 - ((t.values.count * 4) & 31)) & 31
            if pad > 0 { b.append(Data(count: pad)) }
        }
        return b
    }

    static func buildOrlora(arch: UInt32, baseSHA: Data) -> Data {
        func align64(_ n: Int) -> Int { (n + 63) & ~63 }
        func crc32(_ bytes: [UInt8]) -> UInt32 {
            let tbl: [UInt32] = [
                0x0000_0000, 0x1db7_1064, 0x3b6e_20c8, 0x26d9_30ac,
                0x76dc_4190, 0x6b6b_51f4, 0x4db2_6158, 0x5005_713c,
                0xedb8_8320, 0xf00f_9344, 0xd6d6_a3e8, 0xcb61_b38c,
                0x9b64_c2b0, 0x86d3_d2d4, 0xa00a_e278, 0xbdbd_f21c,
            ]
            var crc: UInt32 = 0xffff_ffff
            for byte in bytes {
                crc ^= UInt32(byte)
                crc = (crc >> 4) ^ tbl[Int(crc & 0x0f)]
                crc = (crc >> 4) ^ tbl[Int(crc & 0x0f)]
            }
            return ~crc
        }
        // Two valid entries: enc layer 0 slot 0 (ff1.gate_proj: 64 -> 128) and dec layer 0 slot 0 (self_attn.q: 64 -> 64).
        let specs: [(sec: UInt16, layer: UInt16, slot: UInt16, rank: UInt16, inD: UInt32, outD: UInt32, scale: Float)] = [
            (0, 0, 0, 4, UInt32(width), UInt32(wide), 1.0),
            (1, 0, 0, 4, UInt32(wWidth), UInt32(wHeads * wHead), 1.0),
        ]
        let dataStart = align64(96 + specs.count * 40)
        var aOffs: [Int] = [], bOffs: [Int] = []
        var cur = 0
        for s in specs {
            aOffs.append(cur)
            cur += align64(Int(s.rank) * Int(s.inD) * 2)
            bOffs.append(cur)
            cur += align64(Int(s.outD) * Int(s.rank) * 2)
        }
        var buf = [UInt8](repeating: 0, count: dataStart + cur)
        func put<T: FixedWidthInteger>(_ off: Int, _ val: T) {
            withUnsafeBytes(of: val.littleEndian) { raw in
                for i in 0..<raw.count { buf[off + i] = raw[i] }
            }
        }
        for (i, byte) in Array("ORLORA01".utf8).enumerated() { buf[i] = byte }
        put(8, UInt32(1))
        put(12, UInt32(1)) // CRC32
        put(16, arch)
        put(20, UInt32(1)) // FP16
        put(24, UInt32(specs.count))
        for (i, byte) in baseSHA.enumerated() where i < 32 { buf[40 + i] = byte }
        put(72, UInt64(cur))

        for (idx, s) in specs.enumerated() {
            let e = 96 + idx * 40
            put(e + 0, s.sec)
            put(e + 2, s.layer)
            put(e + 4, s.slot)
            put(e + 6, s.rank)
            put(e + 8, s.inD)
            put(e + 12, s.outD)
            put(e + 16, s.scale.bitPattern)
            put(e + 24, UInt64(aOffs[idx]))
            put(e + 32, UInt64(bOffs[idx]))
            for i in 0..<(Int(s.rank) * Int(s.inD)) {
                put(dataStart + aOffs[idx] + i * 2, UInt16((i & 1) == 0 ? 0x2800 : 0xa800)) // +-0.03125
            }
            for i in 0..<(Int(s.outD) * Int(s.rank)) {
                put(dataStart + bOffs[idx] + i * 2, UInt16((i & 1) == 0 ? 0x2800 : 0xa800)) // +-0.03125
            }
        }
        put(32, crc32(Array(buf[dataStart...])))
        put(36, crc32(Array(buf[0..<36]) + Array(buf[40..<dataStart])))
        return Data(buf)
    }
}
#endif
