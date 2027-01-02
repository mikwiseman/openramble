import Foundation
import DictationCore

/// An allowlist, not a free-text logger. No user content can be passed here.
enum DiagnosticEvent: String, Codable, Sendable {
    case appLaunched, appTerminating, appTerminationReady
    case dictationIdle, dictationPreparing, dictationListening, dictationTranscribing, dictationInserting
    case dictationCompleted, dictationWarning, dictationFailed, transcriptionStalled
    case recognitionFailed, recognitionModelUnavailable, recognitionAudioInvalid, recognitionEngineFailed, recognitionCancelled
    case dictationStageFailed, recognitionFallback
    case dictationUnrecognized, dictationLips
    case enginePreparing, engineReady, engineUnavailable, engineFailed
    case audioConfigurationChanged, audioCaptureFailed
    case recordingIdle, recordingStarting, recordingActive, recordingPaused, recordingStopping, recordingFailed
    case cameraChanging, cameraChanged, cameraFailed, cameraEnabled, cameraDisabled
    case screenSetupOpened, screenSetupClosed, systemSleeping, systemWoke
    case lessonStarted, lessonVoices, lessonTeacher, lessonLearned, lessonTested, lessonPaused, lessonResumed
    case lessonBetter, lessonNotBetter, lessonTooLittle, lessonFailed, lessonStopped
}

/// Local support history: at most seven UTC dates and 5 MB in total.
/// A serial utility queue keeps disk I/O off the audio and UI threads. Closing
/// each append makes completed writes survive a process crash; no signal handler.
final class DictationLogFile: @unchecked Sendable {
    struct Entry: Codable, Sendable {
        let time: Date
        let event: DiagnosticEvent
        let version: String
        let build: String
        let milliseconds: Int?
        let errorCode: Int?
        let recognition: Recognition?
        let stage: DictationFailureStage?
        let timedOut: Bool?
        let fallbackReason: DictationFallbackReason?
        let failureReason: DictationFailureReason?
        let lips: Lips?
    }

    /// Did the camera open for a dictation, was there a face, and had the lips a say?
    struct Lips: Codable, Sendable, Equatable {
        /// Nil where the dictation was written before the camera had answered.
        let cameraOpen: Bool?
        let facePercent: Int?
        /// Few of them where it's dark, or where the Mac is busy.
        let picturesPerSecond: Int?
        let result: LipsReport.Outcome
    }

    struct Recognition: Codable, Sendable {
        let audioMilliseconds: Int?
        let engineMilliseconds: Int?
        /// `engineMilliseconds` is the tail; this adds the pieces recognized
        /// while the person was still speaking.
        var engineTotalMilliseconds: Int? = nil
        /// Engine-internal stage breakdown of the tail recognition call.
        var melMilliseconds: Int? = nil
        var encodeMilliseconds: Int? = nil
        var decodeMilliseconds: Int? = nil
        let decodingMilliseconds: Int?
        let streamedSegments: Int
        let fileBacked: Bool
        var freezeMilliseconds: Int? = nil
        var readableMilliseconds: Int? = nil
        var preparationMilliseconds: Int? = nil
        /// The capture accepting the start → its first committed 16 kHz
        /// frame. Not key-down → speech: the device's own warm-up (~180 ms
        /// of near-silence on the built-in microphone) comes after it.
        var microphoneStartupMilliseconds: Int? = nil
        /// Key-up → ⌘V sent. Sent, not landed: the target app may take the
        /// paste later, or never.
        var pasteMilliseconds: Int? = nil
        /// Key-up → the pasted text first read by anyone. The difference from
        /// `pasteMilliseconds` is how long the target took; a smaller number
        /// means something read the board before ⌘V went out, and then the
        /// target's own read is not seen at all.
        var readMilliseconds: Int? = nil
        /// Bytes this process read from disk between key-down and the text.
        var diskReadBytes: UInt64? = nil
        /// How long the engine had been idle when the key went down.
        var engineIdleSeconds: Int? = nil
        /// Audio the device produced and the capture never received.
        var lostAudioMilliseconds: Int? = nil
        /// How the take's microphone is attached: one of four case names. No
        /// field here can hold the device's name, which is often a person's.
        var microphoneKind: MicrophoneKind? = nil
        /// The rate the device itself delivered, in Hz, before the conversion
        /// to 16 kHz: a Bluetooth headset's call profile shows here.
        var microphoneSampleRate: Int? = nil
        /// Did the MacBook's three microphones make the take's sound, or a part of it?
        var threeMicrophones: Bool? = nil
    }

