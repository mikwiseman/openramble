import DictationCore
import Foundation
import LocalASR
import Testing

@Suite("OreCameraOffsetTracker running per-(camera, mic) calibration")
struct OreCameraOffsetTrackerTests {
    private static func makeScratchDirectory() throws -> URL {
        let base: URL
        if let env = ProcessInfo.processInfo.environment["OPENRAMBLE_TEST_SCRATCH"], !env.isEmpty {
            base = URL(fileURLWithPath: env, isDirectory: true)
        } else {
            base = FileManager.default.temporaryDirectory
        }
        let dir = base.appendingPathComponent("offset-tracker-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Learns +120 ms offset across 5 takes with <=40 ms step per take, persists ORSO01, and forgets cleanly")
    func convergesPersistsAndForgets() throws {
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
        guard let root = foundRoot else { return }

        let syncPath = try #require(LipReadingPolicy.LocalModelPath(root.appendingPathComponent("sync/bt_sync.bin").path))
        let seq = try CameraCheck.loadNPZ(url: root.appendingPathComponent("films/ES2013b_FEE049_0014508_0015155.npz"))
        let pts = try #require(seq.points)
        let T = seq.frameCount

        // Synthesize audio where camera lags by +120 ms (3 frames): audio[a] matches mouth[a + 3].
        var meanOp = 0.0
        var seenCnt = 0
        for t in 0..<T where seq.seen[t] != 0 { meanOp += Double(pts[t].opening); seenCnt += 1 }
        meanOp /= Double(max(1, seenCnt))
        var varOp = 0.0
        for t in 0..<T where seq.seen[t] != 0 { let d = Double(pts[t].opening) - meanOp; varOp += d * d }
        let stdOp = sqrt(varOp / Double(max(1, seenCnt)) + 1e-6)

        var pcm = [Float](repeating: 0, count: T * 640)
        var ph0 = 0.0, ph1 = 0.0, ph2 = 0.0
        for a in 0..<T {
            let mv = a + 3
            let env = (mv < T && seq.seen[mv] != 0)
                ? (0.02 + 0.88 / (1.0 + exp(-2.5 * ((Double(pts[mv].opening) - meanOp) / stdOp))))
                : 0.02
            let f1 = 420.0 + 420.0 * env
            for k in 0..<640 {
                ph0 += 2.0 * .pi * 145.0 / 16_000.0
                ph1 += 2.0 * .pi * f1 / 16_000.0
                ph2 += 2.0 * .pi * 1500.0 / 16_000.0
                pcm[a * 640 + k] = Float(env * (0.30 * sin(ph0) + 0.45 * sin(ph1) + 0.25 * sin(ph2)))
            }
        }

        // Build EyesLearningCapture with raw camera timestamps at 25 fps (88->18x14 downsampled).
        var syncFrames: [EyesLearningCapture.SyncFrame] = []
        syncFrames.reserveCapacity(T)
        for t in 0..<T {
            if seq.seen[t] != 0 {
                var m18 = [UInt8](repeating: 0, count: 18 * 14)
                let base = t * 88 * 88
                for oy in 0..<14 {
                    for ox in 0..<18 {
                        var sum = 0
                        for dy in 0..<4 {
                            let row = base + (20 + oy * 4 + dy) * 88 + (8 + ox * 4)
                            sum += Int(seq.crops88[row]) + Int(seq.crops88[row + 1]) + Int(seq.crops88[row + 2]) + Int(seq.crops88[row + 3])
                        }
                        m18[oy * 18 + ox] = UInt8((sum + 8) >> 4)
                    }
                }
                syncFrames.append(.init(timestampSeconds: 10.0 + Double(t) * 0.04, seen: true, mouth18x14: m18, opening: pts[t].opening, width: pts[t].width))
            } else {
                syncFrames.append(.init(timestampSeconds: 10.0 + Double(t) * 0.04, seen: false, mouth18x14: [], opening: 0, width: 0))
            }
        }
        let capture = EyesLearningCapture(
            cameraUID: "MacBook-Cam-Private",
            halfInputs: [],
            halfInputDimension: 0,
            totalSteps: 0,
            baseStep: 0,
            audioStepShift: 0,
            stepSeenMask: [],
            audioStartTime: 10.0,
            syncFrames: syncFrames
        )

        let dir = try Self.makeScratchDirectory()
        defer { try? fm.removeItem(at: dir) }

        let tracker = OreCameraOffsetTracker(syncWeightsPath: syncPath, storageDirectory: dir)
        #expect(tracker.isAvailable)
        #expect(tracker.snapshot(cameraUID: "MacBook-Cam-Private", microphoneUID: "BuiltIn-Mic-Private").isActive == false)

        // Takes 1..2: below minTakes (3), stays inactive.
        for _ in 1...2 {
            let obs = try #require(tracker.observeAndPersist(samples: pcm, sampleRate: 16_000, capture: capture, microphoneUID: "BuiltIn-Mic-Private"))
            #expect(obs.isSure)
            #expect(obs.updatedSnapshot.isActive == false)
        }

        // Take 3: activates and steps at most 40 ms (0 -> 40 ms).
        let obs3 = try #require(tracker.observeAndPersist(samples: pcm, sampleRate: 16_000, capture: capture, microphoneUID: "BuiltIn-Mic-Private"))
        #expect(obs3.updatedSnapshot.isActive == true)
        #expect(abs(obs3.updatedSnapshot.appliedShiftMs - 40.0) < 0.5)

        // Take 4: steps at most 40 ms (40 -> 80 ms); Take 5: converges to ~120 ms!
        let obs4 = try #require(tracker.observeAndPersist(samples: pcm, sampleRate: 16_000, capture: capture, microphoneUID: "BuiltIn-Mic-Private"))
        #expect(abs(obs4.updatedSnapshot.appliedShiftMs - 80.0) < 0.5)
        let obs5 = try #require(tracker.observeAndPersist(samples: pcm, sampleRate: 16_000, capture: capture, microphoneUID: "BuiltIn-Mic-Private"))
        #expect(abs(obs5.updatedSnapshot.appliedShiftMs - 120.0) < 20.0)
        #expect(obs5.updatedSnapshot.cameraClockOffsetSeconds < -0.100)

        // Reload from disk in a fresh tracker and verify persistence + privacy (no raw UIDs in file).
        let reloaded = OreCameraOffsetTracker(syncWeightsPath: syncPath, storageDirectory: dir)
        let snap = reloaded.snapshot(cameraUID: "MacBook-Cam-Private", microphoneUID: "BuiltIn-Mic-Private")
        #expect(snap == obs5.updatedSnapshot)

        let fh = try FileHandle(forReadingFrom: URL(fileURLWithPath: tracker.storePath))
        let bytes = try fh.readToEnd() ?? Data()
        try fh.close()
        #expect(bytes.count == 16 + 72 + 4)
        #expect(String(decoding: bytes, as: UTF8.self).contains("MacBook-Cam") == false)
        #expect(String(decoding: bytes, as: UTF8.self).contains("BuiltIn-Mic") == false)

        // Forget deletes file and clears state.
        try reloaded.forgetAll()
        #expect(reloaded.snapshot(cameraUID: "MacBook-Cam-Private", microphoneUID: "BuiltIn-Mic-Private").isActive == false)
        #expect(fm.fileExists(atPath: tracker.storePath) == false)
    }
}
