import DictationCore
import Foundation
import XCTest
@testable import LocalASR

final class LipSumsPrivacyTests: XCTestCase {
    private var root: URL!
    private var lipSumsDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let base = Self.writableTempBase()
        root = base.appending(path: "lipsums-privacy-\(UUID().uuidString)", directoryHint: .isDirectory)
        lipSumsDir = root.appending(path: "LipSums", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
        try super.tearDownWithError()
    }

    private static func writableTempBase() -> URL {
        if let env = ProcessInfo.processInfo.environment["TMPDIR"],
           !env.isEmpty,
           FileManager.default.isWritableFile(atPath: env) {
            return URL(fileURLWithPath: env, isDirectory: true)
        }
        return FileManager.default.temporaryDirectory
    }

    private func posixMode(of url: URL) throws -> Int {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let num = try XCTUnwrap(attrs[.posixPermissions] as? NSNumber)
        return num.intValue & 0o777
    }

    /// As an earlier version left it. `isExcludedFromBackup = false` doesn't do here: macOS
    /// carries it out a moment later, and takes the mark off again that Ramble has just set.
    private func letIntoBackup(_ url: URL) {
        XCTAssertEqual(removexattr(url.path, "com.apple.metadata:com_apple_backup_excludeItem", 0), 0)
    }

    private func isExcludedFromBackup(_ url: URL) throws -> Bool {
        var copy = url
        copy.removeAllCachedResourceValues()
        return try copy.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true
    }