    static func milliseconds(_ seconds: Double) -> Int? {
        let value = seconds * 1000
        return value >= 0 && value < Double(Int.max) ? Int(value) : nil
    }

    /// Only the enum case and native numeric status enter the journal.
    /// Error descriptions may contain user paths or text and are never saved.
    func recordRecognitionFailure(_ error: any Error) {
        switch error as? ASREngineError {
        case .modelsNotLoaded, .modelsUnavailable: record(.recognitionModelUnavailable)
        case .unsupportedAudioFormat: record(.recognitionAudioInvalid)
        case let .inferenceFailed(_, code): record(.recognitionEngineFailed, errorCode: code)
        case .cancelled: record(.recognitionCancelled)
        case nil: record(error is CancellationError ? .recognitionCancelled : .recognitionFailed)
        }
    }

    func recordFallback(_ reason: DictationFallbackReason, error: (any Error)?) {
        let code: Int?
        if case let .inferenceFailed(_, value) = error as? ASREngineError { code = value }
        else { code = nil }
        record(.recognitionFallback, errorCode: code, fallbackReason: reason)
    }

    func record(_ report: LipsReport) {
        record(.dictationLips, lips: Lips(
            cameraOpen: report.isCameraKnown ? report.isCameraOpen : nil, facePercent: report.facePercent,
            picturesPerSecond: report.pictures, result: report.outcome
        ))
    }

    let directory: URL
    private let maxBytes: Int
    private let version: String
    private let build: String
    private let queue = DispatchQueue(label: "is.waiwai.dictation.support-log", qos: .utility)
    private let hardenFile: @Sendable (URL) -> Bool
    private let ensureDirectory: @Sendable (URL) throws -> Bool
    private let hardenContents: @Sendable (URL) -> Bool
    private var enabled: Bool
    private var writeFailed = false
    private var backupExclusionFailed = false

    init(directory: URL, enabled: Bool, maxBytes: Int = 5_000_000,
         version: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown",
         build: String = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown",
         hardenFile: @escaping @Sendable (URL) -> Bool = { LocalFile.hardenPrivateFile(at: $0) },
         ensureDirectory: @escaping @Sendable (URL) throws -> Bool = { try LocalFile.ensurePrivateDirectory(at: $0) },
         hardenContents: @escaping @Sendable (URL) -> Bool = { LocalFile.hardenPrivateDirectoryContents(at: $0) }) {
        self.directory = directory
        self.enabled = enabled
        self.maxBytes = maxBytes
        self.version = Self.safeVersion(version)
        self.build = Self.safeVersion(build)
        self.hardenFile = hardenFile
        self.ensureDirectory = ensureDirectory
        self.hardenContents = hardenContents
        queue.async { self.maintain(at: Date()) }
    }

    var needsBackupExclusionRetry: Bool { queue.sync { backupExclusionFailed } }

    func flush() { queue.sync {} }

    var isEnabled: Bool {
        get { queue.sync { enabled } }
        set {
            queue.sync {
                enabled = newValue
                // Turning the existing switch off also clears the local history.
                if !newValue { clear() }
            }
        }
    }

