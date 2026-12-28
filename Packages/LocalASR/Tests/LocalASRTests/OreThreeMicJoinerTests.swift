import AVFoundation
import DictationCore
import Foundation
import ORE
import os
import XCTest
@testable import LocalASR

final class OreThreeMicJoinerTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let basePath = ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory()
        let dir = URL(fileURLWithPath: basePath, isDirectory: true)
            .appending(path: "ore-three-mic-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    /// Synthesizes a 3-channel room scene at `sampleRate` (16 kHz or 48 kHz):
    /// owner broadside (0 sample delay across the 3 mics) + loud off-axis
    /// stranger (fractional-sample delay across the 3 mics, 90 degrees).
    private func synthesizeThreeChannelScene(
        sampleRate: Int,
        seconds: Double
    ) -> (planar: [[Float]], owner: [Float], fddt: [Float]) {
        let n = Int(Double(sampleRate) * seconds)
        let sr = Double(sampleRate)
        var owner = [Float](repeating: 0, count: n)
        var stranger = [Float](repeating: 0, count: n)

        var rng: UInt64 = 0x1234_5678_9abc_def0
        func nextUniform() -> Float {
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            return Float(Double(rng >> 33) / Double(1 << 31)) - 1.0
        }

        // Broadband speech-like glottal pulse + aspiration (covers all speech bins)
        var ownPhase = 0.0, strPhase = 0.0
        var ownLp: Float = 0, strLp: Float = 0
        for i in 0..<n {
            let t = Double(i) / sr
            let ownOn = (t >= 0.8 && t < 2.8) || (t >= 3.8 && t < 5.6)
            if ownOn {
                let f0 = 128.0 * (1.0 + 0.14 * sin(2 * .pi * 1.4 * t))
                ownPhase += f0 / sr
                if ownPhase >= 1.0 { ownPhase -= 1.0 }
                let exc: Float = (ownPhase < 0.08 ? 1.0 : -0.087) + 0.30 * nextUniform()
                ownLp = 0.55 * ownLp + 0.45 * exc
                let env = Float(0.45 + 0.55 * (0.5 - 0.5 * cos(2 * .pi * 3.5 * t)))
                owner[i] = 0.14 * env * ownLp
            }
            let strOn = (t >= 0.1 && t < 2.4) || (t >= 3.0 && t < 5.2)
            if strOn {
                let f0 = 205.0 * (1.0 + 0.12 * sin(2 * .pi * 1.9 * t))
                strPhase += f0 / sr
                if strPhase >= 1.0 { strPhase -= 1.0 }
                let exc: Float = (strPhase < 0.08 ? 1.0 : -0.087) + 0.30 * nextUniform()
                strLp = 0.50 * strLp + 0.50 * exc
                let env = Float(0.45 + 0.55 * (0.5 - 0.5 * cos(2 * .pi * 4.2 * t)))
                stranger[i] = 0.14 * env * strLp
            }
        }

        // Stranger arrives at 90 degrees on a 6 cm spacing -> 175 us per mic step
        let stepDelay = 0.000175 * sr
        func delayed(_ sig: [Float], by d: Double, at idx: Int) -> Float {
            let pos = Double(idx) - d
            let i0 = Int(floor(pos))
            let frac = Float(pos - Double(i0))
            let s0 = (i0 >= 0 && i0 < sig.count) ? sig[i0] : 0
            let s1 = (i0 + 1 >= 0 && i0 + 1 < sig.count) ? sig[i0 + 1] : 0
            return s0 + frac * (s1 - s0)
        }

        var ch0 = [Float](repeating: 0, count: n)
        var ch1 = [Float](repeating: 0, count: n)
        var ch2 = [Float](repeating: 0, count: n)

        for i in 0..<n {
            ch0[i] = owner[i] + delayed(stranger, by: 0.0, at: i) + 0.004 * nextUniform()
            ch1[i] = owner[i] + delayed(stranger, by: stepDelay, at: i) + 0.004 * nextUniform()
            ch2[i] = owner[i] + delayed(stranger, by: 2.0 * stepDelay, at: i) + 0.004 * nextUniform()
        }

        // 80 ms Voice Lock FDDT rows on 16 kHz timeline
        let n16 = sampleRate == 48_000 ? (n / 3) : n
        let steps = n16 / 1280 + 1
        var fddt = [Float](repeating: 0, count: steps * 4)
        for s in 0..<steps {
            let a = Int(Double(s) * 0.08 * sr)
            let b = min(n, Int(Double(s + 1) * 0.08 * sr))
            var oe = 0.0, se = 0.0
            for i in a..<b {
                oe += Double(owner[i] * owner[i])
                se += Double(stranger[i] * stranger[i])
            }
            let orms = sqrt(oe / Double(max(1, b - a)))
            let srms = sqrt(se / Double(max(1, b - a)))
            let voiced = orms > 0.01 || srms > 0.01
            let sim: Float = voiced ? Float(0.12 + 0.65 * orms / (orms + srms + 1e-6)) : 0
            fddt[s * 4 + 0] = sim
            fddt[s * 4 + 1] = sim * 0.95
            fddt[s * 4 + 3] = voiced ? 1.0 : 0.0
        }

        return ([ch0, ch1, ch2], owner, fddt)
    }

    private func sisdrAligned(_ est: [Float], _ ref: [Float], range: Range<Int>, centerLag: Int, radius: Int) -> Float {
        var bestCorr = -1.0
        var bestLag = centerLag
        for lag in (centerLag - radius)...(centerLag + radius) {
            var dot = 0.0, e1 = 0.0, e2 = 0.0
            for i in range {
                let j = i + lag
                guard j >= 0, j < est.count, i < ref.count else { continue }
                let a = Double(est[j]), b = Double(ref[i])
                dot += a * b
                e1 += a * a
                e2 += b * b
            }
            let c = dot / (sqrt(e1 * e2) + 1e-18)
            if c > bestCorr {
                bestCorr = c
                bestLag = lag
            }
        }
        var dot = 0.0, refE = 0.0
        for i in range {
            let j = i + bestLag
            guard j >= 0, j < est.count, i < ref.count else { continue }
            dot += Double(est[j]) * Double(ref[i])
            refE += Double(ref[i]) * Double(ref[i])
        }
        let alpha = dot / (refE + 1e-18)
        var sigE = 0.0, errE = 0.0
        for i in range {
            let j = i + bestLag
            guard j >= 0, j < est.count, i < ref.count else { continue }
            let s = alpha * Double(ref[i])
            let e = Double(est[j]) - s
            sigE += s * s
            errE += e * e
        }
        return Float(10.0 * log10((sigE + 1e-18) / (errE + 1e-18)))
    }

    private func writeThreeChannelWAV(_ planar: [[Float]], sampleRate: Int, to url: URL) throws {
        let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(planar.count))!
        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Double(sampleRate),
            interleaved: false,
            channelLayout: layout
        )
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: Double(sampleRate),
            AVNumberOfChannelsKey: planar.count,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let file = try AVAudioFile(
            forWriting: url,
            settings: settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        let frames = planar[0].count
        let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        buf.frameLength = AVAudioFrameCount(frames)
        for c in 0..<planar.count {
            let dst = buf.floatChannelData![c]
            planar[c].withUnsafeBufferPointer { src in
                dst.update(from: src.baseAddress!, count: frames)
            }
        }
        try file.write(from: buf)
    }

    /// What the app does with a take: joins it, and joins its start at a pause.
    func testJoinSuppressesAStrangerAlsoWithMarksThatEndEarly() throws {
        let scene = synthesizeThreeChannelScene(sampleRate: 16_000, seconds: 6.0)
        let provider = OreThreeMicProvider(isEnabled: { true })
        let session = try XCTUnwrap(provider.openSession(sampleRate: 16_000, channels: 3))
        let range = 24_000..<86_000
        let before = sisdrAligned(scene.planar[0], scene.owner, range: range, centerLag: 0, radius: 16)
        for unmarked in [0, 25] {
            let marks = Array(scene.fddt.dropLast(unmarked * 4))
            let joined = try XCTUnwrap(session.joinOffline(planar: scene.planar, fddt: marks))
            XCTAssertEqual(joined.count, scene.owner.count)
            let gain = sisdrAligned(joined, scene.owner, range: range, centerLag: 0, radius: 32) - before
            XCTAssertGreaterThan(gain, 5, "\(unmarked) rows missing: only \(gain) dB")
        }
        let start = scene.planar.map { Array($0[..<64_000]) }
        XCTAssertEqual(session.joinOffline(planar: start, fddt: scene.fddt)?.count, 64_000)
        XCTAssertNil(session.joinOffline(planar: Array(scene.planar.prefix(2)), fddt: nil))
        XCTAssertNil(provider.openSession(sampleRate: 44_100, channels: 3))
    }

    func testJoinWAVOfflineStreamingAndPassthrough() throws {
        let dir = try makeTempDir()
        let scene48 = synthesizeThreeChannelScene(sampleRate: 48_000, seconds: 4.0)
        let in48URL = dir.appending(path: "take48_3ch.wav")
        let outOff16URL = dir.appending(path: "joined_off16.wav")
        let outOff48URL = dir.appending(path: "joined_off48.wav")
        let outStrm16URL = dir.appending(path: "joined_strm16.wav")
        let outLive16URL = dir.appending(path: "joined_live16.wav")
        let outLive48URL = dir.appending(path: "joined_live48.wav")
        try writeThreeChannelWAV(scene48.planar, sampleRate: 48_000, to: in48URL)

        let resOff16 = try OreThreeMicJoiner.joinWAV(
            inputURL: in48URL,
            outputURL: outOff16URL,
            mode: .offline,
            outputSampleRate: 16_000
        )
        XCTAssertEqual(resOff16.inputChannels, 3)
        XCTAssertEqual(resOff16.inputSampleRate, 48_000)
        XCTAssertEqual(resOff16.outputSampleRate, 16_000)
        XCTAssertEqual(resOff16.outputFrames, scene48.owner.count / 3)

        let resOff48 = try OreThreeMicJoiner.joinWAV(
            inputURL: in48URL,
            outputURL: outOff48URL,
            mode: .offline,
            outputSampleRate: 48_000
        )
        XCTAssertEqual(resOff48.outputSampleRate, 48_000)
        XCTAssertEqual(resOff48.outputFrames, scene48.owner.count)

        let resStrm16 = try OreThreeMicJoiner.joinWAV(
            inputURL: in48URL,
            outputURL: outStrm16URL,
            mode: .streaming,
            outputSampleRate: 16_000
        )
        XCTAssertEqual(resStrm16.outputSampleRate, 16_000)
        XCTAssertGreaterThan(resStrm16.outputFrames, scene48.owner.count / 3 - 2048)

        let resLive16 = try OreThreeMicJoiner.joinWAV(
            inputURL: in48URL,
            outputURL: outLive16URL,
            mode: .live,
            outputSampleRate: 16_000
        )
        XCTAssertEqual(resLive16.outputSampleRate, 16_000)
        XCTAssertEqual(resLive16.outputFrames, scene48.owner.count / 3)

        let resLive48 = try OreThreeMicJoiner.joinWAV(
            inputURL: in48URL,
            outputURL: outLive48URL,
            mode: .live,
            outputSampleRate: 48_000
        )
        XCTAssertEqual(resLive48.outputSampleRate, 48_000)
        XCTAssertEqual(resLive48.outputFrames, scene48.owner.count)

        // Verify written mono WAVs are readable via AVAudioFile
        for url in [outOff16URL, outLive16URL] {
            let checkFile = try AVAudioFile(forReading: url)
            XCTAssertEqual(checkFile.fileFormat.channelCount, 1)
            XCTAssertEqual(Int(checkFile.fileFormat.sampleRate.rounded()), 16_000)
            XCTAssertGreaterThan(checkFile.length, 0)
        }
    }

    private func runDirectEngineLive(planar: [[Float]], sampleRate: Int, fddt: [Float]? = nil) throws -> [Float] {
        let channels = planar.count
        let frames = planar[0].count
        let expected16k = sampleRate == 48_000 ? (frames / 3) : frames
        var cfg = ore_mics_live_config(
            sample_rate: Int32(sampleRate),
            channels: Int32(channels),
            want_48k_out: 0,
            aim_interval_ms: 0,
            cacgmm_rounds: 0,
            prior: nil
        )
        guard let m = ore_mics_live_open(&cfg) else {
            throw OreThreeMicJoiner.Failure.joinFailed("ore_mics_live_open failed")
        }
        defer { ore_mics_live_close(m) }

        if let fddt, !fddt.isEmpty {
            _ = fddt.withUnsafeBufferPointer {
                ore_mics_live_push_fddt(m, 0, $0.baseAddress, Int32(fddt.count / 4))
            }
        }
        var out16 = [Float](repeating: 0, count: expected16k + Int(ORE_MICS_FFT_SIZE) * 2)
        var got16: Int32 = 0
        var flush16: Int32 = 0
        let rc = OreThreeMicSession.withPlanarPointers(planar, channels: channels) { ptrs in
            out16.withUnsafeMutableBufferPointer { dst in
                ore_mics_live_process_planar(
                    m, ptrs, Int32(frames), dst.baseAddress, Int32(dst.count), &got16, nil, 0, nil
                )
            }
        }
        XCTAssertEqual(rc, ORE_OK)
        let frc = out16.withUnsafeMutableBufferPointer { dst in
            ore_mics_live_flush(
                m, dst.baseAddress!.advanced(by: Int(got16)), Int32(dst.count - Int(got16)), &flush16, nil, 0, nil
            )
        }
        XCTAssertEqual(frc, ORE_OK)
        let total = Int(got16) + Int(flush16)
        let lat = Int(ore_mics_live_latency_samples_16k(m))
        let keep = max(0, min(expected16k, total - lat))
        return Array(out16[lat..<(lat + keep)])
    }

    func testLiveSessionMatchesEngineOutputSampleBySampleAcross16kAnd48k() throws {
        let provider = OreThreeMicProvider(isEnabled: { true })
        XCTAssertEqual(provider.joinMode(), .live)
        for rate in [16_000, 48_000] {
            let scene = synthesizeThreeChannelScene(sampleRate: rate, seconds: 3.0)
            let expected = try runDirectEngineLive(planar: scene.planar, sampleRate: rate)

            let session = try XCTUnwrap(provider.openLiveSession(sampleRate: rate, channels: 3))
            XCTAssertEqual(session.latencySamples16k, ThreeMicSettings.liveLatencySamples16k)

            let frames = scene.planar[0].count
            var interleaved = [Float](repeating: 0, count: frames * 3)
            for i in 0..<frames {
                interleaved[i * 3 + 0] = scene.planar[0][i]
                interleaved[i * 3 + 1] = scene.planar[1][i]
                interleaved[i * 3 + 2] = scene.planar[2][i]
            }

            let chunkSizes = [137, 512, 1_536, 4_800]
            var actual: [Float] = []
            var pos = 0
            var idx = 0
            while pos < frames {
                let len = min(chunkSizes[idx % chunkSizes.count], frames - pos)
                idx += 1
                let chunk = Array(interleaved[(pos * 3)..<((pos + len) * 3)])
                let emitted = try XCTUnwrap(chunk.withUnsafeBufferPointer {
                    session.processInterleaved($0, frames: len)
                })
                actual.append(contentsOf: emitted)
                pos += len
            }
            let flushed = try XCTUnwrap(session.flush())
            XCTAssertLessThanOrEqual(flushed.count, ThreeMicSettings.liveLatencySamples16k + 512)
            actual.append(contentsOf: flushed)

            XCTAssertEqual(actual.count, expected.count, "rate \(rate)")
            for i in 0..<min(actual.count, expected.count) {
                XCTAssertEqual(actual[i], expected[i], accuracy: 0, "sample \(i) mismatch at \(rate) Hz")
            }
        }
    }

    /// A pause of the take is written as 0.4 s of digital silence, through the joiner. What is said after
    /// it is joined as well as without a pause, and no microphone counts as broken.
    func testThePauseOfATakeDoesNotSpoilTheJoinedSoundAfterIt() throws {
        let scene = synthesizeThreeChannelScene(sampleRate: 16_000, seconds: 6.0)
        let provider = OreThreeMicProvider(isEnabled: { true })
        func joined(_ planar: [[Float]]) throws -> (sound: [Float], stats: ThreeMicLiveStats) {
            let session = try XCTUnwrap(provider.openLiveSession(sampleRate: 16_000, channels: 3))
            var out: [Float] = [], at = 0
            while at < planar[0].count {
                let end = min(at + 512, planar[0].count)
                out += try XCTUnwrap(session.processPlanar(planar.map { Array($0[at..<end]) }))
                at = end
            }
            out += try XCTUnwrap(session.flush())
            return (out, session.stats())
        }
        let pause = 48_000, seam = 6_400
        let through = try joined(scene.planar)
        let paused = try joined(scene.planar.map { $0[..<pause] + [Float](repeating: 0, count: seam) + $0[pause...] })

        XCTAssertEqual(paused.sound.count, scene.owner.count + seam)
        XCTAssertTrue(paused.sound.allSatisfy(\.isFinite))
        XCTAssertFalse(paused.stats.channelDead.contains(true))
        // The joiner's window (2,048) lets the first word reach up to 0.1 s ahead of itself.
        let silence = paused.sound[(pause + 512)..<(pause + seam - 1_536)]
        XCTAssertLessThan(silence.map(abs).max() ?? 1, 0.000_1)
        let cut = Array(paused.sound[..<pause] + paused.sound[(pause + seam)...])
        let range = 64_000..<88_000
        let without = sisdrAligned(through.sound, scene.owner, range: range, centerLag: 0, radius: 32)
        let with = sisdrAligned(cut, scene.owner, range: range, centerLag: 0, radius: 32)
        XCTAssertGreaterThan(with, without - 1, "\(with) dB after a pause, \(without) dB without one")
    }

    /// The start is joined again as a whole, by the marks that came: as good as the exact
    /// join, better than while it ran, and the running join doesn't notice.
    func testTheTakeIsJoinedAgainWithAllThatIsKnown() throws {
        let provider = OreThreeMicProvider(isEnabled: { true })
        for rate in [16_000, 48_000] {
            let scene = synthesizeThreeChannelScene(sampleRate: rate, seconds: 12), step = rate / 16_000
            func run(asking: Bool) throws -> (sound: [Float], session: any ThreeMicLiveSession) {
                let session = try XCTUnwrap(provider.openLiveSession(sampleRate: rate, channels: 3))
                var out: [Float] = [], told = 0
                for start in stride(from: 0, to: scene.owner.count, by: 480 * step) {
                    let range = start..<min(scene.owner.count, start + 480 * step)
                    if start.isMultiple(of: 960 * step) {
                        out += try XCTUnwrap(session.processPlanar(scene.planar.map { Array($0[range]) }))
                    } else {
                        let woven = range.flatMap { index in scene.planar.map { $0[index] } }
                        out += try XCTUnwrap(woven.withUnsafeBufferPointer { session.processInterleaved($0, frames: range.count) })
                    }
                    // Voice Lock speaks about once a second, for the first time after two.
                    let known = min(range.upperBound / step / 1_280, scene.fddt.count / 4)
                    if range.upperBound >= 32_000 * step, known >= told + 12 {
                        XCTAssertTrue(session.pushFDDT(firstStep: told, fddt: Array(scene.fddt[(4 * told)..<(4 * known)])))
                        told = known
                    }
                    if asking, start == 480 * step * 200 { XCTAssertEqual(session.joinedAgain(first: 90_000)?.count, 90_000) }
                }
                return (out + (try XCTUnwrap(session.flush())), session)
            }
            let (running, session) = try run(asking: true)
            XCTAssertEqual(try run(asking: false).sound, running)

            let count = 96_000, again = try XCTUnwrap(session.joinedAgain(first: count), "\(rate)")
            XCTAssertEqual(again.count, count)
            XCTAssertEqual(session.joinedAgain(first: count), again)
            XCTAssertEqual(session.joinedAgain(first: ThreeMicLookBack.most)?.count, ThreeMicLookBack.most)
            for wrong in [0, -1, ThreeMicLookBack.most + 1] { XCTAssertNil(session.joinedAgain(first: wrong)) }

            let exact = try XCTUnwrap(provider.openSession(sampleRate: rate, channels: 3)?.joinOffline(
                planar: scene.planar.map { Array($0[..<(count * step)]) }, fddt: Array(scene.fddt[..<(4 * 75)])
            ))
            XCTAssertEqual(again, exact, "\(rate)")
            let owner = stride(from: 0, to: scene.owner.count, by: step).map { scene.owner[$0] }, start = 13_600..<36_000
            let before = sisdrAligned(running, owner, range: start, centerLag: 0, radius: 32)
            let after = sisdrAligned(again, owner, range: start, centerLag: 0, radius: 32)
            XCTAssertGreaterThan(after, before + 3, "\(after) dB joined again, \(before) dB running, \(rate)")
        }
        let short = try XCTUnwrap(provider.openLiveSession(sampleRate: 48_000, channels: 3))
        _ = short.processPlanar([[Float]](repeating: [Float](repeating: 0.01, count: 4_800), count: 3))
        XCTAssertEqual(short.joinedAgain(first: 1_600)?.count, 1_600)
        XCTAssertNil(short.joinedAgain(first: 1_601), "not heard yet")
    }

    func testLiveSessionZeroPointFourSecondTakeAndTenMinuteBoundedMemory() throws {
        let provider = OreThreeMicProvider(isEnabled: { true })
        for rate in [16_000, 48_000] {
            let scene = synthesizeThreeChannelScene(sampleRate: rate, seconds: 0.4)
            let expected = try runDirectEngineLive(planar: scene.planar, sampleRate: rate)
            let session = try XCTUnwrap(provider.openLiveSession(sampleRate: rate, channels: 3))
            var out = try XCTUnwrap(session.processPlanar(scene.planar))
            out.append(contentsOf: try XCTUnwrap(session.flush()))
            XCTAssertEqual(out.count, 6_400)
            XCTAssertEqual(out, expected)
        }

        // 10-minute streaming take (600 s at 16 kHz) with strictly constant engine memory
        let longSession = try XCTUnwrap(provider.openLiveSession(sampleRate: 16_000, channels: 3))
        let initialMem = longSession.stats().memoryBytes
        XCTAssertGreaterThan(initialMem, 0)
        XCTAssertLessThan(initialMem, 8 * 1024 * 1024)

        let block = synthesizeThreeChannelScene(sampleRate: 16_000, seconds: 1.0).planar
        var totalSamples = 0
        for _ in 0..<600 {
            let emitted = try XCTUnwrap(longSession.processPlanar(block))
            totalSamples += emitted.count
        }
        let tail = try XCTUnwrap(longSession.flush())
        totalSamples += tail.count
        let finalStats = longSession.stats()
        XCTAssertEqual(totalSamples, 600 * 16_000)
        XCTAssertEqual(finalStats.memoryBytes, initialMem, "engine memory must remain strictly fixed")
    }

    func testLiveSessionVoiceLockMarksBlindAndSilentMic() throws {
        let scene = synthesizeThreeChannelScene(sampleRate: 16_000, seconds: 6.0)
        let provider = OreThreeMicProvider(isEnabled: { true })
        let range = 40_000..<90_000
        let before = sisdrAligned(scene.planar[0], scene.owner, range: range, centerLag: 0, radius: 16)

        // Taught voice: stream in 0.5 s chunks pushing lagged FDDT + pushMark
        let taught = try XCTUnwrap(provider.openLiveSession(sampleRate: 16_000, channels: 3))
        var taughtOut: [Float] = []
        let chunk = 8_000 // 0.5 s at 16 kHz
        let totalSteps = scene.fddt.count / 4
        var nextStep = 0
        var pos = 0
        while pos < scene.owner.count {
            let len = min(chunk, scene.owner.count - pos)
            let slice = scene.planar.map { Array($0[pos..<(pos + len)]) }
            taughtOut.append(contentsOf: try XCTUnwrap(taught.processPlanar(slice)))
            pos += len
            let avail = max(0, (pos - 8_000) / 1_280)
            if avail > nextStep {
                let count = min(avail - nextStep, totalSteps - nextStep)
                if count > 0 {
                    let rows = Array(scene.fddt[(nextStep * 4)..<((nextStep + count) * 4)])
                    XCTAssertTrue(taught.pushFDDT(firstStep: nextStep, fddt: rows))
                    nextStep += count
                }
            }
        }
        XCTAssertTrue(taught.pushMark(startSample16k: Int64(pos - 1_280), endSample16k: Int64(pos), ownerProbability: 0.85))
        taughtOut.append(contentsOf: try XCTUnwrap(taught.flush()))
        XCTAssertTrue(taught.stats().usedVoiceLock)
        let taughtGain = sisdrAligned(taughtOut, scene.owner, range: range, centerLag: 0, radius: 32) - before
        // While he speaks the joiner is careful with him: never worse than one microphone.
        // Its 3 dB come when the take is joined again as a whole.
        XCTAssertGreaterThan(taughtGain, 0)
        let again = try XCTUnwrap(taught.joinedAgain(first: taughtOut.count))
        XCTAssertGreaterThan(sisdrAligned(again, scene.owner, range: range, centerLag: 0, radius: 32) - before, 3.0)

        // Blind mode (no taught voice)
        let blind = try XCTUnwrap(provider.openLiveSession(sampleRate: 16_000, channels: 3))
        let blindOut = try XCTUnwrap(blind.processPlanar(scene.planar)) + (try XCTUnwrap(blind.flush()))
        XCTAssertFalse(blind.stats().usedVoiceLock)
        XCTAssertEqual(blindOut.count, scene.owner.count)

        // Channel 0 falls silent mid-take -> switches ref to ch 1 cleanly
        var silentCh0 = scene.planar
        for i in 32_000..<silentCh0[0].count { silentCh0[0][i] = 0 }
        let faulted = try XCTUnwrap(provider.openLiveSession(sampleRate: 16_000, channels: 3))
        let faultOut = try XCTUnwrap(faulted.processPlanar(silentCh0)) + (try XCTUnwrap(faulted.flush()))
        XCTAssertEqual(faultOut.count, scene.owner.count)
        XCTAssertTrue(faultOut.allSatisfy(\.isFinite))
        XCTAssertEqual(faulted.stats().refChannel, 1)
        XCTAssertTrue(faulted.stats().channelDead[0])
    }

    func testProviderRoutesLiveMarksByTakeIDAndIgnoresLateOldCleanup() {
        let provider = OreThreeMicProvider(isEnabled: { true })
        let takeA = DictationSessionID()
        let takeB = DictationSessionID()
        let receivedA = OSAllocatedUnfairLock<[Float]>(initialState: [])
        let receivedB = OSAllocatedUnfairLock<[Float]>(initialState: [])

        provider.registerLiveMarkConsumer(for: takeA) { _, fddt in receivedA.withLock { $0 += fddt } }
        provider.registerLiveMarkConsumer(for: takeB) { _, fddt in receivedB.withLock { $0 += fddt } }

        // Late delivery and late unregister from take A must not touch take B.
        XCTAssertFalse(provider.pushLiveVoiceLockFDDT(for: takeA, firstStep: 0, fddt: [0.9, 0.9, 1, 1]))
        provider.unregisterLiveMarkConsumer(for: takeA)
        XCTAssertTrue(provider.pushLiveVoiceLockFDDT(for: takeB, firstStep: 0, fddt: [0.2, 0.2, 1, 1]))

        XCTAssertTrue(receivedA.withLock { $0.isEmpty })
        XCTAssertEqual(receivedB.withLock { $0 }, [0.2, 0.2, 1, 1])
        provider.unregisterLiveMarkConsumer(for: takeB)
    }

    func testDirectionStoreEnrollsPersists0600OutOfBackupReloadsAndClears() throws {
        let dir = try makeTempDir()
        let priorURL = dir.appending(path: ThreeMicSettings.directionPriorFileName, directoryHint: .notDirectory)
        let store = OreThreeMicDirectionStore(fileURL: priorURL)
        XCTAssertFalse(store.hasStoredPrior)
        XCTAssertNil(store.load(channels: 3))
        XCTAssertFalse(FileManager.default.fileExists(atPath: priorURL.path))

        // Synthesize a quiet solo 3-channel take (owner at fixed inter-mic delays + faint room noise)
        let quiet = synthesizeQuietOwnerScene(sampleRate: 16_000, seconds: 3.0)
        XCTAssertTrue(store.enroll(planar: quiet, sampleRate: 16_000))
        XCTAssertTrue(store.hasStoredPrior)
        XCTAssertTrue(FileManager.default.fileExists(atPath: priorURL.path))

        // Verify exact POD size (~51 KB, zero audio), mode 0600, and backup exclusion.
        let attrs = try FileManager.default.attributesOfItem(atPath: priorURL.path)
        let fileSize = try XCTUnwrap(attrs[.size] as? NSNumber).intValue
        XCTAssertEqual(fileSize, MemoryLayout<ore_mics_rtf_prior>.size)
        let mode = try XCTUnwrap(attrs[.posixPermissions] as? NSNumber).intValue & 0o777
        XCTAssertEqual(mode, 0o600)
        var checkURL = priorURL
        checkURL.removeAllCachedResourceValues()
        XCTAssertEqual(try checkURL.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)

        // Reload in a fresh store instance.
        let reloaded = OreThreeMicDirectionStore(fileURL: priorURL)
        let loaded = try XCTUnwrap(reloaded.load(channels: 3))
        XCTAssertEqual(loaded.pointer.pointee.magic, ORE_MICS_RTF_PRIOR_MAGIC)
        XCTAssertEqual(loaded.pointer.pointee.version, ORE_MICS_RTF_PRIOR_VERSION)
        XCTAssertEqual(loaded.takes, 1.0, accuracy: 1e-4)
        XCTAssertGreaterThan(loaded.pointer.pointee.confidence, 0.2)

        // Faulty take with dead channel 1 must be rejected without corrupting stored prior.
        var deadCh1 = quiet
        deadCh1[1] = [Float](repeating: 0, count: quiet[1].count)
        XCTAssertFalse(reloaded.enroll(planar: deadCh1, sampleRate: 16_000))
        XCTAssertEqual(reloaded.load(channels: 3)?.takes ?? 0, 1.0, accuracy: 1e-4)

        // Clear removes file and invalidates memory.
        try reloaded.clear()
        XCTAssertFalse(reloaded.hasStoredPrior)
        XCTAssertFalse(FileManager.default.fileExists(atPath: priorURL.path))
        XCTAssertNil(reloaded.load(channels: 3))
    }

    func testProviderAndJoinWAVUseStoredRTFPriorInOfflineLiveAndLookBack() throws {
        let dir = try makeTempDir()
        let priorURL = dir.appending(path: ThreeMicSettings.directionPriorFileName, directoryHint: .notDirectory)
        let store = OreThreeMicDirectionStore(fileURL: priorURL)

        // Enroll 2 quiet solo takes at non-zero inter-mic delays.
        for shift in [0, 1] {
            let quiet = synthesizeQuietOwnerScene(sampleRate: 16_000, seconds: 3.5, seedOffset: UInt64(shift) * 17)
            XCTAssertTrue(store.enroll(planar: quiet, sampleRate: 16_000))
        }
        XCTAssertEqual(store.load(channels: 3)?.takes ?? 0, 2.0, accuracy: 1e-4)

        // Build a noisy mixture with inverted Voice Lock marks so we can prove the stored prior
        // is actually passed into ore_mics_join_offline_ex (not prior: nil!) and rescues owner speech.
        let noisy = synthesizeThreeChannelScene(sampleRate: 16_000, seconds: 4.0)
        var invertedFDDT = noisy.fddt
        for s in stride(from: 0, to: invertedFDDT.count, by: 4) {
            let stepTime = Double(s / 4) * 0.08
            let own = (stepTime >= 0.8 && stepTime < 2.8) || (stepTime >= 3.8)
            invertedFDDT[s + 0] = own ? 0.05 : 0.90
            invertedFDDT[s + 1] = own ? 0.05 : 0.90
            invertedFDDT[s + 2] = 1.0
            invertedFDDT[s + 3] = 1.0
        }

        let noPriorProvider = OreThreeMicProvider(isEnabled: { true })
        let withPriorProvider = OreThreeMicProvider(isEnabled: { true }, directionStore: store)

        let baseSession = try XCTUnwrap(noPriorProvider.openSession(sampleRate: 16_000, channels: 3))
        let priorSession = try XCTUnwrap(withPriorProvider.openSession(sampleRate: 16_000, channels: 3))
        let outBase = try XCTUnwrap(baseSession.joinOffline(planar: noisy.planar, fddt: invertedFDDT))
        let outPrior = try XCTUnwrap(priorSession.joinOffline(planar: noisy.planar, fddt: invertedFDDT))

        let range = 12_800..<56_000
        let baseSDR = sisdrAligned(outBase, noisy.owner, range: range, centerLag: 0, radius: 32)
        let priorSDR = sisdrAligned(outPrior, noisy.owner, range: range, centerLag: 0, radius: 32)
        XCTAssertGreaterThan(priorSDR, baseSDR + 3.0, "stored RTF prior must rescue inverted marks (\(priorSDR) vs \(baseSDR) dB)")

        // Live session also receives stored prior at open (frame-0 cold-start) and in joinedAgain(first:),
        // and enrollQuietOwnerDirection() updates the store and releases raw samples.
        let liveBase = try XCTUnwrap(noPriorProvider.openLiveSession(sampleRate: 16_000, channels: 3))
        let livePrior = try XCTUnwrap(withPriorProvider.openLiveSession(sampleRate: 16_000, channels: 3))
        let outLiveBase = try XCTUnwrap(liveBase.processPlanar(noisy.planar)) + (try XCTUnwrap(liveBase.flush()))
        let outLivePrior = try XCTUnwrap(livePrior.processPlanar(noisy.planar)) + (try XCTUnwrap(livePrior.flush()))
        XCTAssertEqual(outLiveBase.count, outLivePrior.count)
        let liveMaxDiff = zip(outLiveBase, outLivePrior).map { abs($0 - $1) }.max() ?? 0
        XCTAssertGreaterThan(liveMaxDiff, 1e-4, "live session must load stored RTF prior on frame 0")

        // Feed a quiet take into a live session and verify enrollQuietOwnerDirection() increments takes.
        let quietLive = try XCTUnwrap(withPriorProvider.openLiveSession(sampleRate: 16_000, channels: 3))
        let quiet3 = synthesizeQuietOwnerScene(sampleRate: 16_000, seconds: 3.0, seedOffset: 99)
        _ = try XCTUnwrap(quietLive.processPlanar(quiet3))
        _ = try XCTUnwrap(quietLive.flush())
        XCTAssertTrue(quietLive.enrollQuietOwnerDirection())
        XCTAssertEqual(store.load(channels: 3)?.takes ?? 0, 3.0, accuracy: 1e-4)
        XCTAssertFalse(quietLive.enrollQuietOwnerDirection(), "second enroll call must be a no-op after raw is released")

        // Verify OreThreeMicJoiner.enrollRTFPrior + joinWAV(--rtf-prior) across offline, streaming, and live.
        let quietWAV = dir.appending(path: "quiet3.wav")
        let noisyWAV = dir.appending(path: "noisy3.wav")
        let cliPriorURL = dir.appending(path: "cli-prior.orr1")
        try writeThreeChannelWAV(quiet3, sampleRate: 16_000, to: quietWAV)
        try writeThreeChannelWAV(noisy.planar, sampleRate: 16_000, to: noisyWAV)
        XCTAssertTrue(try OreThreeMicJoiner.enrollRTFPrior(inputURL: quietWAV, priorURL: cliPriorURL))
        for mode in [OreThreeMicJoiner.Mode.offline, .streaming, .live] {
            let outURL = dir.appending(path: "out-\(mode.rawValue).wav")
            let res = try OreThreeMicJoiner.joinWAV(
                inputURL: noisyWAV,
                outputURL: outURL,
                mode: mode,
                outputSampleRate: 16_000,
                rtfPriorURL: cliPriorURL
            )
            XCTAssertGreaterThan(res.outputFrames, 0)
        }
    }

    func testDirectionStoreAndEnrollerRejectStaleHandoffGenerationAfterDeletion() throws {
        let dir = try makeTempDir()
        let priorURL = dir.appending(path: ThreeMicSettings.directionPriorFileName, directoryHint: .notDirectory)
        let store = OreThreeMicDirectionStore(fileURL: priorURL)
        let quiet = synthesizeQuietOwnerScene(sampleRate: 16_000, seconds: 3.0)

        // Direct store check: generation captured before deletion must fail even after reload is re-enabled.
        let beforeDelete = store.currentGeneration
        store.invalidateInMemory()
        store.allowReloadAfterDeletionCleared()
        XCTAssertFalse(store.enroll(planar: quiet, sampleRate: 16_000, expectedGeneration: beforeDelete))
        XCTAssertFalse(store.hasStoredPrior)
        XCTAssertFalse(FileManager.default.fileExists(atPath: priorURL.path))

        // Live session enroller handed off before Delete all / Forget my voice must not recreate the file.
        let provider = OreThreeMicProvider(isEnabled: { true }, directionStore: store)
        let liveSession = try XCTUnwrap(provider.openLiveSession(sampleRate: 16_000, channels: 3))
        _ = try XCTUnwrap(liveSession.processPlanar(quiet))
        _ = try XCTUnwrap(liveSession.flush())
        let liveEnroller = ThreeMicQuietDirectionEnroller(generationChecked: { generation in
            liveSession.enrollQuietOwnerDirection(expectedGeneration: generation)
        })
        let liveHandoffGeneration = store.currentGeneration
        try store.clear()
        store.allowReloadAfterDeletionCleared()
        XCTAssertFalse(liveEnroller.run(expectedGeneration: liveHandoffGeneration))
        XCTAssertFalse(store.hasStoredPrior)
        XCTAssertFalse(FileManager.default.fileExists(atPath: priorURL.path))

        // Offline session enroller handed off before deletion must also refuse to write.
        let offlineSession = try XCTUnwrap(provider.openSession(sampleRate: 16_000, channels: 3))
        let offlineEnroller = ThreeMicQuietDirectionEnroller(generationChecked: { generation in
            offlineSession.enrollQuietOwnerDirection(planar: quiet, expectedGeneration: generation)
        })
        let offlineHandoffGeneration = store.currentGeneration
        store.invalidateInMemory()
        store.allowReloadAfterDeletionCleared()
        XCTAssertFalse(offlineEnroller.run(expectedGeneration: offlineHandoffGeneration))
        XCTAssertFalse(store.hasStoredPrior)
        XCTAssertFalse(FileManager.default.fileExists(atPath: priorURL.path))

        // A take handed off after deletion captures the current generation and succeeds.
        let freshSession = try XCTUnwrap(provider.openLiveSession(sampleRate: 16_000, channels: 3))
        _ = try XCTUnwrap(freshSession.processPlanar(quiet))
        _ = try XCTUnwrap(freshSession.flush())
        let freshEnroller = ThreeMicQuietDirectionEnroller(generationChecked: { generation in
            freshSession.enrollQuietOwnerDirection(expectedGeneration: generation)
        })
        let freshGeneration = store.currentGeneration
        XCTAssertTrue(freshEnroller.run(expectedGeneration: freshGeneration))
        XCTAssertTrue(store.hasStoredPrior)
        XCTAssertTrue(FileManager.default.fileExists(atPath: priorURL.path))
    }

    private func synthesizeQuietOwnerScene(
        sampleRate: Int,
        seconds: Double,
        seedOffset: UInt64 = 0
    ) -> [[Float]] {
        let n = Int(Double(sampleRate) * seconds)
        let sr = Double(sampleRate)
        var owner = [Float](repeating: 0, count: n)
        var rng: UInt64 = 0xCAFE_BABE_0000_0001 &+ seedOffset
        func nextUniform() -> Float {
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            return Float(Double(rng >> 33) / Double(1 << 31)) - 1.0
        }
        var phase = 0.0
        var lp: Float = 0
        for i in 0..<n {
            let t = Double(i) / sr
            let on = (t >= 0.4 && t < 1.4) || (t >= 1.9 && t < 2.8)
            if on {
                let f0 = 130.0 * (1.0 + 0.10 * sin(2 * .pi * 1.5 * t))
                phase += f0 / sr
                if phase >= 1.0 { phase -= 1.0 }
                let exc: Float = (phase < 0.08 ? 1.0 : -0.087) + 0.25 * nextUniform()
                lp = 0.55 * lp + 0.45 * exc
                let env = Float(0.45 + 0.55 * (0.5 - 0.5 * cos(2 * .pi * 3.5 * t)))
                owner[i] = 0.14 * env * lp
            }
        }
        var ch0 = [Float](repeating: 0, count: n)
        var ch1 = [Float](repeating: 0, count: n)
        var ch2 = [Float](repeating: 0, count: n)
        for i in 0..<n {
            ch0[i] = owner[i] + 0.0003 * nextUniform()
            ch1[i] = owner[i] + 0.0003 * nextUniform()
            ch2[i] = owner[i] + 0.0003 * nextUniform()
        }
        return [ch0, ch1, ch2]
    }
}