    func testOreLipLearnerCreates0700DirAnd0600BackupExcludedSumFiles() throws {
        let D = 8
        let K = 4
        let formData = try XCTUnwrap(OreLipLearner.packForm(
            dimension: D,
            targetDimension: K,
            taps: [.init(layer: 0, srcDim: K, outDim: K)],
            minSteps: 10,
            holdoutEvery: 5,
            minValSteps: 1,
            mean: [Float](repeating: 0, count: D),
            w0: [Float](repeating: 0, count: K * D),
            b0: [Float](repeating: 0, count: K)
        ))
        let learner = try XCTUnwrap(OreLipLearner(formData: formData, shippedEyesPath: nil, storageDirectory: lipSumsDir))
        // Directory is not created until the first lesson writes.
        XCTAssertFalse(FileManager.default.fileExists(atPath: lipSumsDir.path))

        let steps = 12
        let input = LearnLipsLessonInput(
            sessionID: DictationSessionID(),
            engineRun: 1,
            cameraKey: "cam-1",
            mode: .normal,
            halfInputs: [Float](repeating: 0.2, count: steps * D),
            halfInputDimension: D,
            stepCount: steps,
            seenMask: nil,
            encoderTaps: [EncoderTapFrames(frames: [Float](repeating: 0.1, count: steps * K), frameCount: steps, dim: K)],
            dateDays: 20_000
        )
        let outcome = learner.runLesson(input) { false }
        guard case .learned = outcome else {
            return XCTFail("Expected .learned, got \(outcome)")
        }

        let sumURL = learner.storeFileURL(cameraKey: "cam-1", mode: .normal)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sumURL.path))
        XCTAssertEqual(try posixMode(of: lipSumsDir), 0o700)
        XCTAssertTrue(try isExcludedFromBackup(lipSumsDir))
        XCTAssertEqual(try posixMode(of: sumURL), 0o600)
        XCTAssertTrue(try isExcludedFromBackup(sumURL))
    }

    func testExistingLipSumsAndCameraOffsetFileAreHardenedOnInit() throws {
        try FileManager.default.createDirectory(at: lipSumsDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: lipSumsDir.path)
        let orsoURL = lipSumsDir.appending(path: OreCameraOffsetTracker.storeFilename, directoryHint: .notDirectory)
        try Data("stub".utf8).write(to: orsoURL)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o644)], ofItemAtPath: orsoURL.path)

        _ = OreCameraOffsetTracker(syncWeightsPath: nil, storageDirectory: lipSumsDir)

        XCTAssertEqual(try posixMode(of: lipSumsDir), 0o700)
        XCTAssertTrue(try isExcludedFromBackup(lipSumsDir))
        XCTAssertEqual(try posixMode(of: orsoURL), 0o600)
        XCTAssertTrue(try isExcludedFromBackup(orsoURL))
    }

    func testCameraOffsetsExpireAfter90DaysAndKeepFreshFile() throws {
        try LocalFile.ensurePrivateDirectory(at: lipSumsDir)
        let orsoURL = lipSumsDir.appending(path: OreCameraOffsetTracker.storeFilename, directoryHint: .notDirectory)
        try Data("stub".utf8).write(to: orsoURL)

        let base = Date(timeIntervalSince1970: 1_750_000_000)
        try FileManager.default.setAttributes([.modificationDate: base], ofItemAtPath: orsoURL.path)

        // 89 days unused -> kept.
        let day89 = base.addingTimeInterval(89 * 86_400)
        XCTAssertFalse(OreCameraOffsetTracker.pruneIfExpired(in: lipSumsDir, now: day89))
        XCTAssertTrue(FileManager.default.fileExists(atPath: orsoURL.path))

        // 90 days unused -> removed along with empty LipSums/ folder on tracker init.
        let day90 = base.addingTimeInterval(90 * 86_400)
        _ = OreCameraOffsetTracker(syncWeightsPath: nil, storageDirectory: lipSumsDir, now: { day90 })
        XCTAssertFalse(FileManager.default.fileExists(atPath: orsoURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: lipSumsDir.path))
    }

    func testCameraOffsetsOnlyInLipSumsCountsAsStoredFileAndForgetsCleanly() throws {
        let D = 8
        let K = 4
        let formData = try XCTUnwrap(OreLipLearner.packForm(
            dimension: D,
            targetDimension: K,
            taps: [.init(layer: 0, srcDim: K, outDim: K)],
            mean: [Float](repeating: 0, count: D),
            w0: [Float](repeating: 0, count: K * D),
            b0: [Float](repeating: 0, count: K)
        ))
        try LocalFile.ensurePrivateDirectory(at: lipSumsDir)
        let orsoURL = lipSumsDir.appending(path: OreCameraOffsetTracker.storeFilename, directoryHint: .notDirectory)
        try Data("ORSO01-stub".utf8).write(to: orsoURL)

        XCTAssertTrue(OreLipLearner.hasAnyStoredFile(in: lipSumsDir))
        let learner = try XCTUnwrap(OreLipLearner(formData: formData, shippedEyesPath: nil, storageDirectory: lipSumsDir))
        XCTAssertTrue(learner.summary(forCameraKey: nil).hasAnyStoredSums)
        XCTAssertTrue(learner.summary(forCameraKey: "cam-1").hasAnyStoredSums)

        let tracker = OreCameraOffsetTracker(syncWeightsPath: nil, storageDirectory: lipSumsDir)
        try tracker.forgetAll()
        XCTAssertFalse(FileManager.default.fileExists(atPath: orsoURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: lipSumsDir.path))
        XCTAssertFalse(OreLipLearner.hasAnyStoredFile(in: lipSumsDir))
        XCTAssertFalse(learner.summary(forCameraKey: nil).hasAnyStoredSums)
    }

    func testCameraOffsetsNeverPersistWhenCameraRowIsOff() throws {
        let tracker = OreCameraOffsetTracker(syncWeightsPath: nil, storageDirectory: lipSumsDir)
        let capture = EyesLearningCapture(
            cameraUID: "cam-1",
            halfInputs: [],
            halfInputDimension: 0,
            totalSteps: 0,
            baseStep: 0,
            audioStepShift: 0,
            stepSeenMask: [],
            audioStartTime: 0,
            syncFrames: [.init(timestampSeconds: 0.04, seen: true, mouth18x14: [UInt8](repeating: 100, count: 252), opening: 0.5, width: 0.5)]
        )
        let obs = tracker.observeAndPersist(
            samples: [Float](repeating: 0.1, count: 1600),
            sampleRate: 16_000,
            capture: capture,
            microphoneUID: "mic-1",
            allowPersist: { false }
        )
        XCTAssertNil(obs)
        XCTAssertFalse(FileManager.default.fileExists(atPath: lipSumsDir.path))
    }

    func testPersonalEyesAndCompiledE1CacheAre0600BackupExcludedAndTightenedOnOpen() throws {
        let K = 16
        let D = 2 * K
        let shippedURL = root.appending(path: "mouth.eyes", directoryHint: .notDirectory)
        try Self.writeSyntheticEyesFile(at: shippedURL, dOut: K)
        let shippedPath = try XCTUnwrap(LipReadingPolicy.LocalModelPath(shippedURL.path))

        let mean = [Float](repeating: 0.0, count: D)
        let formData = try XCTUnwrap(OreLipLearner.packForm(
            dimension: D,
            targetDimension: K,
            taps: [.init(layer: -1, srcDim: K, outDim: K)],
            useFloat16: false,
            lambda: 2.0,
            minSteps: 10,
            maxAgeDays: 30,
            judgeMargin: 0.01,
            halfLifeSeconds: 24.0,
            stepMs: 80.0,
            holdoutEvery: 5,
            mean: mean
        ))

        let learner = try XCTUnwrap(
            OreLipLearner(formData: formData, shippedEyesPath: shippedPath, storageDirectory: lipSumsDir)
        )
        let today = LearnLipsPolicy.utcCalendarDay()
        for take in 1...10 {
            let steps = 25
            var h = [Float](repeating: 0, count: steps * D)
            var z = [Float](repeating: 0, count: steps * K)
            for t in 0..<steps {
                for d in 0..<D {
                    h[t * D + d] = sin(Float(take * 31 + t * 7 + d) * 0.23)
                }
                for k in 0..<K {
                    z[t * K + k] = 0.4 * h[t * D + k] - 0.25 * h[t * D + K + k] + 0.1
                }
            }
            let input = LearnLipsLessonInput(
                sessionID: DictationSessionID(),
                engineRun: UInt64(take),
                cameraKey: "cam-privacy",
                mode: .normal,
                halfInputs: h,
                halfInputDimension: D,
                stepCount: steps,
                seenMask: [UInt8](repeating: 1, count: steps),
                encoderTaps: [EncoderTapFrames(frames: z, frameCount: steps, dim: K)],
                dateDays: today
            )
            let outcome = learner.runLesson(input) { false }
            if case .learned = outcome {} else {
                return XCTFail("Expected .learned, got \(outcome)")
            }
        }

        let personalPath = try XCTUnwrap(learner.personalEyesModelPath(cameraKey: "cam-privacy", mode: .normal))
        let personalURL = URL(fileURLWithPath: personalPath.path)
        let e1URL = URL(fileURLWithPath: personalPath.path + ".e1")
        XCTAssertEqual(try posixMode(of: personalURL), 0o600)
        XCTAssertTrue(try isExcludedFromBackup(personalURL))
        XCTAssertFalse(FileManager.default.fileExists(atPath: e1URL.path))

        // Opening personal .eyes builds .e1 with mode 0600 from the start and excludes it from backups.
        _ = try OreAdapter.openEyesEngine(at: personalPath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: e1URL.path))
        XCTAssertEqual(try posixMode(of: e1URL), 0o600)
        XCTAssertTrue(try isExcludedFromBackup(e1URL))

        // Existing legacy personal .eyes and .e1 with 0644 and backup enabled get tightened on next open.
        for file in [personalURL, e1URL] {
            try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o644)], ofItemAtPath: file.path)
            letIntoBackup(file)
        }
        XCTAssertEqual(try posixMode(of: personalURL), 0o644)
        XCTAssertEqual(try posixMode(of: e1URL), 0o644)

        _ = try OreAdapter.openEyesEngine(at: personalPath)
        XCTAssertEqual(try posixMode(of: personalURL), 0o600)
        XCTAssertTrue(try isExcludedFromBackup(personalURL))
        XCTAssertEqual(try posixMode(of: e1URL), 0o600)
        XCTAssertTrue(try isExcludedFromBackup(e1URL))

        // Externally placed own-*.eyes inside LipSums/ and its .e1 cache are hardened too.
        let digest = try XCTUnwrap(
            try? ModelVerifier().sha256(of: URL(filePath: shippedURL.path), path: OreAdapter.eyesModelFilename)
        )
        let ownURL = lipSumsDir.appending(path: "own-\(digest.prefix(12)).eyes", directoryHint: .notDirectory)
        try FileManager.default.copyItem(at: shippedURL, to: ownURL)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o644)], ofItemAtPath: ownURL.path)

        let ownPath = try XCTUnwrap(OwnEyes.file(in: lipSumsDir, madeFrom: shippedPath, isMacsOwnCamera: { true }))
        XCTAssertEqual(try posixMode(of: ownURL), 0o600)
        XCTAssertTrue(try isExcludedFromBackup(ownURL))
        _ = try OreAdapter.openEyesEngine(at: ownPath)
        let ownE1URL = URL(fileURLWithPath: ownURL.path + ".e1")
        XCTAssertTrue(FileManager.default.fileExists(atPath: ownE1URL.path))
        XCTAssertEqual(try posixMode(of: ownE1URL), 0o600)
        XCTAssertTrue(try isExcludedFromBackup(ownE1URL))
    }

    private static func writeSyntheticEyesFile(at url: URL, dOut: Int) throws {
        let C = [16, 16, 32]
        let N = [1, 1, 1]
        let K = [3, 3, 3]
        let TB = 1
        struct TensorMeta {
            let name: String
            let shape: [Int]
            let offset: Int
            let numel: Int
        }
        var tensors: [TensorMeta] = []
        var curOff = 0
        func add(_ name: String, _ shape: [Int]) {
            let numel = shape.reduce(1, *)
            tensors.append(TensorMeta(name: name, shape: shape, offset: curOff, numel: numel))
            curOff += (numel * 4 + 63) & ~63
        }
        add("stem.w", [C[0], 80]); add("stem.b", [C[0]])
        add("down1.w", [C[1], 4 * C[0]]); add("down1.b", [C[1]])
        add("down2.w", [C[2], 9 * C[1]]); add("down2.b", [C[2]])
        for g in 0..<3 {
            for bi in 0..<N[g] {
                add("s\(g).\(bi).dw.w", [K[g], K[g], C[g]]); add("s\(g).\(bi).dw.b", [C[g]])
                add("s\(g).\(bi).up.w", [3 * C[g], C[g]]); add("s\(g).\(bi).up.b", [3 * C[g]])
                add("s\(g).\(bi).dn.w", [C[g], 3 * C[g]]); add("s\(g).\(bi).dn.b", [C[g]])
            }
        }
        add("look.w", [5, 5, C[2]]); add("look.b", [C[2]])
        add("proj.w", [dOut, C[2]]); add("proj.b", [dOut])
        add("half.w", [dOut, 2 * dOut]); add("half.b", [dOut])
        for bi in 0..<TB {
            add("t.\(bi).dw.w", [9, dOut]); add("t.\(bi).dw.b", [dOut])
            add("t.\(bi).up.w", [3 * dOut, dOut]); add("t.\(bi).up.b", [3 * dOut])
            add("t.\(bi).dn.w", [dOut, 3 * dOut]); add("t.\(bi).dn.b", [dOut])
        }
        let tJSON = tensors.map { t in
            let s = t.shape.map(String.init).joined(separator: ",")
            return "{\"n\":\"\(t.name)\",\"s\":[\(s)],\"o\":\(t.offset)}"
        }.joined(separator: ",")
        let json = "{\"C\":[16,16,32],\"N\":[1,1,1],\"K\":[3,3,3],\"D\":\(dOut),\"TB\":\(TB),\"t\":[\(tJSON)]}"
        let jsonBytes = Data(json.utf8)
        let blobBase = ((12 + jsonBytes.count + 63) / 64) * 64
        var data = Data(count: blobBase + curOff)
        data.replaceSubrange(0..<8, with: Data("EYES0001".utf8))
        var jlen = UInt32(jsonBytes.count).littleEndian
        withUnsafeBytes(of: &jlen) { data.replaceSubrange(8..<12, with: $0) }
        data.replaceSubrange(12..<(12 + jsonBytes.count), with: jsonBytes)
        var seed: UInt64 = 0xfeed0002
        data.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            for t in tensors {
                let dst = base.advanced(by: blobBase + t.offset).assumingMemoryBound(to: Float.self)
                for i in 0..<t.numel {
                    seed = seed &* 6364136223846793005 &+ 1442695040888963407
                    let u = Float((seed >> 33) & 0x7fffffff) / Float(0x7fffffff)
                    dst[i] = (u - 0.5) * 0.1
                }
            }
        }
        try data.write(to: url)
    }
}
