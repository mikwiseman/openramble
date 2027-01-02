import XCTest
import DictationCore

final class DictationLogFileTests: XCTestCase {
    private var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    func testEnabledByDefaultAndWritesSurviveReopening() throws {
        XCTAssertTrue(SettingsDefaults.detailedLogging)
        let log = DictationLogFile(directory: root, enabled: true)
        log.record(.dictationListening)
        let saved = log.snapshot()
        XCTAssertFalse(saved.incomplete)
        XCTAssertTrue(String(decoding: saved.data, as: UTF8.self).contains("dictationListening"))
        let reopened = DictationLogFile(directory: root, enabled: true)
        XCTAssertEqual(reopened.snapshot().data, saved.data)
    }

    func testOptOutCreatesNothingAndClearsEarlierEvents() throws {
        let log = DictationLogFile(directory: root, enabled: false)
        log.record(.appLaunched)
        XCTAssertTrue(log.snapshot().data.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
        log.isEnabled = true
        log.record(.appLaunched)
        XCTAssertFalse(log.snapshot().data.isEmpty)
        log.isEnabled = false
        log.record(.dictationListening)
        XCTAssertTrue(log.snapshot().data.isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    func testSevenDayAndTotalByteLimitsKeepNewestCompleteEntries() throws {
        let now = Date()
        let log = DictationLogFile(directory: root, enabled: true, maxBytes: 1000)
        log.record(.engineFailed, at: now.addingTimeInterval(-8 * 86400))
        for i in 0..<100 { log.record(.dictationListening, milliseconds: i, at: now) }
        log.record(.appTerminationReady, at: now)
        let saved = log.snapshot(at: now)
        XCTAssertLessThanOrEqual(saved.data.count, 1000)
        XCTAssertFalse(String(decoding: saved.data, as: UTF8.self).contains("engineFailed"))
        XCTAssertTrue(String(decoding: saved.data, as: UTF8.self).contains("appTerminationReady"))
        let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.fileSizeKey])
        let bytes = try files.reduce(0) { try $0 + ($1.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) }
        XCTAssertLessThanOrEqual(bytes, 1000)
        XCTAssertFalse(saved.incomplete)
    }

    func testExportReencodesKnownFieldsAndSkipsInterruptedWrites() throws {
        let log = DictationLogFile(directory: root, enabled: true)
        log.record(.dictationListening)
        _ = log.snapshot()
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).first)
        var text = try String(contentsOf: file, encoding: .utf8)
        text = text.replacingOccurrences(of: "\"event\":", with: "\"private\":\"PRIVATE_CANARY\",\"event\":")
        text += "{\"partial\":\"PRIVATE_CANARY"
        try Data(text.utf8).write(to: file)
        let saved = log.snapshot()
        XCTAssertTrue(saved.incomplete)
        XCTAssertFalse(String(decoding: saved.data, as: UTF8.self).contains("PRIVATE_CANARY"))
        XCTAssertTrue(String(decoding: saved.data, as: UTF8.self).contains("dictationListening"))
    }

    func testConcurrentWritersProduceCompleteEntries() async throws {
        let log = DictationLogFile(directory: root, enabled: true)
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<100 { group.addTask { log.record(.dictationCompleted, milliseconds: i) } }
        }
        let saved = log.snapshot()
        XCTAssertEqual(saved.data.split(separator: 10).count, 100)
        XCTAssertFalse(saved.incomplete)
    }

    func testRecognitionFailureKeepsNativeCodeWithoutErrorText() throws {
        let log = DictationLogFile(directory: root, enabled: true)
        log.recordRecognitionFailure(ASREngineError.inferenceFailed("PRIVATE_CANARY /Users/someone/take.wav", code: -7))
        log.recordRecognitionFailure(ASREngineError.unsupportedAudioFormat("PRIVATE_CANARY"))
        let saved = log.snapshot()
        let text = String(decoding: saved.data, as: UTF8.self)
        XCTAssertTrue(text.contains("recognitionEngineFailed"))
        XCTAssertTrue(text.contains("\"errorCode\":-7"))
        XCTAssertTrue(text.contains("recognitionAudioInvalid"))
        XCTAssertFalse(text.contains("PRIVATE_CANARY"))
        XCTAssertFalse(text.contains("/Users/"))
    }

    func testRecognitionTimingsSurviveExportAlongsideOlderEntries() throws {
        let log = DictationLogFile(directory: root, enabled: true)
        log.record(.appLaunched)
        log.record(.dictationCompleted, milliseconds: 52000,
            recognition: .init(audioMilliseconds: 480000, engineMilliseconds: 51900,
                               decodingMilliseconds: 50, streamedSegments: 23, fileBacked: true))
        let saved = log.snapshot()
        let text = String(decoding: saved.data, as: UTF8.self)
        XCTAssertFalse(saved.incomplete)
        XCTAssertEqual(saved.data.split(separator: 10).count, 2)
        XCTAssertTrue(text.contains("\"streamedSegments\":23"))
        XCTAssertTrue(text.contains("\"engineMilliseconds\":51900"))
        XCTAssertTrue(text.contains("\"fileBacked\":true"))
        XCTAssertNil(DictationLogFile.milliseconds(.infinity))
        XCTAssertNil(DictationLogFile.milliseconds(.nan))
    }

    func testFailureReasonIsACaseNameThatSurvivesExport() throws {
        let log = DictationLogFile(directory: root, enabled: true)
        log.record(.dictationFailed, failureReason: .microphoneRevoked)
        log.record(.dictationFailed)
        let saved = log.snapshot()
        let lines = saved.data.split(separator: 10).map { String(decoding: $0, as: UTF8.self) }
        XCTAssertFalse(saved.incomplete)
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[0].contains("\"failureReason\":\"microphoneRevoked\""))
        XCTAssertFalse(lines[1].contains("failureReason"), "an older line without one still exports")

        // A value outside the allowlist cannot be smuggled in through the file.
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).first)
        let tampered = try String(contentsOf: file, encoding: .utf8)
            .replacingOccurrences(of: "microphoneRevoked", with: "PRIVATE_CANARY")
        try Data(tampered.utf8).write(to: file)
        let reread = log.snapshot()
        XCTAssertTrue(reread.incomplete)
        XCTAssertFalse(String(decoding: reread.data, as: UTF8.self).contains("PRIVATE_CANARY"))
    }

    func testFailureStageAndRecoveredStreamErrorStayPrivateAndSurviveExport() throws {
        let log = DictationLogFile(directory: root, enabled: true)
        log.record(.dictationStageFailed, milliseconds: 10001, stage: .captureFreeze, timedOut: true)
        log.recordFallback(.segmentFailed,
            error: ASREngineError.inferenceFailed("PRIVATE_CANARY /Users/private/take.wav", code: -7))
        let saved = log.snapshot()
        let text = String(decoding: saved.data, as: UTF8.self)
        XCTAssertFalse(saved.incomplete)
        XCTAssertTrue(text.contains("\"stage\":\"captureFreeze\""))
        XCTAssertTrue(text.contains("\"timedOut\":true"))
        XCTAssertTrue(text.contains("\"fallbackReason\":\"segmentFailed\""))
        XCTAssertTrue(text.contains("\"errorCode\":-7"))
        XCTAssertFalse(text.contains("PRIVATE_CANARY"))
        XCTAssertFalse(text.contains("/Users/"))
    }

    /// A take that paged the engine back in from swap, in numbers only: the
    /// full engine time with the piece recognized during speech, the bytes the
    /// process read from disk, and how long the engine had rested.
    func testCompletedDictationRecordsFullEngineTimeDiskReadsAndIdle() throws {
        let report = DictationSpeedReport(
            toRecognizedText: .milliseconds(3666),
            phases: DictationPhaseBreakdown(
                captureFreeze: .milliseconds(10),
                enginePreparation: nil,
                recognition: .milliseconds(3600),
                engineProcessing: .milliseconds(360),
                engineProcessingTotal: .milliseconds(3620),
                engineMel: .milliseconds(4),
                engineEncode: .milliseconds(280),
                engineDecode: .milliseconds(76),
                lostAudio: .milliseconds(21),
                audioDuration: .seconds(22),
                streamedSegments: 1
            )
        )
        let paged = try XCTUnwrap(DictationLogFile.Recognition(
            report: report, paging: TakePaging(diskReadBytes: 365_000_000, engineIdle: .seconds(266))
        ))
        let log = DictationLogFile(directory: root, enabled: true)
        log.record(.dictationCompleted, milliseconds: 3666, recognition: paged)
        log.record(.dictationCompleted, milliseconds: 3666,
                   recognition: try XCTUnwrap(DictationLogFile.Recognition(report: report)))
        let lines = log.snapshot().data.split(separator: 10).map { String(decoding: $0, as: UTF8.self) }
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[0].contains("\"engineMilliseconds\":360"), lines[0])
        XCTAssertTrue(lines[0].contains("\"engineTotalMilliseconds\":3620"), lines[0])
        XCTAssertTrue(lines[0].contains("\"melMilliseconds\":4"), lines[0])
        XCTAssertTrue(lines[0].contains("\"encodeMilliseconds\":280"), lines[0])
        XCTAssertTrue(lines[0].contains("\"decodeMilliseconds\":76"), lines[0])
        XCTAssertTrue(lines[0].contains("\"diskReadBytes\":365000000"), lines[0])
        XCTAssertTrue(lines[0].contains("\"engineIdleSeconds\":266"), lines[0])
        XCTAssertTrue(lines[0].contains("\"lostAudioMilliseconds\":21"), lines[0])
        XCTAssertFalse(lines[1].contains("diskReadBytes"), lines[1])
        XCTAssertFalse(lines[1].contains("engineIdleSeconds"), lines[1])
    }

    /// How long the microphone took to deliver its first frame, and how long
    /// key-up took to reach the ⌘V, are numbers every take already measured
    /// and the journal threw away. Numbers only: nothing of the take itself.
    func testCompletedDictationRecordsMicrophoneStartupAndPaste() throws {
        let phases = DictationPhaseBreakdown(
            captureFreeze: .milliseconds(12),
            enginePreparation: .milliseconds(3),
            recognition: .milliseconds(150),
            engineProcessing: .milliseconds(140),
            audioDuration: .seconds(4)
        )
        let measured = try XCTUnwrap(DictationLogFile.Recognition(report: DictationSpeedReport(
            toRecognizedText: .milliseconds(170),
            toPasteDispatched: .milliseconds(190),
            toFirstRead: .milliseconds(214),
            microphoneStartup: .milliseconds(212),
            phases: phases
        )))
        let unmeasured = try XCTUnwrap(DictationLogFile.Recognition(report: DictationSpeedReport(
            toRecognizedText: .milliseconds(170),
            phases: phases
        )))
        XCTAssertNil(
            DictationLogFile.Recognition(report: DictationSpeedReport(toRecognizedText: .milliseconds(170))),
            "a report without its breakdown records no recognition, as before"
        )

        let log = DictationLogFile(directory: root, enabled: true)
        log.record(.dictationCompleted, milliseconds: 170, recognition: measured)
        log.record(.dictationCompleted, milliseconds: 170, recognition: unmeasured)
        let saved = log.snapshot()
        XCTAssertFalse(saved.incomplete)
        let lines = saved.data.split(separator: 10).map { String(decoding: $0, as: UTF8.self) }
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[0].contains("\"microphoneStartupMilliseconds\":212"), lines[0])
        XCTAssertTrue(lines[0].contains("\"pasteMilliseconds\":190"), lines[0])
        // How long the target took to read the paste: the number that says
        // whether the clipboard comes back too soon for a slow application.
        XCTAssertTrue(lines[0].contains("\"readMilliseconds\":214"), lines[0])
        XCTAssertFalse(lines[1].contains("readMilliseconds"), lines[1])
        XCTAssertTrue(lines[0].contains("\"preparationMilliseconds\":3"), lines[0])
        XCTAssertFalse(lines[1].contains("microphoneStartupMilliseconds"), lines[1])
        XCTAssertFalse(lines[1].contains("pasteMilliseconds"), lines[1])
    }

    /// Which kind of microphone a take used, and the rate that device
    /// delivered: what says whether a slow start was a Bluetooth headset. One
    /// of four case names and a number. A device's name is often a person's
    /// ("Anna's AirPods"), so there is no field a name could be written to,
    /// and one put into the file by hand does not survive the export.
    func testCompletedDictationRecordsTheMicrophonesKindAndRateAndNeverAName() throws {
        let phases = DictationPhaseBreakdown(
            captureFreeze: .milliseconds(12),
            enginePreparation: nil,
            recognition: .milliseconds(150),
            engineProcessing: .milliseconds(140),
            audioDuration: .seconds(4)
        )
        let headset = try XCTUnwrap(DictationLogFile.Recognition(report: DictationSpeedReport(
            toRecognizedText: .milliseconds(170),
            microphoneStartup: .milliseconds(940),
            microphone: TakeMicrophone(kind: .bluetooth, sampleRate: 24_000),
            phases: phases
        )))
        let unknown = try XCTUnwrap(DictationLogFile.Recognition(report: DictationSpeedReport(
            toRecognizedText: .milliseconds(170),
            phases: phases
        )))

        let log = DictationLogFile(directory: root, enabled: true)
        log.record(.dictationCompleted, milliseconds: 170, recognition: headset)
        log.record(.dictationCompleted, milliseconds: 170, recognition: unknown)
        let saved = log.snapshot()
        XCTAssertFalse(saved.incomplete)
        let lines = saved.data.split(separator: 10).map { String(decoding: $0, as: UTF8.self) }
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[0].contains("\"microphoneKind\":\"bluetooth\""), lines[0])
        XCTAssertTrue(lines[0].contains("\"microphoneSampleRate\":24000"), lines[0])
        XCTAssertFalse(lines[1].contains("microphoneKind"), "a capture that cannot tell records no kind")
        XCTAssertFalse(lines[1].contains("microphoneSampleRate"), lines[1])

        // The four kinds are all a line can say about the device.
        for kind in [MicrophoneKind.builtIn, .bluetooth, .usb, .other] {
            XCTAssertNotNil(try? JSONDecoder().decode(MicrophoneKind.self, from: Data("\"\(kind.rawValue)\"".utf8)))
        }
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).first)
        let tampered = try String(contentsOf: file, encoding: .utf8)
            .replacingOccurrences(of: "\"bluetooth\"", with: "\"PRIVATE_CANARY AirPods\"")
        try Data(tampered.utf8).write(to: file)
        let reread = log.snapshot()
        XCTAssertTrue(reread.incomplete)
        XCTAssertFalse(String(decoding: reread.data, as: UTF8.self).contains("PRIVATE_CANARY"))
        XCTAssertEqual(reread.data.split(separator: 10).count, 1, "the untouched line still exports")
    }

    /// Whether the three microphones made a take's sound: a yes or a no and no word of it, so
    /// that real takes can be looked at later.
    func testCompletedDictationRecordsWhetherTheThreeMicrophonesWereUsed() throws {
        let log = DictationLogFile(directory: root, enabled: true)
        for isSeveral in [true, false] {
            let recognition = try XCTUnwrap(DictationLogFile.Recognition(report: DictationSpeedReport(
                toRecognizedText: .milliseconds(170),
                phases: DictationPhaseBreakdown(
                    captureFreeze: .milliseconds(12),
                    enginePreparation: nil,
                    recognition: .milliseconds(150),
                    engineProcessing: .milliseconds(140),
                    audioDuration: .seconds(4),
                    severalMicrophones: isSeveral
                )
            )))
            log.record(.dictationCompleted, milliseconds: 170, recognition: recognition)
        }

        let saved = log.snapshot()
        XCTAssertFalse(saved.incomplete)
        let lines = saved.data.split(separator: 10).map { String(decoding: $0, as: UTF8.self) }
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[0].contains("\"threeMicrophones\":true"), lines[0])
        XCTAssertTrue(lines[1].contains("\"threeMicrophones\":false"), lines[1])
    }

    func testSupportLogsDirectoryAndFilesAreExcludedFromBackupsAndHardenedOnOpen() throws {
        let log = DictationLogFile(directory: root, enabled: true)
        log.record(.dictationListening)
        log.flush()

        let file = try XCTUnwrap(
            FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).first
        )
        XCTAssertEqual(try posixMode(of: root), 0o700)
        XCTAssertTrue(try isExcludedFromBackup(root))
        XCTAssertEqual(try posixMode(of: file), 0o600)
        XCTAssertTrue(try isExcludedFromBackup(file))

        // Simulate an existing SupportLogs folder and file from an earlier version
        // whose permissions were looser and whose backup exclusion was unset.
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: root.path)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o644)], ofItemAtPath: file.path)
        // macOS carries `isExcludedFromBackup = false` out a moment later, and would
        // take the mark off again after the log has set it.
        for url in [root!, file] {
            XCTAssertEqual(removexattr(url.path, "com.apple.metadata:com_apple_backup_excludeItem", 0), 0)
        }

        let reopened = DictationLogFile(directory: root, enabled: true)
        reopened.flush()
        XCTAssertEqual(try posixMode(of: root), 0o700)
        XCTAssertTrue(try isExcludedFromBackup(root))
        XCTAssertEqual(try posixMode(of: file), 0o600)
        XCTAssertTrue(try isExcludedFromBackup(file))
    }

    func testRejectedBackupExclusionIsSurfacedAndRetried() throws {
        final class Toggle: @unchecked Sendable {
            private let lock = NSLock()
            private var accept = false
            var accepts: Bool { lock.withLock { accept } }
            func set(_ value: Bool) { lock.withLock { accept = value } }
        }
        let toggle = Toggle()
        let log = DictationLogFile(
            directory: root,
            enabled: true,
            hardenFile: { url in
                guard toggle.accepts else { return false }
                return LocalFile.hardenPrivateFile(at: url)
            },
            ensureDirectory: { url in
                _ = try LocalFile.ensurePrivateDirectory(at: url)
                return toggle.accepts
            },
            hardenContents: { url in
                guard toggle.accepts else { return false }
                return LocalFile.hardenPrivateDirectoryContents(at: url)
            }
        )
        log.record(.dictationCompleted)
        let first = log.snapshot()
        XCTAssertTrue(first.incomplete, "rejected backup exclusion must be surfaced")
        XCTAssertTrue(log.needsBackupExclusionRetry)

        toggle.set(true)
        _ = log.snapshot()
        XCTAssertFalse(log.needsBackupExclusionRetry, "subsequent maintenance clears failure once exclusion succeeds")
    }

    func testTheLipsAreNotedWithoutAWordOrAPicture() throws {
        let log = DictationLogFile(directory: root, enabled: true)
        log.record(LipsReport(isCameraOpen: true, face: 0.824, pictures: 15, outcome: .hadASay))
        log.record(LipsReport(isCameraOpen: false, face: nil, outcome: .noSay))
        let lines = String(decoding: log.snapshot().data, as: UTF8.self).split(separator: "\n")
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[0].contains(#""event":"dictationLips""#))
        XCTAssertTrue(lines[0].contains(#""lips":{"cameraOpen":true,"facePercent":82,"picturesPerSecond":15,"result":"had-a-say"}"#), String(lines[0]))
        XCTAssertTrue(lines[1].contains(#""lips":{"cameraOpen":false,"result":"asked-no-say"}"#), String(lines[1]))
    }

    private func posixMode(of url: URL) throws -> Int {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let num = try XCTUnwrap(attrs[.posixPermissions] as? NSNumber)
        return num.intValue & 0o777
    }

    private func isExcludedFromBackup(_ url: URL) throws -> Bool {
        var copy = url
        copy.removeAllCachedResourceValues()
        return try copy.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true
    }
}
