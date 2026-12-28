import AVFoundation
import DictationCore
import Foundation
import LocalASR
import Testing

@Suite("CameraCheck and ore_sync_offset CLI diagnostics")
struct CameraCheckTests {
    private static func makeScratchDirectory(name: String) throws -> URL {
        let base: URL
        if let env = ProcessInfo.processInfo.environment["OPENRAMBLE_TEST_SCRATCH"], !env.isEmpty {
            base = URL(fileURLWithPath: env, isDirectory: true)
        } else {
            base = FileManager.default.temporaryDirectory
        }
        let dir = base.appendingPathComponent("camera-check-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func writeWAV16k(samples: [Float], to url: URL) throws {
        guard let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(samples.count)) else {
            throw CocoaError(.fileWriteUnknown)
        }
        buf.frameLength = AVAudioFrameCount(samples.count)
        if let ch = buf.floatChannelData?[0] {
            for i in 0..<samples.count { ch[i] = samples[i] }
        }
        let file = try AVAudioFile(
            forWriting: url,
            settings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 16_000,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
            ]
        )
        try file.write(from: buf)
    }

    @Test("Produces one valid JSON line with zero extra text and detects repeats, fps, and jitter")
    func jsonLineRateRepeatsJitter() throws {
        // 30 fps stream with jitter and 5 repeated frames.
        let n = 60
        let pxPer = 88 * 88
        var timestamps: [Double] = []
        var crops88 = [UInt8](repeating: 0, count: n * pxPer)
        let seen = [UInt8](repeating: 1, count: n)
        var isRepeat = [Bool](repeating: false, count: n)
        var t = 0.0
        for i in 0..<n {
            timestamps.append(t)
            let dt = (i % 2 == 0) ? 0.030 : 0.036667  // mean ~33.33 ms = 30 fps, jitter ~3.33 ms
            t += dt
            let repeated = (i >= 10 && i < 15)
            isRepeat[i] = repeated
            let val = UInt8(repeated ? 120 : (80 + (i * 7) % 100))
            let start = i * pxPer
            for p in 0..<pxPer {
                crops88[start + p] = val
            }
        }
        let seq = CameraCheck.CutSequence(
            timestamps: timestamps,
            crops88: crops88,
            seen: seen,
            points: nil,
            isRepeat: isRepeat,
            mouthWidthPx: [43.2, 43.4, 43.6],
            mouthCenterX: [43.5],
            mouthCenterY: [44.0],
            tiltDeg: [0.5],
            brightnessMean: [125.0],
            brightnessStd: [42.0]
        )
        let pcm = [Float](repeating: 0, count: 16_000 * 2)
        let report = CameraCheck.analyze(
            fileLabel: "sample.mov",
            wavLabel: "sample.wav",
            sequence: seq,
            pcm16k: pcm,
            syncWeightsURL: nil
        )
        let line = try report.jsonLine()
        #expect(!line.contains("\n"))
        #expect(abs(report.fps - 30.0) < 0.2)
        #expect(report.repeats == 5)
        #expect(report.jitterMs > 2.5 && report.jitterMs < 4.5)
        #expect(report.mouthWidthPx == 43.4)
        #expect(report.mouthCenterX == 43.5)
        #expect(report.mouthCenterY == 44.0)
        #expect(report.tiltDeg == 0.5)
        #expect(report.brightnessMean == 125.0)
        #expect(report.brightnessStd == 42.0)
        #expect(report.seenShare == 1.0)
        #expect(report.offsetSure == false)

        // Confirm JSON round-trips cleanly.
        let decoded = try JSONDecoder().decode(CameraCheckReport.self, from: Data(line.utf8))
        #expect(decoded == report)
    }

    @Test("Inspects real films/*.npz and real sync/bt_sync.bin when present in workspace")
    func inspectsRealNPZWithShiftedWAV() async throws {
        // Locate workspace root films/ and sync/bt_sync.bin when run inside the job folder.
        let fm = FileManager.default
        var probe = URL(fileURLWithPath: fm.currentDirectoryPath)
        var foundRoot: URL?
        for _ in 0..<6 {
            if fm.fileExists(atPath: probe.appendingPathComponent("sync/bt_sync.bin").path),
               fm.fileExists(atPath: probe.appendingPathComponent("films/ES2013b_FEE049_0014508_0015155.npz").path) {
                foundRoot = probe
                break
            }
            let parent = probe.deletingLastPathComponent()
            if parent.path == probe.path { break }
            probe = parent
        }
        guard let root = foundRoot else {
            return
        }

        let npzURL = root.appendingPathComponent("films/ES2013b_FEE049_0014508_0015155.npz")
        let syncURL = root.appendingPathComponent("sync/bt_sync.bin")
        let seq = try CameraCheck.loadNPZ(url: npzURL)
        #expect(seq.frameCount > 100)
        #expect(seq.points != nil)

        // Synthesize mouth-driven speech shifted so camera lags audio by +120 ms (3 frames).
        let T = seq.frameCount
        let pts = seq.points!
        var meanOp = 0.0
        var seenCnt = 0
        for t in 0..<T where seq.seen[t] != 0 {
            meanOp += Double(pts[t].opening)
            seenCnt += 1
        }
        meanOp /= Double(max(1, seenCnt))
        var varOp = 0.0
        for t in 0..<T where seq.seen[t] != 0 {
            let d = Double(pts[t].opening) - meanOp
            varOp += d * d
        }
        let stdOp = sqrt(varOp / Double(max(1, seenCnt)) + 1e-6)

        // Camera at frame `t` shows mouth from audio frame `t - 3` (+120 ms camera lag).
        // Therefore audio at frame `a` matches mouth at frame `a + 3`.
        var pcm = [Float](repeating: 0, count: T * 640)
        var ph0 = 0.0, ph1 = 0.0, ph2 = 0.0
        for a in 0..<T {
            let mv = a + 3
            let env: Double
            let wd: Double
            if mv < T, seq.seen[mv] != 0 {
                let z = (Double(pts[mv].opening) - meanOp) / stdOp
                env = 0.02 + 0.88 / (1.0 + exp(-2.5 * z))
                wd = Double(pts[mv].width)
            } else {
                env = 0.02
                wd = 0.25
            }
            let f1 = 420.0 + 420.0 * env
            let f2 = 1200.0 + 700.0 * min(1.0, max(0.0, (wd - 0.25) * 3.0))
            for k in 0..<640 {
                ph0 += 2.0 * .pi * 145.0 / 16_000.0
                ph1 += 2.0 * .pi * f1 / 16_000.0
                ph2 += 2.0 * .pi * f2 / 16_000.0
                pcm[a * 640 + k] = Float(env * (0.30 * sin(ph0) + 0.45 * sin(ph1) + 0.25 * sin(ph2)))
            }
        }

        let dir = try Self.makeScratchDirectory(name: "npz")
        defer { try? fm.removeItem(at: dir) }
        let wavURL = dir.appendingPathComponent("shifted_120ms.wav")
        try Self.writeWAV16k(samples: pcm, to: wavURL)

        let report = try await CameraCheck.inspect(
            filmOrCutsURL: npzURL,
            wavURL: wavURL,
            syncWeightsURL: syncURL
        )
        #expect(report.offsetSure == true)
        #expect(report.offsetMs != nil)
        if let off = report.offsetMs {
            #expect(abs(off - 120.0) < 20.0, "Expected ~+120 ms, got \(off) ms")
        }
        #expect(report.fps == 25.0)
        #expect(report.seenShare > 0.9)
        if let raw = report.syncScoreRaw, let rep = report.syncScoreRepaired {
            #expect(rep > raw + 0.05)
        }
    }

    @Test("Real silent listening (L-prefixed) films are never falsely flagged as frozen or repeated")
    func silentListeningFilmsNeverFalselyFrozen() throws {
        let fm = FileManager.default
        var probe = URL(fileURLWithPath: fm.currentDirectoryPath)
        var foundRoot: URL?
        for _ in 0..<6 {
            if fm.fileExists(atPath: probe.appendingPathComponent("films/ES2013b_FEE049_L0052942_0053548.npz").path) {
                foundRoot = probe
                break
            }
            let parent = probe.deletingLastPathComponent()
            if parent.path == probe.path { break }
            probe = parent
        }
        guard let root = foundRoot else { return }

        let filmsDir = root.appendingPathComponent("films")
        let names = try fm.contentsOfDirectory(atPath: filmsDir.path)
            .filter { $0.contains("_L") && $0.hasSuffix(".npz") }
            .sorted()
        #expect(names.count >= 8)

        var totalSeen = 0
        var totalCleared = 0
        for name in names {
            let seq = try CameraCheck.loadNPZ(url: filmsDir.appendingPathComponent(name))
            let filtered = EyesFreshnessGuard.apply(pixels: seq.crops88, seen: seq.seen)
            totalSeen += seq.seen.reduce(0) { $0 + ($1 != 0 ? 1 : 0) }
            totalCleared += filtered.frozenSlotsCleared
            #expect(filtered.firstDetectedSlot == nil, "Real listening clip \(name) falsely flagged as frozen at slot \(String(describing: filtered.firstDetectedSlot))")
        }
        #expect(totalSeen > 900)
        #expect(totalCleared == 0, "Real listening clips must have 0 frozen/repeat clears, got \(totalCleared)/\(totalSeen)")
    }
}
