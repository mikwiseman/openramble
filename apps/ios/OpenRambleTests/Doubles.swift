import AVFoundation
import DictationCore
import Foundation
import LocalASR
@testable import OpenRamble

/// Records a take by writing a WAV of a tone, so the real file reader runs,
/// and hands the app whatever the test says the microphone heard.
@MainActor
final class FakeRecorder: VoiceRecording {
    var onInterruption: (() -> Void)?
    var writeFailure: (any Error)?
    var isAllowed = true
    var activeInputDeviceUID: String? = "iPhoneBuiltInMic"
    var preferBuiltInMicOverAirPods = false
    var duckBackgroundAudio = true
    private(set) var isPaused = false
    var seconds: TimeInterval = 2

    func setPaused(_ paused: Bool) {
        isPaused = paused
    }
    var failure: (any Error)?
    /// Optional explicit 16 kHz mono samples written into the WAV file.
    var recordedSamples: [Float]?
    /// What the app hears while recording. Without it: a tone as long as the take.
    var heard: [[Float]]?
    private(set) var url: URL?
    private(set) var discarded = false
    var onDiscard: (() -> Void)?
    private var continuation: AsyncStream<[Float]>.Continuation?

    var duringStart: (() async -> Void)?

    func start(to url: URL) async throws -> AsyncStream<[Float]> {
        await duringStart?()
        if let failure { throw failure }
        self.url = url
        if let recordedSamples {
            try writePCM(recordedSamples, to: url)
        } else {
            try writeTone(to: url, seconds: seconds)
        }
        let (stream, continuation) = AsyncStream<[Float]>.makeStream()
        self.continuation = continuation
        for samples in heard ?? [recordedSamples ?? speech(seconds: seconds)] { continuation.yield(samples) }
        return stream
    }

    func stop() -> TimeInterval {
        continuation?.finish()
        return seconds
    }

    func discard() {
        discarded = true
        continuation?.finish()
        if let url { try? FileManager.default.removeItem(at: url) }
        onDiscard?()
    }

    func decibels() -> Float { -25 }
}

/// Audio loud enough to be speech to the pause rule.
func speech(seconds: TimeInterval) -> [Float] {
    (0..<Int(seconds * 16_000)).map { 0.3 * sin(Float($0) * 0.06) }
}

/// Audio quiet enough to be a pause.
func quiet(seconds: TimeInterval) -> [Float] {
    [Float](repeating: 0, count: Int(seconds * 16_000))
}

func writeTone(to url: URL, seconds: TimeInterval) throws {
    let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
    let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatInt16, interleaved: true)
    let frames = AVAudioFrameCount(seconds * 16_000)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: max(frames, 1))!
    buffer.frameLength = frames
    for index in 0..<Int(frames) {
        buffer.int16ChannelData![0][index] = Int16(sin(Double(index) * 0.06) * 8_000)
    }
    try file.write(from: buffer)
}

func writePCM(_ samples: [Float], to url: URL) throws {
    let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
    let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatInt16, interleaved: true)
    let frames = AVAudioFrameCount(samples.count)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: max(frames, 1))!
    buffer.frameLength = frames
    for index in 0..<samples.count {
        let clamped = max(-1.0, min(1.0, samples[index]))
        buffer.int16ChannelData![0][index] = Int16((clamped * 32_767.0).rounded())
    }
    try file.write(from: buffer)
}

/// An engine that hears whatever the test says it hears.
actor FakeEngine: ASREngineAdapting {
    var heard = "um so this is uh the first take"
    var failure: ASREngineError?
    private var nextFailure: ASREngineError?
    private(set) var runs = 0
    private(set) var vocabulary: [String] = []
    private(set) var languages: [String] = []
    private(set) var gpuStates: [Bool] = []
    private(set) var cpuThreadLimits: [Int] = []
    private(set) var trimCount = 0

    private var holds = false
    private var waiting: CheckedContinuation<Void, Never>?
    var isHeld: Bool { waiting != nil }

    func say(_ text: String) { heard = text }
    func fail(_ error: ASREngineError?) { failure = error }
    func failOnce(_ error: ASREngineError?) { nextFailure = error }
    /// The next take is read only when `letGo` says so.
    func hold() { holds = true }
    func letGo() {
        holds = false
        waiting?.resume()
        waiting = nil
    }

    func loadModels(from directory: URL) async throws {}
    func unload() async {}
    func setVocabulary(_ terms: [String]) async { vocabulary = terms }
    func setLanguages(_ codes: [String]) async { languages = codes }
    func setGPUEnabled(_ enabled: Bool) async { gpuStates.append(enabled) }
    func setActiveCPUThreads(_ count: Int) async { cpuThreadLimits.append(count) }
    func trimMemory() async { trimCount += 1 }

    func transcribe(samples: [Float]) async throws -> ASRResult {
        // The warm-up's second of silence is not a take.
        guard samples.contains(where: { $0 != 0 }) else {
            return ASRResult(text: "", audioDuration: 1, processingDuration: 0)
        }
        runs += 1
        if holds { await withCheckedContinuation { waiting = $0 } }
        if let once = nextFailure {
            nextFailure = nil
            throw once
        }
        if let failure { throw failure }
        return ASRResult(text: heard, audioDuration: Double(samples.count) / 16_000, processingDuration: 0.01)
    }
}