    func record(_ event: DiagnosticEvent, milliseconds: Int? = nil, errorCode: Int? = nil,
                recognition: Recognition? = nil, stage: DictationFailureStage? = nil,
                timedOut: Bool? = nil, fallbackReason: DictationFallbackReason? = nil,
                failureReason: DictationFailureReason? = nil, lips: Lips? = nil, at time: Date = Date()) {
        queue.async {
            guard self.enabled else { return }
            do {
                let manager = FileManager.default
                if !(try self.ensureDirectory(self.directory)) {
                    self.backupExclusionFailed = true
                    self.writeFailed = true
                }
                let entry = Entry(time: time, event: event, version: self.version, build: self.build,
                                  milliseconds: milliseconds, errorCode: errorCode, recognition: recognition,
                                  stage: stage, timedOut: timedOut, fallbackReason: fallbackReason,
                                  failureReason: failureReason, lips: lips)
                var data = try Self.encoder().encode(entry)
                data.append(10)
                let url = self.directory.appending(path: "events-\(Self.day(time)).jsonl")
                if !manager.fileExists(atPath: url.path) {
                    try data.write(to: url, options: .withoutOverwriting)
                    if !self.hardenFile(url) {
                        self.backupExclusionFailed = true
                        self.writeFailed = true
                    }
                } else {
                    let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    guard values.isRegularFile == true, values.isSymbolicLink != true else {
                        self.writeFailed = true
                        return
                    }
                    let handle = try FileHandle(forWritingTo: url)
                    defer { try? handle.close() }
                    try handle.seekToEnd()
                    try handle.write(contentsOf: data)
                }
                self.maintain(at: time)
            } catch { self.writeFailed = true }
        }
    }

    /// A queue barrier for export and normal termination. Invalid/truncated
    /// lines are skipped and unknown JSON fields are never copied to the ZIP.
    func snapshot(at now: Date = Date()) -> (data: Data, enabled: Bool, incomplete: Bool) {
        queue.sync {
            maintain(at: now)
            var output = Data()
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            for url in files() {
                guard let data = FileManager.default.contents(atPath: url.path) else { writeFailed = true; continue }
                for line in data.split(separator: 10) {
                    guard let entry = try? decoder.decode(Entry.self, from: Data(line)),
                          entry.time <= now, entry.time > now.addingTimeInterval(-7 * 86400),
                          entry.version == Self.safeVersion(entry.version), entry.build == Self.safeVersion(entry.build),
                          let safe = try? Self.encoder().encode(entry) else { writeFailed = true; continue }
                    output.append(safe)
                    output.append(10)
                }
            }
            return (output, enabled, writeFailed)
        }
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private static func safeVersion(_ value: String) -> String {
        value.range(of: #"^[0-9A-Za-z.-]{1,32}$"#, options: .regularExpression) != nil ? value : "unknown"
    }

    private static func day(_ date: Date) -> String {
        String(ISO8601DateFormatter().string(from: date).prefix(10))
    }

    private func files() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])) ?? [])
            .filter {
                let values = try? $0.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                return values?.isRegularFile == true && values?.isSymbolicLink != true
                    && $0.lastPathComponent.range(of: #"^events-\d{4}-\d{2}-\d{2}\.jsonl$"#, options: .regularExpression) != nil
            }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func clear() {
        for file in files() { do { try FileManager.default.removeItem(at: file) } catch { writeFailed = true } }
    }

    private func maintain(at now: Date) {
        guard enabled else { clear(); return }
        if !hardenContents(directory) {
            backupExclusionFailed = true
            writeFailed = true
        } else if backupExclusionFailed {
            backupExclusionFailed = false
        }
        let oldest = "events-\(Self.day(now.addingTimeInterval(-6 * 86400))).jsonl"
        do {
            for file in files() where file.lastPathComponent < oldest {
                try FileManager.default.removeItem(at: file)
            }
            // Keep complete newest lines, even if a single day exceeds the limit.
            var remaining = maxBytes
            for file in files().reversed() {
                let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                if size <= remaining { remaining -= size; continue }
                if remaining <= 0 { try FileManager.default.removeItem(at: file); continue }
                let handle = try FileHandle(forReadingFrom: file)
                defer { try? handle.close() }
                try handle.seek(toOffset: UInt64(size - remaining))
                let tail = try handle.readToEnd() ?? Data()
                let kept = tail.firstIndex(of: 10).map { Data(tail.suffix(from: $0 + 1)) } ?? Data()
                try kept.write(to: file, options: .atomic)
                if !hardenFile(file) {
                    backupExclusionFailed = true
                    writeFailed = true
                }
                remaining = 0
            }
        } catch { writeFailed = true }
    }
}