/// An engine that also says when each word was spoken, as the shipping one does.
actor TimedFakeEngine: BatchASREngineAdapting {
    func loadModels(from directory: URL) async throws {}
    func unload() async {}

    func transcribe(samples: [Float]) async throws -> ASRResult {
        ASRResult(text: "hello there world", audioDuration: Double(samples.count) / 16_000, processingDuration: 0.01)
    }

    func transcribe(
        batch: [[Float]], timestamps: Bool, shouldYield: @escaping @Sendable () -> Bool
    ) async throws -> [Result<ASRResult, ASREngineError>] {
        batch.map { samples in
            let words = ["hello", "there,", "world"].enumerated().map { index, word in
                ASRResult.Word(text: word, start: Double(index) * 0.5, end: Double(index) * 0.5 + 0.4)
            }
            return .success(ASRResult(
                text: "hello there, world", words: timestamps ? words : [],
                audioDuration: Double(samples.count) / 16_000, processingDuration: 0.01
            ))
        }
    }
}

/// Spotlight as far as the tests go: what it was given and not told to drop.
@MainActor
final class FakeSpotlight {
    private(set) var texts: [Take.ID: String] = [:]
    /// Every text it was ever given.
    private(set) var given: [String] = []

    /// As if an earlier run of the app had left something behind.
    init(left: [Take.ID: String] = [:]) { texts = left }

    var shelf: SpotlightShelf {
        SpotlightShelf(index: .init(
            put: { id, shown in self.texts[id] = shown.text; self.given.append(shown.text) },
            remove: { ids in for id in ids { self.texts[id] = nil } },
            removeAll: { await Task.yield(); self.texts = [:] }
        ))
    }
}

@MainActor
struct Rig {
    let root: URL
    let store: TakeStore
    let engine: FakeEngine
    let recorder: FakeRecorder
    let dictation: Dictation
    let defaults: UserDefaults
    let spotlight = FakeSpotlight()
    /// Where copies went before a folder had to be chosen.
    var oldVault: URL { root.appending(path: "Documents/OpenRambleVault", directoryHint: .isDirectory) }
    /// Staged share files and Markdown exports for this rig.
    var shareExports: URL { root.appending(path: "OpenRambleShare", directoryHint: .isDirectory) }
    var markdownExports: URL { root.appending(path: "OpenRambleMarkdown", directoryHint: .isDirectory) }
    /// What the app and its keyboard share.
    var group: URL { root.appending(path: "group", directoryHint: .isDirectory) }

    init(
        modelReady: Bool = true,
        engine other: (any ASREngineAdapting)? = nil,
        voiceLockBackend: Dictation.VoiceLockBackend? = nil,
        liveActivity: LiveActivityController? = nil,
        workingTempDirectory: URL = FileManager.default.temporaryDirectory,
        autoCopy: @escaping @MainActor (String) -> Void = { Clipboard.copy($0) }
    ) async {
        root = URL.temporaryDirectory.appending(path: "rig-\(UUID().uuidString)", directoryHint: .isDirectory)
        store = TakeStore(root: root)
        engine = FakeEngine()
        recorder = FakeRecorder()
        defaults = UserDefaults(suiteName: "rig-\(UUID().uuidString)")!
        dictation = Dictation(
            store: store,
            writer: Writer(transcriber: LocalTranscriber(engine: other ?? engine)),
            recorder: recorder,
            liveActivity: liveActivity,
            defaults: defaults,
            keyboardContainer: root.appending(path: "group", directoryHint: .isDirectory),
            voiceLockBackend: voiceLockBackend,
            spotlight: spotlight.shelf,
            oldVault: root.appending(path: "Documents/OpenRambleVault", directoryHint: .isDirectory),
            shareExports: root.appending(path: "OpenRambleShare", directoryHint: .isDirectory),
            markdownExports: root.appending(path: "OpenRambleMarkdown", directoryHint: .isDirectory),
            workingTempDirectory: workingTempDirectory,
            autoCopy: autoCopy
        )
        if modelReady { await dictation.modelBecameReady(at: root) }
    }

    func clean() {
        try? FileManager.default.removeItem(at: root)
    }
}