extension Double {
    /// Short enough to read at a glance in a shared log.
    func rounded(toPlaces places: Int) -> Double {
        let factor = pow(10.0, Double(places))
        return (self * factor).rounded() / factor
    }
}

/// Coalesce meter updates without hiding speech from the hands-free timer.
/// The audio callback may run several times before the main actor is free.
final class LevelUpdateGate: @unchecked Sendable {
    private let lock = NSLock()
    private var busy = false
    private var peak: Float?

    /// Only the first frame schedules a hop. Later frames can raise its peak.
    func offer(_ sample: Float) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        peak = max(peak ?? 0, sample)
        guard !busy else { return false }
        busy = true
        return true
    }

    func drain() -> Float? {
        lock.lock()
        defer { lock.unlock() }
        let value = peak
        peak = nil
        busy = false
        return value
    }

    /// Leave the pending hop in charge of any frames from the new interval.
    func clear() {
        lock.lock()
        peak = nil
        lock.unlock()
    }
}

extension DictationLogFile.Recognition {
    /// A finished take's numbers, and nothing of the take itself. `nil` for a
    /// report built without its breakdown, as the journal always did.
    init?(report: DictationSpeedReport, paging: TakePaging? = nil) {
        guard let phases = report.phases else { return nil }
        let ms = DictationLogFile.milliseconds
        self.init(
            audioMilliseconds: ms(phases.audioDuration.appSeconds),
            engineMilliseconds: phases.engineProcessing.flatMap { ms($0.appSeconds) },
            engineTotalMilliseconds: phases.engineProcessingTotal.flatMap { ms($0.appSeconds) },
            melMilliseconds: phases.engineMel.flatMap { ms($0.appSeconds) },
            encodeMilliseconds: phases.engineEncode.flatMap { ms($0.appSeconds) },
            decodeMilliseconds: phases.engineDecode.flatMap { ms($0.appSeconds) },
            decodingMilliseconds: phases.audioDecoding.flatMap { ms($0.appSeconds) },
            streamedSegments: phases.streamedSegments,
            fileBacked: phases.recordingReadable != nil,
            freezeMilliseconds: ms(phases.captureFreeze.appSeconds),
            readableMilliseconds: phases.recordingReadable.flatMap { ms($0.appSeconds) },
            preparationMilliseconds: phases.enginePreparation.flatMap { ms($0.appSeconds) },
            microphoneStartupMilliseconds: report.microphoneStartup.flatMap { ms($0.appSeconds) },
            pasteMilliseconds: report.toPasteDispatched.flatMap { ms($0.appSeconds) },
            readMilliseconds: report.toFirstRead.flatMap { ms($0.appSeconds) },
            diskReadBytes: paging?.diskReadBytes,
            engineIdleSeconds: paging?.engineIdle.map { Int($0.components.seconds) },
            lostAudioMilliseconds: phases.lostAudio.flatMap { ms($0.appSeconds) },
            microphoneKind: report.microphone?.kind,
            microphoneSampleRate: report.microphone.flatMap { Int(exactly: $0.sampleRate.rounded()) },
            threeMicrophones: phases.severalMicrophones
        )
    }
}
