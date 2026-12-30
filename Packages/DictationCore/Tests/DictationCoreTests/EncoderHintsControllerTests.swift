import XCTest
#if os(macOS) || os(iOS)
import Darwin
#endif
@testable import DictationCore

/// What the camera saw of the mouth, inside a dictation.
///
/// The first reading never gets it. Once, after the key, the cleaned take is
/// read with it, where `EyesDoor` or `VoiceCleaning` says so (the app's
/// `VoiceCleanerSession`, a double here). Then those words stand, or the second
/// recognizer's text held against them. Every sentence is invented.
@MainActor
final class EncoderHintsControllerTests: XCTestCase {
    private let sampleRate = 16_000

    // MARK: - Recorded engine ask for exact equivalence proofs

    private struct EngineAsk: Sendable, Equatable {
        let sampleCount: Int
        let firstSample: Float
        let cutBefore: Bool
        let cutAfter: Bool
        let hints: EncoderHints?
    }

    private final class AskRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var asks: [EngineAsk] = []

        func record(samples: [Float]) {
            let cut = RecognitionCut.current
            let hints = RecognitionHints.current
            lock.withLock {
                asks.append(EngineAsk(
                    sampleCount: samples.count,
                    firstSample: samples.first ?? 0,
                    cutBefore: cut.before,
                    cutAfter: cut.after,
                    hints: hints
                ))
            }
        }

        var all: [EngineAsk] { lock.withLock { asks } }
    }

    // MARK: - Deterministic doubles

    private final class ManualClock: @unchecked Sendable {
        private let lock = NSLock()
        private var current: Double = 100.0
        var now: Double { lock.withLock { current } }
        func advance(by dt: Double) { lock.withLock { current += dt } }
    }

    private final class FakeEyesEngine: EyesEngineRunning, @unchecked Sendable {
        let dimension: Int
        private let delayFinish: Duration
        private let lock = NSLock()
        private var fedSeen: [UInt8] = []
        private var fedMarkers: [UInt8] = []
        private var _finishCalls = 0
        private var _lastFinishQoS: UInt32 = 0
        private var captureHalf = false

        init(dimension: Int = 8, delayFinish: Duration = .zero) {
            self.dimension = dimension
            self.delayFinish = delayFinish
        }

        var finishCalls: Int { lock.withLock { _finishCalls } }
        var lastFinishQoS: UInt32 { lock.withLock { _lastFinishQoS } }

        func setCaptureHalfInput(_ enabled: Bool) {
            lock.withLock { captureHalf = enabled }
        }

        func readHalfInput(maxSteps: Int) -> [Float]? {
            lock.withLock {
                guard captureHalf else { return nil }
                let totalSteps = min(maxSteps, (fedSeen.count + 1) / 2)
                guard totalSteps > 0 else { return nil }
                return [Float](repeating: 0.5, count: totalSteps * halfInputDimension)
            }
        }

        func begin() -> Bool {
            lock.withLock {
                fedSeen = []
                fedMarkers = []
            }
            return true
        }

        func feed(pixels: [UInt8], seen: [UInt8], count: Int) -> Bool {
            let pxPerPic = EyesTakeTimeline.pixelsPerPicture
            guard pixels.count == count * pxPerPic, seen.count == count else { return false }
            lock.withLock {
                for i in 0..<count {
                    fedSeen.append(seen[i])
                    fedMarkers.append(seen[i] != 0 ? pixels[i * pxPerPic] : 0)
                }
            }
            return true
        }

        func finish(maxSteps: Int) -> [Float]? {
            #if os(macOS) || os(iOS)
            let qosRaw = qos_class_self().rawValue
            #else
            let qosRaw: UInt32 = 0
            #endif
            if delayFinish > .zero {
                let secs = Double(delayFinish.components.seconds) + Double(delayFinish.components.attoseconds) / 1e18
                Thread.sleep(forTimeInterval: secs)
            }
            return lock.withLock {
                _finishCalls += 1
                _lastFinishQoS = qosRaw
                let totalSteps = min(maxSteps, (fedSeen.count + 1) / 2)
                var out = [Float](repeating: 0, count: totalSteps * dimension)
                for s in 0..<totalSteps {
                    let s0 = fedSeen[2 * s] != 0
                    let s1 = (2 * s + 1 < fedSeen.count) && (fedSeen[2 * s + 1] != 0)
                    guard s0 || s1 else { continue }
                    let v = Float(max(fedMarkers[2 * s], (2 * s + 1 < fedMarkers.count) ? fedMarkers[2 * s + 1] : 0))
                    out[s * dimension] = max(1.0, v)
                    if dimension > 1 { out[s * dimension + 1] = Float(s + 1) }
                }
                return out
            }
        }
    }

    private final class ScriptedEyesCamera: LipCameraCapturing, @unchecked Sendable {
        enum Mode: Sendable {
            case noPermission
            case noFace(frames: Int)
            case normal(frames: Int, startOffset: Double, marker: UInt8)
            case frozenAfter(moving: Int, frozen: Int, marker: UInt8)
        }

        private final class Take: LipCameraTake, @unchecked Sendable {
            let sessionID: DictationSessionID
            let cuts: AsyncStream<LipCutFrame>
            private let cont: AsyncStream<LipCutFrame>.Continuation
            private weak var owner: ScriptedEyesCamera?

            init(sessionID: DictationSessionID, owner: ScriptedEyesCamera) {
                self.sessionID = sessionID
                self.owner = owner
                let (s, c) = AsyncStream.makeStream(of: LipCutFrame.self)
                self.cuts = s
                self.cont = c
            }

            func yield(_ cut: LipCutFrame) { cont.yield(cut) }

            func finish(audioEndTimestamp: Double) async -> LipCutTakeSnapshot {
                cont.finish()
                return owner?.finish(session: sessionID, end: audioEndTimestamp) ?? .empty
            }

            func cancel() async {
                cont.finish()
                owner?.cancel(session: sessionID)
            }
        }

        private let lock = NSLock()
        private var mode: Mode
        private var activeSession: DictationSessionID?
        private var activeTake: Take?
        private var activeStart: Double = 0
        private var _starts = 0
        private var _finishes = 0
        private var _cancels = 0
        private var yieldedCuts: [LipCutFrame] = []

        init(mode: Mode) { self.mode = mode }

        var starts: Int { lock.withLock { _starts } }
        var finishes: Int { lock.withLock { _finishes } }
        var cancels: Int { lock.withLock { _cancels } }
        var isActive: Bool { lock.withLock { activeSession != nil } }

        func yieldExtra(_ cut: LipCutFrame) {
            let take: Take? = lock.withLock {
                yieldedCuts.append(cut)
                return activeTake
            }
            take?.yield(cut)
        }

        func startCapture(session: DictationSessionID, audioStartTimestamp: Double) async -> (any LipCameraTake)? {
            let currentMode: Mode = lock.withLock {
                _starts += 1
                if case .noPermission = mode { return mode }
                activeSession = session
                activeStart = audioStartTimestamp
                yieldedCuts = []
                return mode
            }
            if case .noPermission = currentMode { return nil }
            let take = Take(sessionID: session, owner: self)
            lock.withLock { activeTake = take }

            switch currentMode {
            case .noPermission:
                return nil
            case let .noFace(frames):
                for i in 0..<frames {
                    let cut = LipCutFrame.unseen(at: audioStartTimestamp + Double(i) * 0.040)
                    lock.withLock { yieldedCuts.append(cut) }
                    take.yield(cut)
                }
            case let .normal(frames, startOffset, marker):
                for i in 0..<frames {
                    var px = [UInt8](repeating: marker &+ UInt8((i * 17) & 0x7F), count: LipCutFrame.eyesPixelsPerCrop)
                    px[0] = marker
                    let cut = LipCutFrame(
                        timestampSeconds: audioStartTimestamp + startOffset + Double(i) * 0.040,
                        mouth88: px,
                        faceSeen: true
                    )
                    lock.withLock { yieldedCuts.append(cut) }
                    take.yield(cut)
                }
            case let .frozenAfter(moving, frozen, marker):
                let frozenPx = [UInt8](repeating: 88, count: LipCutFrame.eyesPixelsPerCrop)
                for i in 0..<(moving + frozen) {
                    let px: [UInt8]
                    if i < moving {
                        var b = [UInt8](repeating: marker &+ UInt8((i * 23) & 0x7F), count: LipCutFrame.eyesPixelsPerCrop)
                        b[0] = marker
                        px = b
                    } else {
                        px = frozenPx
                    }
                    let cut = LipCutFrame(
                        timestampSeconds: audioStartTimestamp + Double(i) * 0.040,
                        mouth88: px,
                        faceSeen: true
                    )
                    lock.withLock { yieldedCuts.append(cut) }
                    take.yield(cut)
                }
            }
            return take
        }

        private func finish(session: DictationSessionID, end: Double) -> LipCutTakeSnapshot {
            lock.withLock {
                guard activeSession == session else { return .empty }
                activeSession = nil
                activeTake = nil
                _finishes += 1
                return LipCutTakeSnapshot(
                    cameraUID: "cam",
                    audioStartTimestamp: activeStart,
                    audioEndTimestamp: end,
                    cuts: yieldedCuts
                )
            }
        }

        private func cancel(session: DictationSessionID) {
            lock.withLock {
                _cancels += 1
                if activeSession == session {
                    activeSession = nil
                    activeTake = nil
                }
            }
        }

        func cancelAll() {
            lock.withLock {
                activeSession = nil
                activeTake = nil
            }
        }
    }

    private final class ScriptedCapture: AudioCapturing, @unchecked Sendable {
        private let lock = NSLock()
        private var samples: [Float]
        private var consumed: Int
        private var liveSink: (@Sendable (LiveSegmentEvent) -> Void)?
        private var liveAudioSink: (@Sendable ([Float]) -> Void)?
        private var currentRecorded: Int = 0
        private let url = URL(fileURLWithPath: "/tmp/eyes-controller-test.wav")

        init(samples: [Float], consumed: Int = 0) {
            self.samples = samples
            self.consumed = consumed
        }

        func setLiveSegmentSink(_ sink: (@Sendable (LiveSegmentEvent) -> Void)?) async {
            lock.withLock { liveSink = sink }
        }

        func setLiveAudioSink(_ sink: (@Sendable ([Float]) -> Void)?) async {
            lock.withLock { liveAudioSink = sink }
        }

        func emit(_ event: LiveSegmentEvent) {
            let sink = lock.withLock { liveSink }
            sink?(event)
        }

        func emitLiveAudio(_ chunk: [Float]) {
            let sink = lock.withLock { liveAudioSink }
            sink?(chunk)
        }

        var hasLiveAudioSink: Bool { lock.withLock { liveAudioSink != nil } }

        func setRecordedSamples(_ count: Int) { lock.withLock { currentRecorded = count } }
        var recordedSampleCount: Int { lock.withLock { currentRecorded } }
        func setPaused(_ paused: Bool) -> Bool { true }
        func startRecording() async throws -> URL { url }
        func stopRecording() async throws -> (url: URL, duration: TimeInterval) {
            let d = lock.withLock { Double(samples.count) / 16_000.0 }
            return (url, d)
        }
        func freezeRecording() async throws -> CapturedRecording {
            let (s, c) = lock.withLock { (samples, consumed) }
            return CapturedRecording(
                url: url,
                duration: Double(s.count) / 16_000.0,
                samples: s,
                consumedSampleCount: c
            )
        }
        func abortRecording() async {}
    }

    private final class RecordingInserter: TextInserting, @unchecked Sendable {
        private let lock = NSLock()
        private var _inserted: [String] = []
        var inserted: [String] { lock.withLock { _inserted } }

        func insert(_ text: String, into target: TargetApplication?) async throws {
            lock.withLock { _inserted.append(text) }
        }
        func pressReturn() async throws {}
        func frontmostApplication() -> TargetApplication? { nil }
    }

    private struct SilentOverlay: OverlayPresenting {
        func present(_ state: DictationState, elapsed: TimeInterval) async {}
        func dismiss() async {}
        func presentNotice(_ notice: DictationNotice) async {}
    }

    private struct SilentSounds: Sounding {
        func playAttention() async {}
    }

    private final class CountingLipJoiner: LipPieceJoining, @unchecked Sendable {
        private let lock = NSLock()
        private var _joinCalls = 0
        private var _beginCalls = 0
        var joinCalls: Int { lock.withLock { _joinCalls } }
        var beginCalls: Int { lock.withLock { _beginCalls } }
        var isReady: Bool { get async { true } }
        func beginTake(session: DictationSessionID, gridStart: Double) async {
            lock.withLock { _beginCalls += 1 }
        }
        func joinPiece(_ request: LipPieceJoinRequest) async throws -> LipPieceJoinResult? {
            lock.withLock { _joinCalls += 1 }
            return LipPieceJoinResult(joinedText: "legacy lip join output")
        }
    }

    private func waitUntil(_ condition: @escaping @MainActor () -> Bool, timeoutSeconds: Double = 3.0) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(timeoutSeconds))
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func validConfig(
        isSwitchOn: Bool = true,
        isPlatformSupported: Bool = true,
        isCameraBusy: Bool = false,
        modelHasHints: Bool = true,
        modelHintDim: Int = 8,
        eyesModelPath: String? = "/tmp/dev-eyes.eyes",
        isEyesFilePresent: Bool = true,
        keyUpWaitLimit: Duration = .seconds(2)
    ) -> EyesHintsPolicy.Configuration {
        EyesHintsPolicy.Configuration(
            isSwitchOn: isSwitchOn,
            isPlatformSupported: isPlatformSupported,
            isCameraBusyWithScreenRecording: isCameraBusy,
            modelHasEncoderHints: modelHasHints,
            modelHintDimension: modelHintDim,
            eyesModelPath: eyesModelPath,
            isEyesModelFilePresent: isEyesFilePresent,
            keyUpWaitLimit: keyUpWaitLimit
        )
    }

    private func voicedSamples(seconds: Double) -> [Float] {
        (0..<Int(seconds * Double(sampleRate))).map { Float(sin(Double($0) * 0.08)) * 0.35 }
    }

    // MARK: - When the camera opens

    func testPolicySkipsCameraWhenModelHasNoHintsFile() {
        XCTAssertEqual(
            EyesHintsPolicy.shouldOpenCamera(validConfig(modelHasHints: false)),
            .skip(.modelHasNoHints)
        )
        XCTAssertEqual(
            EyesHintsPolicy.shouldOpenCamera(validConfig(isSwitchOn: false)),
            .skip(.switchOff)
        )
        XCTAssertEqual(
            EyesHintsPolicy.shouldOpenCamera(validConfig(isPlatformSupported: false)),
            .skip(.platformUnsupported)
        )
        XCTAssertEqual(
            EyesHintsPolicy.shouldOpenCamera(validConfig(isCameraBusy: true)),
            .skip(.cameraInUseByScreenRecording)
        )
        XCTAssertEqual(
            EyesHintsPolicy.shouldOpenCamera(validConfig(eyesModelPath: "https://evil.example/eyes")),
            .skip(.invalidEyesModelPath)
        )
        XCTAssertEqual(
            EyesHintsPolicy.shouldOpenCamera(validConfig(isEyesFilePresent: false)),
            .skip(.eyesModelUnavailable)
        )
        XCTAssertEqual(EyesHintsPolicy.shouldOpenCamera(validConfig()), .capture)
    }

    // MARK: - What the lips read

    /// Reads the cleaned take the way the app's session does, from given words.
    private final class CleanedTake: VoiceCleanerTakeRunning, @unchecked Sendable {
        private let lock = NSLock()
        private let scene: Scene
        private var hints: [EncoderHints?] = []
        private var isCancelled = false
        private var isOver = false

        init(_ scene: Scene) { self.scene = scene }

        /// With what each finished take was read.
        var asked: [EncoderHints?] { lock.withLock { hints } }
        var wasCancelled: Bool { lock.withLock { isCancelled } }
        var gaveUp: Bool { lock.withLock { isOver } }
        var touchedRecognizer: Bool { !asked.isEmpty }
        func hear(_ samples: [Float]) {}
        func cancel() { lock.withLock { isCancelled = true } }
        var isKnownNotToClean: Bool { scene.knownNotToClean }
        func mix(_ samples: [Float]) async -> [Float]? { samples.map { $0 / 2 } }
        /// Why the lips are asked where the owner is easy to hear.
        func hearsOthers(_: [Float]) async -> Bool { scene.lips != nil && !EyesDoor.isOpen(scene.door) }

        func finish(plainSamples: [Float], plainResult: ASRResult) async -> CleanedTakeReading? {
            let hints = RecognitionHints.current
            lock.withLock { self.hints.append(hints) }
            if scene.lipsAfter > .zero { try? await Task.sleep(for: scene.lipsAfter) }
            if Task.isCancelled { lock.withLock { isOver = true } }
            guard let text = hints == nil ? scene.cleaned : scene.lips else { return nil }
            return CleanedTakeReading(
                result: EncoderHintsControllerTests.heard(text, seconds: scene.seconds, engineRun: 2), cleanedSamples: plainSamples.map { $0 / 2 },
                lips: hints == nil ? nil : .init(door: scene.door)
            )
        }
    }

    private struct Scene: Sendable {
        /// The first reading.
        var plain = "we should call the painter tomorrow and ask about the paper"
        var isLocked = true
        /// The words of the mix read with what the camera saw. Nothing where
        /// neither door is open.
        var lips: String? = "we should call the printer tomorrow and ask about the paper"
        var door: Float? = 0.2
        var lipsAfter: Duration = .zero
        /// The words of the cleaned take without that.
        var cleaned: String?
        /// The second recognizer's own text.
        var helper: String?
        var isWhispered = false
        var sees: ScriptedEyesCamera.Mode? = .normal(frames: 125, startOffset: 0, marker: 42)
        var eyesAfter: Duration = .zero
        var seconds = 5.0
        /// What the system doesn't take for English.
        var foreign: Set<String> = []
        /// How well the mouth goes with the sound.
        var mouthMatch: Double?
        /// Whether the cleaner's whole-take voice look has already settled both doors shut.
        var knownNotToClean = false
    }

    private struct Landing {
        var texts: [String] = []
        /// Every reading of the recorded sound.
        var asks: [EngineAsk] = []
        /// With what the cleaned one was read.
        var cleaned: [EncoderHints?] = []
        /// The first one's words the second one was given.
        var helper: [String] = []
        var history: [Kept] = []
        var learned: Int?
        var reports: [VoiceCleanerReport] = []
        var after: Duration = .zero
    }

    private struct Kept: Equatable {
        var text: String
        var isLeftOut: Bool
    }

    private nonisolated static func heard(_ text: String, seconds: Double, isLocked: Bool = true, engineRun: UInt64) -> ASRResult {
        let words = text.split(separator: " ").enumerated().map { index, word in
            ASRResult.Word(text: String(word), start: Double(index) * 0.4, end: Double(index) * 0.4 + 0.3, confidence: 0.9)
        }
        return ASRResult(
            text: text, words: words, audioDuration: seconds, processingDuration: 0,
            usedSpeakerConditioning: isLocked, engineRun: engineRun
        )
    }

    private var camera: ScriptedEyesCamera?
    private var cleaner: CleanedTake?
    /// Every time the mouth was held against the sound: how much of either.
    private let mouth = MeasurementBox<[[Int]]>()

    private func controller(
        _ scene: Scene, inserter: RecordingInserter, recorder: AskRecorder, helper: MeasurementBox<[String]>
    ) -> DictationController {
        let controller = DictationController(
            capture: ScriptedCapture(samples: voicedSamples(seconds: scene.seconds)),
            transcribe: { _ in throw AudioCaptureError.notRecording },
            transcribeSamples: { samples in
                recorder.record(samples: samples)
                return Self.heard(scene.plain, seconds: scene.seconds, isLocked: scene.isLocked, engineRun: 1)
            },
            inserter: inserter, overlay: SilentOverlay(), sounds: SilentSounds(),
            recoveryForegroundGrace: .seconds(20)
        )
        let cleaner = CleanedTake(scene)
        self.cleaner = cleaner
        controller.voiceCleaner = { VoiceCleanerSource { cleaner } }
        if let sees = scene.sees {
            let camera = ScriptedEyesCamera(mode: sees)
            self.camera = camera
            controller.encoderHints = {
                EyesTakeSource(
                    // Two seconds: where the camera isn't late, a busy Mac may not make it so.
                    config: self.validConfig(keyUpWaitLimit: scene.eyesAfter > .zero ? .milliseconds(2) : .seconds(2)),
                    camera: camera,
                    makeLiveEngine: { FakeEyesEngine(dimension: 8, delayFinish: scene.eyesAfter) },
                    captureForLearning: true, captureSyncFramesForOffset: true,
                    isEnglish: { !scene.foreign.contains($0) },
                    mouthMatch: { [mouth = self.mouth] samples, pictures in
                        mouth.set((mouth.get() ?? []) + [[samples.count, pictures.syncFrames.count]])
                        return scene.mouthMatch
                    }
                )
            }
        }
        if scene.helper != nil || scene.isWhispered {
            controller.secondEar = {
                var source = SecondEarSource(
                    taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true }
                )
                source.limit = { _ in .seconds(5) }
                source.leadingEnglish = LeadingEnglishSource { _, first in
                    helper.set((helper.get() ?? []) + [first])
                    return scene.helper
                }
                if scene.isWhispered {
                    source.whisperVoice = { _ in
                        LeadingEarSource.Voice(mark: [0], lock: [], whisperSteps: Array(repeating: WhisperMode.Step(
                            spokenLong: 0.12, whisperedLong: 0.45, loudness: 0.6, isVoiced: true
                        ), count: 25))
                    }
                }
                return source
            }
        }
        return controller
    }

    private func land(_ scene: Scene) async -> Landing {
        let inserter = RecordingInserter(), recorder = AskRecorder(), helper = MeasurementBox<[String]>()
        let controller = controller(scene, inserter: inserter, recorder: recorder, helper: helper)
        let landing = MeasurementBox<Landing>()
        landing.set(Landing())
        func note(_ change: (inout Landing) -> Void) {
            var next = landing.get() ?? Landing()
            change(&next)
            landing.set(next)
        }
        controller.onTakeFinished = { text, _, _, isLeftOut, _ in
            note { $0.history.append(Kept(text: text, isLeftOut: isLeftOut)) }
            return true
        }
        controller.onVoiceCleaner = { report in note { $0.reports.append(report) } }
        controller.onTakeLandedForLearning = { payload in note { $0.learned = payload.engineRun.map(Int.init) ?? -1 } }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await waitUntil { controller.state == .listening }
        try? await Task.sleep(for: .milliseconds(25))
        let released = ContinuousClock.now
        controller.stop()
        await waitUntil { controller.state == .idle }
        var result = landing.get() ?? Landing()
        result.after = released.duration(to: .now)
        result.texts = inserter.inserted
        result.asks = recorder.all
        result.cleaned = cleaner?.asked ?? []
        result.helper = helper.get() ?? []
        XCTAssertNotEqual(camera?.isActive, true, "the camera is off after the key")
        return result
    }

    /// Two of its seven words are common English ones.
    private static let german = "wir rufen morgen in der druckerei an"
    private let painter = "We should call the painter tomorrow and ask about the paper"
    private let printer = "We should call the printer tomorrow and ask about the paper"

    /// The plain reading comes first and alone, and the cleaned take is read once.
    func testWithoutTheSecondOneTheLipsWordsStand() async {
        let landing = await land(Scene())
        XCTAssertEqual(landing.texts, [printer])
        XCTAssertEqual(landing.asks.map(\.hints), [nil])
        XCTAssertEqual(landing.cleaned.count, 1)
        XCTAssertEqual(landing.cleaned.first??.isFinal, true)
        XCTAssertEqual(landing.cleaned.first??.dimension, 8)
        XCTAssertEqual(landing.cleaned.first??.stepOffset, 0)
        XCTAssertEqual(landing.cleaned.first??.hasNonZeroValues, true)
        XCTAssertEqual(landing.history, [Kept(text: printer, isLeftOut: true)], "the Lock has read it")
        XCTAssertEqual(landing.reports.map(\.usedCleaned), [true])
    }

    /// Whether the owner is hard to hear or somebody else speaks as well.
    func testTheSecondOneHasItsChanceFirst() async {
        for door: Float? in [0.2, 0.33, 0.6, nil] {
            var scene = Scene()
            scene.door = door
            scene.helper = "We should call the printer tomorrow, and ask about the paper."
            let landing = await land(scene)
            XCTAssertEqual(landing.texts, ["We should call the printer tomorrow, and ask about the paper."])
            XCTAssertEqual(landing.cleaned.count, 1)
        }
    }

    /// Its text goes well with the plain reading, and is still refused.
    func testTheSecondOneIsHeldAgainstTheLipsWords() async {
        var scene = Scene()
        scene.plain = "has anybody seen where the bus to the station stops this evening"
        scene.helper = "Has anybody seen where the bus to the station stops this evening?"
        for door: Float in [0.2, 0.6] {
            scene.door = door
            let landing = await land(scene)
            XCTAssertEqual(landing.texts, [printer], "theirs stand where it is refused")
            XCTAssertEqual(landing.reports.map(\.usedCleaned), [true])
        }
        // Without them that text would have stood.
        scene.sees = nil
        scene.lips = nil
        let today = await land(scene)
        XCTAssertEqual(today.texts, ["Has anybody seen where the bus to the station stops this evening?"])
    }

    /// What it has heard it isn't asked again: its words are laid beside others.
    func testTheSecondOneReadsTheTakeOnce() async {
        var scene = Scene()
        scene.door = nil
        scene.helper = "We should call the printer tomorrow, and ask about the paper."
        let landing = await land(scene)
        XCTAssertEqual(landing.helper, ["we should call the painter tomorrow and ask about the paper"])
    }

    func testWhereNeitherDoorIsOpenTheTakeIsWrittenAsToday() async {
        var scene = Scene()
        scene.lips = nil
        let landing = await land(scene)
        XCTAssertEqual(landing.texts, [painter])
        scene.helper = "We should call the painter tomorrow, and ask about the paper."
        let led = await land(scene)
        XCTAssertEqual(led.texts, ["We should call the painter tomorrow, and ask about the paper."])
    }

    // MARK: - Where nothing may be read with the lips

    /// The cleaned take is asked for as always, and never with what was seen.
    private func assertNotSeen(_ change: (inout Scene) -> Void, _ what: String, line: UInt = #line) async {
        var scene = Scene()
        change(&scene)
        let landing = await land(scene)
        XCTAssertTrue(landing.cleaned.allSatisfy { $0 == nil }, what, line: line)
        XCTAssertEqual(landing.asks.map(\.hints), [nil], what, line: line)
        scene.sees = nil
        let without = await land(scene)
        XCTAssertEqual(landing.texts, without.texts, what, line: line)
        XCTAssertEqual(landing.asks, without.asks, what, line: line)
        XCTAssertEqual(landing.cleaned.count, without.cleaned.count, what, line: line)
        XCTAssertEqual(landing.history, without.history, what, line: line)
    }

    func testTheLipsReadNothingWhereTheyMayNot() async {
        await assertNotSeen({ $0.isLocked = false }, "Voice Lock is off")
        await assertNotSeen({ $0.plain = "мы завтра позвоним в типографию и спросим про бумагу" }, "not English")
        await assertNotSeen({ $0.plain = Self.german; $0.foreign = [Self.german] }, "English words in it, and not English")
        await assertNotSeen({ $0.sees = .noPermission }, "no camera")
        await assertNotSeen({ $0.sees = .noFace(frames: 125) }, "no face")
        await assertNotSeen({ $0.sees = .normal(frames: 30, startOffset: 0, marker: 25) }, "less than a third of it seen")
        await assertNotSeen({ $0.sees = .frozenAfter(moving: 20, frozen: 105, marker: 25) }, "the picture stood still")
        await assertNotSeen({ $0.cleaned = "we should call the printer tomorrow and ask about the paper"; $0.sees = .noFace(frames: 125) },
                            "the cleaner works as always")
    }

    /// The person has let go of the key and waits for no camera.
    func testWhatTheCameraSawTooLateIsLeftOut() async {
        var scene = Scene()
        scene.eyesAfter = .milliseconds(400)
        let landing = await land(scene)
        XCTAssertEqual(landing.texts, [painter])
        XCTAssertEqual(landing.cleaned, [nil])
        XCTAssertLessThan(landing.after, .milliseconds(300))
    }

    /// 1.5 s after the key the plain words stand, and nobody works on.
    func testLipsThatAreTooSlowLeaveThePlainWords() async {
        var scene = Scene()
        scene.lipsAfter = .seconds(20)
        let landing = await land(scene)
        XCTAssertEqual(landing.texts, [painter])
        XCTAssertLessThan(landing.after, .milliseconds(1_900))
        XCTAssertEqual(landing.reports.map(\.timedOut), [true])
        await waitUntil { self.cleaner?.gaveUp == true }
        XCTAssertEqual(cleaner?.gaveUp, true)
    }

    /// The second one's text was accepted while the lips were still reading.
    func testATextThatStandsAlreadyIsNotLostWithSlowLips() async {
        var scene = Scene()
        scene.lipsAfter = .seconds(20)
        scene.helper = "We should call the painter tomorrow, and ask about the paper."
        let landing = await land(scene)
        XCTAssertEqual(landing.texts, ["We should call the painter tomorrow, and ask about the paper."])
        XCTAssertLessThan(landing.after, .milliseconds(1_900))
    }

    func testAWhisperHasItsOwnWay() async {
        var scene = Scene()
        scene.isWhispered = true
        let landing = await land(scene)
        XCTAssertTrue(landing.cleaned.isEmpty)
        XCTAssertEqual(landing.texts.count, 1)
        XCTAssertNotEqual(landing.texts, [printer])
    }

    // MARK: - Nothing heard, and nothing said

    func testWhereThePlainReadingIsEmptyOnlyEnglishIsTakenFromTheLips() async {
        for door: Float in [0.2, 0.6] {
            var scene = Scene()
            scene.plain = ""
            scene.door = door
            let landing = await land(scene)
            XCTAssertEqual(landing.texts, [printer])
            XCTAssertEqual(landing.history.map(\.text), [printer])
        }
        for other in ["мы завтра позвоним в типографию", "nous appelons l'imprimeur demain matin", Self.german, ""] {
            var scene = Scene()
            scene.plain = ""
            scene.foreign = [Self.german]
            scene.lips = other
            let landing = await land(scene)
            XCTAssertEqual(landing.texts, [], other)
            XCTAssertEqual(landing.history, [Kept(text: "", isLeftOut: true)], other)
        }
    }

    /// Only others spoke: nothing is written, and the take stays in History like
    /// every other one Voice Lock has left out.
    func testWordsTheOwnerDidNotSayAreLeftOutAndTheTakeIsKept() async {
        for (lips, helper) in [("", nil), ("", painter), ("um", nil), ("...", nil)] as [(String, String?)] {
            for door: Float in [0.2, 0.6] {
                var scene = Scene()
                scene.lips = lips
                scene.door = door
                scene.helper = helper
                let landing = await land(scene)
                XCTAssertEqual(landing.texts, [], lips)
                XCTAssertEqual(landing.history, [Kept(text: "", isLeftOut: true)], lips)
                XCTAssertNil(landing.learned)
            }
        }
        // Voice Lock's own way with such a take, for comparison.
        var scene = Scene()
        scene.plain = ""
        scene.sees = nil
        let locked = await land(scene)
        XCTAssertEqual(locked.texts, [])
        XCTAssertEqual(locked.history, [Kept(text: "", isLeftOut: true)])
    }

    /// A voice far from its sample, as after a cold or on another microphone, looks
    /// like a stranger's in the sound. Whoever is seen saying it is none.
    func testWordsThatWereSeenBeingSaidAreNotLeftOut() async {
        for (lips, helper, text) in [
            ("", nil, painter), ("um", nil, painter),
            ("", "We should call the painter tomorrow, and ask about the paper.",
             "We should call the painter tomorrow, and ask about the paper.")
        ] as [(String, String?, String)] {
            for door: Float in [0.08, 0.6] {
                var scene = Scene()
                (scene.lips, scene.door, scene.helper, scene.mouthMatch) = (lips, door, helper, 4.5)
                mouth.set([])
                let landing = await land(scene)
                XCTAssertEqual(landing.texts, [text])
                XCTAssertEqual(landing.history.map(\.text), [text])
                XCTAssertEqual(mouth.get()?.map(\.first), [80_000])
                XCTAssertGreaterThan(mouth.get()?.first?.last ?? 0, 100)
            }
        }
        // Somebody else's sound, or nobody can say: left out.
        for match: Double? in [4.4, -0.3, nil] {
            var scene = Scene()
            (scene.lips, scene.mouthMatch) = ("", match)
            let landing = await land(scene)
            XCTAssertEqual(landing.texts, [])
            XCTAssertEqual(landing.history, [Kept(text: "", isLeftOut: true)])
        }
        // Where the lips have read anything it is theirs, and nobody asks.
        mouth.set([])
        var scene = Scene()
        (scene.lips, scene.mouthMatch) = ("we should", 9)
        let read = await land(scene)
        XCTAssertEqual(read.texts, ["We should"])
        // Nor where 5.1 heard nothing.
        (scene.plain, scene.lips) = ("", "")
        let silent = await land(scene)
        XCTAssertEqual(silent.texts, [])
        XCTAssertEqual(mouth.get(), [])
    }

    /// What the lips have read teaches them nothing.
    func testNothingIsLearnedFromWhatTheLipsHaveRead() async {
        let read = await land(Scene())
        XCTAssertEqual(read.texts, [printer])
        XCTAssertNil(read.learned)
    }

    // MARK: - Cancelled, and the next take

    func testCancelledWhileTheLipsReadItWritesNothing() async {
        var scene = Scene()
        scene.lipsAfter = .seconds(20)
        let inserter = RecordingInserter()
        let controller = controller(scene, inserter: inserter, recorder: AskRecorder(), helper: MeasurementBox())
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await waitUntil { controller.state == .listening }
        try? await Task.sleep(for: .milliseconds(25))
        controller.stop()
        await waitUntil { self.cleaner?.asked.isEmpty == false }
        controller.cancel()
        await waitUntil { controller.state == .idle && self.cleaner?.gaveUp == true }
        XCTAssertEqual(cleaner?.gaveUp, true)
        XCTAssertEqual(cleaner?.wasCancelled, true)
        XCTAssertEqual(inserter.inserted, [])
        XCTAssertEqual(camera?.isActive, false)
    }

    func testTheOlderLipReaderIsNotAskedAfterTheLips() async {
        let joiner = CountingLipJoiner()
        let legacy = ScriptedEyesCamera(mode: .normal(frames: 125, startOffset: 0, marker: 99))
        let inserter = RecordingInserter()
        let controller = controller(Scene(), inserter: inserter, recorder: AskRecorder(), helper: MeasurementBox())
        controller.lipReading = {
            LipReadingSource(
                config: LipReadingPolicy.Configuration(
                    isSwitchOn: true, developerModelPath: "/tmp/legacy-lip.gguf", isModelFilePresent: true,
                    isPlatformSupported: true, isCameraBusyWithScreenRecording: false
                ),
                camera: legacy, joiner: joiner, isVoiceLockOn: { true }
            )
        }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await waitUntil { controller.state == .listening }
        try? await Task.sleep(for: .milliseconds(25))
        controller.stop()
        await waitUntil { controller.state == .idle }
        XCTAssertEqual(inserter.inserted, [printer])
        XCTAssertEqual(legacy.starts, 0)
        XCTAssertEqual(joiner.joinCalls, 0)
    }

    // MARK: - The camera and its pictures

    func testCancelAndSystemShutdownImmediatelyTurnOffEyesCamera() async {
        let camera = ScriptedEyesCamera(mode: .normal(frames: 20, startOffset: 0, marker: 12))
        let capture = ScriptedCapture(samples: voicedSamples(seconds: 1.0))
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "x", audioDuration: 1, processingDuration: 0.01) },
            transcribeSamples: { _ in ASRResult(text: "x", audioDuration: 1, processingDuration: 0.01) },
            inserter: RecordingInserter(),
            overlay: SilentOverlay(),
            sounds: SilentSounds(),
            recoveryForegroundGrace: .seconds(20)
        )
        controller.encoderHints = {
            EyesTakeSource(
                config: self.validConfig(),
                camera: camera,
                makeLiveEngine: { FakeEyesEngine(dimension: 8) }
            )
        }

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await waitUntil { controller.state == .listening }
        try? await Task.sleep(for: .milliseconds(10))
        XCTAssertTrue(camera.isActive)
        controller.cancel()
        await waitUntil { controller.state == .idle && !camera.isActive }
        XCTAssertFalse(camera.isActive)

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await waitUntil { controller.state == .listening }
        try? await Task.sleep(for: .milliseconds(10))
        XCTAssertTrue(camera.isActive)
        controller.cancelLipReadingCamera()
        await waitUntil { !camera.isActive }
        XCTAssertFalse(camera.isActive)
        XCTAssertEqual(controller.state, .listening, "turning off camera must not disturb the microphone")
        controller.cancel()
        await waitUntil { controller.state == .idle }
    }

    func testTakeCancelledWhilePicturesActivelyStreamCleansUpWithoutLeak() async {
        let camera = ScriptedEyesCamera(mode: .normal(frames: 10, startOffset: 0, marker: 44))
        let capture = ScriptedCapture(samples: voicedSamples(seconds: 1.0))
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "file", audioDuration: 1, processingDuration: 0.01) },
            transcribeSamples: { _ in ASRResult(text: "ok", audioDuration: 1, processingDuration: 0.01) },
            inserter: RecordingInserter(),
            overlay: SilentOverlay(),
            sounds: SilentSounds(),
            recoveryForegroundGrace: .seconds(20)
        )
        controller.encoderHints = {
            EyesTakeSource(
                config: self.validConfig(modelHintDim: 8),
                camera: camera,
                makeLiveEngine: { FakeEyesEngine(dimension: 8) }
            )
        }

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await waitUntil { controller.state == .listening }

        let producer = Task.detached(priority: .userInitiated) {
            for i in 10..<200 {
                if Task.isCancelled { break }
                camera.yieldExtra(LipCutFrame(
                    timestampSeconds: 100.0 + Double(i) * 0.040,
                    mouth88: [UInt8](repeating: 44, count: LipCutFrame.eyesPixelsPerCrop),
                    faceSeen: true
                ))
                try? await Task.sleep(for: .milliseconds(1))
            }
        }
        try? await Task.sleep(for: .milliseconds(15))
        controller.cancel()
        await waitUntil { controller.state == .idle && !camera.isActive }
        producer.cancel()
        await producer.value

        XCTAssertFalse(camera.isActive, "camera must be off immediately on cancel")
        XCTAssertGreaterThanOrEqual(camera.cancels, 1)
    }

    func testCameraArrivingAfterTakeEndedOrDeallocatedIsImmediatelyCancelled() async {
        final class DelayedStartCamera: LipCameraCapturing, @unchecked Sendable {
            final class LateTake: LipCameraTake, @unchecked Sendable {
                let sessionID: DictationSessionID
                let cuts: AsyncStream<LipCutFrame>
                private let cont: AsyncStream<LipCutFrame>.Continuation
                private let lock = NSLock()
                private var _cancelled = false
                private var _finished = false
                var wasStopped: Bool { lock.withLock { _cancelled || _finished } }
                init(sessionID: DictationSessionID) {
                    self.sessionID = sessionID
                    let (s, c) = AsyncStream.makeStream(of: LipCutFrame.self)
                    cuts = s
                    cont = c
                }
                func finish(audioEndTimestamp: Double) async -> LipCutTakeSnapshot {
                    lock.withLock { _finished = true }
                    cont.finish()
                    return .empty
                }
                func cancel() async {
                    lock.withLock { _cancelled = true }
                    cont.finish()
                }
            }

            private let lock = NSLock()
            private var gate: CheckedContinuation<Void, Never>?
            private var lastTake: LateTake?
            var latestTake: LateTake? { lock.withLock { lastTake } }

            func releaseStart() {
                let g: CheckedContinuation<Void, Never>? = lock.withLock {
                    defer { gate = nil }
                    return gate
                }
                g?.resume()
            }

            func startCapture(session: DictationSessionID, audioStartTimestamp: Double) async -> (any LipCameraTake)? {
                await withCheckedContinuation { cont in
                    lock.withLock { gate = cont }
                }
                let take = LateTake(sessionID: session)
                lock.withLock { lastTake = take }
                return take
            }
            func cancelAll() {}
        }

        let camA = DelayedStartCamera()
        do {
            let srcA = EyesTakeSource(
                config: validConfig(modelHintDim: 8),
                camera: camA,
                makeLiveEngine: { FakeEyesEngine(dimension: 8) }
            )
            let takeA = LiveEyesTakeHints(sessionID: DictationSessionID(), source: srcA)
            try? await Task.sleep(for: .milliseconds(10))
            takeA.end()
        }
        camA.releaseStart()
        await waitUntil { camA.latestTake?.wasStopped == true }
        XCTAssertEqual(camA.latestTake?.wasStopped, true)

        let camB = DelayedStartCamera()
        do {
            let srcB = EyesTakeSource(
                config: validConfig(modelHintDim: 8),
                camera: camB,
                makeLiveEngine: { FakeEyesEngine(dimension: 8) }
            )
            let takeB = LiveEyesTakeHints(sessionID: DictationSessionID(), source: srcB)
            try? await Task.sleep(for: .milliseconds(10))
            takeB.keyUp(at: 101.0)
        }
        camB.releaseStart()
        await waitUntil { camB.latestTake?.wasStopped == true }
        XCTAssertEqual(camB.latestTake?.wasStopped, true)
    }

    func testLiveEyesTakeHintsRetroactivelyClearsFrozenCameraAndResumesOnUnfreeze() async {
        final class LiveCam: LipCameraCapturing, @unchecked Sendable {
            private final class Take: LipCameraTake, @unchecked Sendable {
                let sessionID: DictationSessionID
                let cuts: AsyncStream<LipCutFrame>
                let cont: AsyncStream<LipCutFrame>.Continuation
                init(sessionID: DictationSessionID) {
                    self.sessionID = sessionID
                    let (s, c) = AsyncStream.makeStream(of: LipCutFrame.self)
                    cuts = s
                    cont = c
                }
                func finish(audioEndTimestamp: Double) async -> LipCutTakeSnapshot { cont.finish(); return .empty }
                func cancel() async { cont.finish() }
            }
            private let lock = NSLock()
            private var take: Take?
            func startCapture(session: DictationSessionID, audioStartTimestamp: Double) async -> (any LipCameraTake)? {
                let t = Take(sessionID: session)
                lock.withLock { take = t }
                return t
            }
            func yield(_ cut: LipCutFrame) { lock.withLock { take }?.cont.yield(cut) }
            func cancelAll() {}
        }

        let cam = LiveCam()
        let src = EyesTakeSource(
            config: validConfig(modelHintDim: 8, keyUpWaitLimit: .seconds(1)),
            camera: cam,
            makeLiveEngine: { FakeEyesEngine(dimension: 8) },
            nowSeconds: { 0.0 }
        )
        let take = LiveEyesTakeHints(sessionID: DictationSessionID(), source: src)
        try? await Task.sleep(for: .milliseconds(10))

        let frozenPic = [UInt8](repeating: 77, count: LipCutFrame.eyesPixelsPerCrop)
        for i in 0..<36 {
            let px: [UInt8]
            if i < 10 {
                var b = [UInt8](repeating: UInt8((i * 29 + 10) & 0xFF), count: LipCutFrame.eyesPixelsPerCrop)
                b[0] = 15
                px = b
            } else if i < 26 {
                px = frozenPic
            } else {
                var b = [UInt8](repeating: UInt8((i * 31 + 50) & 0xFF), count: LipCutFrame.eyesPixelsPerCrop)
                b[0] = 42
                px = b
            }
            cam.yield(LipCutFrame(timestampSeconds: Double(i) * 0.040, mouth88: px, faceSeen: true))
        }
        try? await Task.sleep(for: .milliseconds(40))
        take.keyUp(at: 1.44)
        let got = await take.hints(for: TakeHintsStretch(
            map: .contiguous(0..<(36 * 640)),
            waitLimit: .seconds(1)
        ))
        take.end()

        guard let got else { return XCTFail("expected non-nil hints for unfrozen portions") }
        for s in 0..<5 { XCTAssertEqual(got.values[s * 8], 15.0) }
        for s in 5..<13 {
            XCTAssertTrue(got.values[(s * 8)..<((s + 1) * 8)].allSatisfy { $0 == 0 })
        }
        for s in 13..<18 { XCTAssertEqual(got.values[s * 8], 42.0) }
    }

    func testTwentyMinuteTakeRollsOverWithFlatMemoryAndExactTail() async {
        final class CountingFakeEyes: EyesEngineRunning, @unchecked Sendable {
            let dimension = 8
            private let lock = NSLock()
            private var seen: [UInt8] = []
            private var markers: [UInt8] = []
            private var _beginCalls = 0
            private var _maxEpochFrames = 0
            private var _totalFed = 0
            var beginCalls: Int { lock.withLock { _beginCalls } }
            var maxEpochFrames: Int { lock.withLock { _maxEpochFrames } }
            var approxUniqueFed: Int {
                lock.withLock { _totalFed - max(0, _beginCalls - 1) * (EyesHintsPolicy.liveRolloverMarginSteps * 4) }
            }

            func begin() -> Bool {
                lock.withLock {
                    _beginCalls += 1
                    seen.removeAll(keepingCapacity: true)
                    markers.removeAll(keepingCapacity: true)
                }
                return true
            }
            func feed(pixels: [UInt8], seen s: [UInt8], count: Int) -> Bool {
                let pxPerPic = EyesTakeTimeline.pixelsPerPicture
                guard pixels.count == count * pxPerPic, s.count == count else { return false }
                lock.withLock {
                    _totalFed += count
                    for i in 0..<count {
                        seen.append(s[i])
                        markers.append(s[i] != 0 ? pixels[i * pxPerPic] : 0)
                    }
                    if seen.count > _maxEpochFrames { _maxEpochFrames = seen.count }
                }
                return true
            }
            func finish(maxSteps: Int) -> [Float]? {
                lock.withLock {
                    let steps = min(maxSteps, (seen.count + 1) / 2)
                    var out = [Float](repeating: 0, count: steps * dimension)
                    for i in 0..<steps {
                        let s0 = seen[2 * i] != 0
                        let s1 = (2 * i + 1 < seen.count) && (seen[2 * i + 1] != 0)
                        guard s0 || s1 else { continue }
                        out[i * dimension] = Float(max(markers[2 * i], (2 * i + 1 < markers.count) ? markers[2 * i + 1] : 0))
                    }
                    return out
                }
            }
        }

        final class StreamingOnlyCamera: LipCameraCapturing, @unchecked Sendable {
            private final class Take: LipCameraTake, @unchecked Sendable {
                let sessionID: DictationSessionID
                let cuts: AsyncStream<LipCutFrame>
                let cont: AsyncStream<LipCutFrame>.Continuation
                init(sessionID: DictationSessionID) {
                    self.sessionID = sessionID
                    let (s, c) = AsyncStream.makeStream(of: LipCutFrame.self)
                    cuts = s
                    cont = c
                }
                func finish(audioEndTimestamp: Double) async -> LipCutTakeSnapshot {
                    cont.finish()
                    return .empty
                }
                func cancel() async { cont.finish() }
            }
            private let lock = NSLock()
            private var take: Take?
            func startCapture(session: DictationSessionID, audioStartTimestamp: Double) async -> (any LipCameraTake)? {
                let t = Take(sessionID: session)
                lock.withLock { take = t }
                return t
            }
            func yield(_ cut: LipCutFrame) { lock.withLock { take }?.cont.yield(cut) }
            func cancelAll() {}
        }

        let cam = StreamingOnlyCamera()
        let liveEngine = CountingFakeEyes()
        let src = EyesTakeSource(
            config: validConfig(modelHintDim: 8, keyUpWaitLimit: .seconds(2)),
            camera: cam,
            makeLiveEngine: { liveEngine },
            nowSeconds: { 0.0 }
        )
        let take = LiveEyesTakeHints(sessionID: DictationSessionID(), source: src)
        try? await Task.sleep(for: .milliseconds(10))

        let minutePatterns: [[[UInt8]]] = (0..<20).map { m in
            (0..<4).map { phase in
                var buf = [UInt8](repeating: UInt8((m * 11 + phase * 37) & 0xFF), count: LipCutFrame.eyesPixelsPerCrop)
                buf[0] = UInt8(m + 1)
                return buf
            }
        }
        for i in 0..<28_500 {
            let minute = i / 1_500
            cam.yield(LipCutFrame(
                timestampSeconds: Double(i) * 0.040,
                mouth88: minutePatterns[minute][i & 3],
                faceSeen: true
            ))
            if i % 1_500 == 1_499 {
                let target = i - 1
                let deadline = ContinuousClock.now.advanced(by: .seconds(60))
                while liveEngine.approxUniqueFed < target && ContinuousClock.now < deadline {
                    try? await Task.sleep(for: .milliseconds(5))
                }
            }
        }

        for i in 28_500..<30_000 {
            cam.yield(LipCutFrame(
                timestampSeconds: Double(i) * 0.040,
                mouth88: minutePatterns[19][i & 3],
                faceSeen: true
            ))
        }
        let endDeadline = ContinuousClock.now.advanced(by: .seconds(60))
        while liveEngine.approxUniqueFed < 29_998 && ContinuousClock.now < endDeadline {
            try? await Task.sleep(for: .milliseconds(5))
        }

        take.keyUp(at: 1_200.0)
        let tailHints = await take.hints(for: TakeHintsStretch(
            map: .contiguous((1_180 * sampleRate)..<(1_200 * sampleRate)),
            waitLimit: .seconds(5)
        ))
        XCTAssertEqual(tailHints?.isFinal, true)
        XCTAssertEqual(tailHints?.hasNonZeroValues, true)
        if let tailHints {
            let idx = tailHints.stepOffset * tailHints.dimension
            XCTAssertGreaterThanOrEqual(idx, 0)
            XCTAssertLessThan(idx, tailHints.values.count)
            XCTAssertEqual(tailHints.values[idx], 20.0)
            XCTAssertLessThanOrEqual(tailHints.totalStepCount, EyesHintsPolicy.liveRetainedFinalSteps + EyesHintsPolicy.liveRolloverPictures / 2 + 64)
        }
        XCTAssertGreaterThanOrEqual(liveEngine.beginCalls, 10)
        XCTAssertLessThanOrEqual(liveEngine.maxEpochFrames, EyesHintsPolicy.liveRolloverPictures + 64)
        take.end()
    }

    // MARK: - Learning

    func testEraseDuringInsertionWithholdsOnlyTheOldCameraLesson() async {
        let clock = ManualClock()
        let camera = ScriptedEyesCamera(mode: .normal(frames: 50, startOffset: 0, marker: 33))
        let inserter = RecordingInserter()
        let controller = DictationController(
            capture: ScriptedCapture(samples: voicedSamples(seconds: 2)),
            transcribe: { _ in throw AudioCaptureError.notRecording },
            transcribeSamples: { _ in Self.heard("a quiet take", seconds: 2, engineRun: 42) },
            inserter: inserter, overlay: SilentOverlay(), sounds: SilentSounds(),
            recoveryForegroundGrace: .seconds(20)
        )
        controller.encoderHints = {
            EyesTakeSource(
                config: self.validConfig(modelHintDim: 8),
                camera: camera,
                makeLiveEngine: { FakeEyesEngine(dimension: 8) },
                nowSeconds: { clock.now }, captureForLearning: true
            )
        }
        var learned: [DictationSessionID] = []
        controller.onTakeLandedForLearning = { learned.append($0.sessionID) }
        controller.onStateChange = { [weak controller] state in
            if state == .inserting { controller?.deleteTakesLeftForRecovery() }
        }
        for erased in [true, false] {
            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            await waitUntil { controller.state == .listening && camera.isActive }
            XCTAssertTrue(camera.isActive)
            guard let take = controller.currentSessionID else { return XCTFail("Missing capture") }
            clock.advance(by: 2)
            controller.stop()
            await waitUntil { controller.state == .idle }
            XCTAssertEqual(learned, erased ? [] : [take])
            controller.onStateChange = nil
        }
        XCTAssertEqual(inserter.inserted.count, 2)

        // An offset worker for the second take was already handed its payload.
        guard let session = learned.last else { return XCTFail("Missing fresh lesson") }
        let gate = Gate()
        let mayPersist = Task.detached {
            await gate.pass()
            return controller.mayLearnLips(from: session)
        }
        controller.invalidateLipLearning()
        await gate.open()
        let allowed = await mayPersist.value
        XCTAssertFalse(allowed)
    }

    func testLearningCaptureIsTakenBeforeEyesBuffersAreReleased() async {
        let clock = ManualClock()
        let cam = ScriptedEyesCamera(mode: .normal(frames: 50, startOffset: 0, marker: 33))
        let capture = ScriptedCapture(samples: voicedSamples(seconds: 2.0))
        let inserter = RecordingInserter()
        let learningPayloadBox = MeasurementBox<TakeLearningPayload>()

        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "file", audioDuration: 2, processingDuration: 0.01) },
            transcribeSamples: { _ in
                ASRResult(
                    text: "this is a quiet owner take",
                    words: [ASRResult.Word(text: "this", start: 0.1, end: 0.3, confidence: 0.99)],
                    audioDuration: 2,
                    processingDuration: 0.005,
                    usedSpeakerConditioning: true,
                    engineRun: 42
                )
            },
            inserter: inserter,
            overlay: SilentOverlay(),
            sounds: SilentSounds(),
            recoveryForegroundGrace: .seconds(20)
        )
        controller.encoderHints = {
            EyesTakeSource(
                config: self.validConfig(modelHintDim: 8),
                camera: cam,
                makeLiveEngine: { FakeEyesEngine(dimension: 8) },
                nowSeconds: { clock.now },
                captureForLearning: true
            )
        }
        controller.onTakeLandedForLearning = { payload in
            learningPayloadBox.set(payload)
        }

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await waitUntil { controller.state == .listening }
        try? await Task.sleep(for: .milliseconds(25))
        clock.advance(by: 2.0)
        controller.stop()
        await waitUntil { controller.state == .idle }

        XCTAssertEqual(inserter.inserted, ["This is a quiet owner take"])
        let payload = learningPayloadBox.get()
        XCTAssertNotNil(payload, "learningCapture must be taken before Eyes buffers are released")
        XCTAssertEqual(payload?.engineRun, 42)
        XCTAssertGreaterThan(payload?.eyesCapture.totalSteps ?? 0, 0)
        XCTAssertGreaterThan(payload?.eyesCapture.halfInputs.count ?? 0, 0)
        XCTAssertGreaterThan(payload?.eyesCapture.syncFrames.count ?? 0, 0)
    }

    /// The readers with a mouth know English alone. What the camera saw of a take in
    /// another alphabet still says how late its pictures come, and teaches the lips.
    func testATakeInAnotherAlphabetStillTeaches() async {
        for text in ["this is a quiet take", "это тихая запись"] {
            let clock = ManualClock()
            let camera = ScriptedEyesCamera(mode: .normal(frames: 50, startOffset: 0, marker: 33))
            let inserter = RecordingInserter()
            let controller = DictationController(
                capture: ScriptedCapture(samples: voicedSamples(seconds: 2)),
                transcribe: { _ in throw AudioCaptureError.notRecording },
                transcribeSamples: { _ in Self.heard(text, seconds: 2, engineRun: 42) },
                inserter: inserter, overlay: SilentOverlay(), sounds: SilentSounds(),
                recoveryForegroundGrace: .seconds(20)
            )
            controller.encoderHints = {
                EyesTakeSource(
                    config: self.validConfig(modelHintDim: 8),
                    camera: camera,
                    makeLiveEngine: { FakeEyesEngine(dimension: 8) },
                    nowSeconds: { clock.now }, captureForLearning: true
                )
            }
            var steps: [Int] = []
            controller.onTakeLandedForLearning = { steps.append($0.eyesCapture.totalSteps) }
            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            await waitUntil { controller.state == .listening && camera.isActive }
            clock.advance(by: 2)
            controller.stop()
            await waitUntil { controller.state == .idle }
            XCTAssertEqual(inserter.inserted.count, 1)
            XCTAssertEqual(steps.count, 1)
            XCTAssertGreaterThan(steps.first ?? 0, 0)
        }
    }

    /// A value that comes just as somebody begins to wait for it once left a timer
    /// that had never been activated, and that brought the app down.
    func testAValueThatComesWhileSomebodyBeginsToWaitIsHandedOver() async {
        for round in 0 ..< 20_000 {
            let latch = ReadyLatch<Int>()
            async let value = latch.wait(upTo: .seconds(5))
            DispatchQueue.global(qos: .userInteractive).async { latch.resolve(round) }
            let handed = await value
            XCTAssertEqual(handed, round)
        }
    }

    func testAValueThatNeverComesIsNotWaitedForLonger() async {
        let value = await ReadyLatch<Int>().wait(upTo: .milliseconds(2))
        XCTAssertNil(value)
    }

    // MARK: - Live ore_sync during key-hold (JOB-3 Commit 2)

    private final class FakeLiveMouthSync: LiveMouthSyncRunning, @unchecked Sendable {
        private let lock = NSLock()
        private let scoreToReturn: Double?
        private var _audioStarts: [Double] = []
        private var _heardAudioSamples = 0
        private var _heardSyncFrames = 0
        private var _finishCalls = 0
        private var _cancelCalls = 0

        init(score: Double?) { self.scoreToReturn = score }

        var audioStarts: [Double] { lock.withLock { _audioStarts } }
        var heardAudioSamples: Int { lock.withLock { _heardAudioSamples } }
        var heardSyncFrames: Int { lock.withLock { _heardSyncFrames } }
        var finishCalls: Int { lock.withLock { _finishCalls } }
        var cancelCalls: Int { lock.withLock { _cancelCalls } }

        func noteAudioStart(at monotonicSeconds: Double) {
            lock.withLock { _audioStarts.append(monotonicSeconds) }
        }

        func hearAudio(_ samples: [Float]) {
            lock.withLock { _heardAudioSamples += samples.count }
        }

        func hearSyncFrame(_ frame: EyesLearningCapture.SyncFrame) {
            lock.withLock { _heardSyncFrames += 1 }
        }

        func finish(samples: [Float], capture: EyesLearningCapture) async -> Double? {
            lock.withLock {
                _finishCalls += 1
                return scoreToReturn
            }
        }

        func cancel() {
            lock.withLock { _cancelCalls += 1 }
        }
    }

    func testLiveMouthSyncFeedsAudioAndFramesAndAnswersGuardWithoutBatchReplay() async {
        // 1. Emptied lips reading -> D's guard uses liveSync.finish (not batch mouthMatch).
        //    High match (7.0 >= 6.0) keeps plain words; low match (2.0 < 6.0) lets empty stand.
        for (score, expectedTexts) in [(7.0, [painter]), (2.0, [])] as [(Double, [String])] {
            let liveSync = FakeLiveMouthSync(score: score)
            let batchCalls = MeasurementBox<Int>()
            batchCalls.set(0)
            let cam = ScriptedEyesCamera(mode: .normal(frames: 50, startOffset: 0, marker: 42))
            let audio = voicedSamples(seconds: 2.0)
            let capture = ScriptedCapture(samples: audio)
            let inserter = RecordingInserter()
            var scene = Scene()
            scene.seconds = 2.0
            scene.lips = ""  // empties the take -> triggers D's guard
            let plainText = scene.plain
            let cleaner = CleanedTake(scene)

            let controller = DictationController(
                capture: capture,
                transcribe: { _ in throw AudioCaptureError.notRecording },
                transcribeSamples: { _ in Self.heard(plainText, seconds: 2.0, isLocked: true, engineRun: 1) },
                inserter: inserter, overlay: SilentOverlay(), sounds: SilentSounds(),
                recoveryForegroundGrace: .seconds(20)
            )
            controller.voiceCleaner = { VoiceCleanerSource { cleaner } }
            controller.encoderHints = {
                EyesTakeSource(
                    config: self.validConfig(keyUpWaitLimit: .seconds(2)),
                    camera: cam,
                    makeLiveEngine: { FakeEyesEngine(dimension: 8) },
                    captureForLearning: true,
                    captureSyncFramesForOffset: true,
                    isEnglish: { _ in true },
                    mouthMatch: { _, _ in
                        batchCalls.set((batchCalls.get() ?? 0) + 1)
                        return 99.0
                    },
                    makeLiveSync: { _, _ in liveSync }
                )
            }

            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            await waitUntil { controller.state == .listening }
            capture.emitLiveAudio(Array(audio.prefix(16_000)))
            capture.emitLiveAudio(Array(audio.dropFirst(16_000)))
            await waitUntil { liveSync.heardAudioSamples == audio.count && liveSync.heardSyncFrames >= 50 }
            controller.stop()
            await waitUntil { controller.state == .idle }

            XCTAssertEqual(inserter.inserted, expectedTexts)
            XCTAssertEqual(liveSync.finishCalls, 1, "D's guard must use live ore_sync runner")
            XCTAssertEqual(batchCalls.get(), 0, "batch mouthMatch must not replay whole take when liveSync ran")
            XCTAssertEqual(liveSync.cancelCalls, 1, "liveSync must be deterministically released on exit")
        }

        // 2. Non-empty lips reading -> guard never fires, liveSync is cancelled with zero leak.
        do {
            let liveSync = FakeLiveMouthSync(score: 7.0)
            let cam = ScriptedEyesCamera(mode: .normal(frames: 50, startOffset: 0, marker: 42))
            let audio = voicedSamples(seconds: 2.0)
            let capture = ScriptedCapture(samples: audio)
            let inserter = RecordingInserter()
            var scene = Scene()
            scene.seconds = 2.0
            let plainText = scene.plain
            let cleaner = CleanedTake(scene)

            let controller = DictationController(
                capture: capture,
                transcribe: { _ in throw AudioCaptureError.notRecording },
                transcribeSamples: { _ in Self.heard(plainText, seconds: 2.0, isLocked: true, engineRun: 1) },
                inserter: inserter, overlay: SilentOverlay(), sounds: SilentSounds(),
                recoveryForegroundGrace: .seconds(20)
            )
            controller.voiceCleaner = { VoiceCleanerSource { cleaner } }
            controller.encoderHints = {
                EyesTakeSource(
                    config: self.validConfig(keyUpWaitLimit: .seconds(2)),
                    camera: cam,
                    makeLiveEngine: { FakeEyesEngine(dimension: 8) },
                    captureForLearning: false,
                    captureSyncFramesForOffset: true,
                    isEnglish: { _ in true },
                    makeLiveSync: { _, _ in liveSync }
                )
            }

            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            await waitUntil { controller.state == .listening }
            capture.emitLiveAudio(Array(audio.prefix(8_000)))
            await waitUntil { liveSync.heardAudioSamples == 8_000 }
            controller.stop()
            await waitUntil { controller.state == .idle }

            XCTAssertEqual(inserter.inserted, [printer])
            XCTAssertEqual(liveSync.finishCalls, 0)
            XCTAssertEqual(liveSync.cancelCalls, 1)
        }

        // 3. Camera OFF -> zero live audio sink created, zero liveSync work.
        do {
            let audio = voicedSamples(seconds: 2.0)
            let capture = ScriptedCapture(samples: audio)
            let inserter = RecordingInserter()
            let controller = DictationController(
                capture: capture,
                transcribe: { _ in throw AudioCaptureError.notRecording },
                transcribeSamples: { _ in Self.heard("hello world", seconds: 2.0, isLocked: true, engineRun: 1) },
                inserter: inserter, overlay: SilentOverlay(), sounds: SilentSounds(),
                recoveryForegroundGrace: .seconds(20)
            )
            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            await waitUntil { controller.state == .listening }
            XCTAssertFalse(capture.hasLiveAudioSink, "camera off without cleaner/follower must install no live audio sink")
            controller.stop()
            await waitUntil { controller.state == .idle }
            XCTAssertEqual(inserter.inserted, ["Hello world"])
        }

        // 4. Cancelled mid-hold and sub-second take -> liveSync cancelled cleanly, zero hang.
        do {
            let liveSync = FakeLiveMouthSync(score: 7.0)
            let cam = ScriptedEyesCamera(mode: .normal(frames: 20, startOffset: 0, marker: 42))
            let audio = voicedSamples(seconds: 0.4)
            let capture = ScriptedCapture(samples: audio)
            let inserter = RecordingInserter()
            let controller = DictationController(
                capture: capture,
                transcribe: { _ in throw AudioCaptureError.notRecording },
                transcribeSamples: { _ in Self.heard("short", seconds: 0.4, isLocked: true, engineRun: 1) },
                inserter: inserter, overlay: SilentOverlay(), sounds: SilentSounds(),
                recoveryForegroundGrace: .seconds(20)
            )
            controller.encoderHints = {
                EyesTakeSource(
                    config: self.validConfig(keyUpWaitLimit: .seconds(2)),
                    camera: cam,
                    makeLiveEngine: { FakeEyesEngine(dimension: 8) },
                    captureSyncFramesForOffset: true,
                    makeLiveSync: { _, _ in liveSync }
                )
            }
            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            await waitUntil { controller.state == .listening }
            capture.emitLiveAudio(audio)
            controller.cancel()
            await waitUntil { controller.state == .idle }
            XCTAssertEqual(liveSync.cancelCalls, 1, "cancel() must tear down liveSync immediately")
            XCTAssertEqual(liveSync.finishCalls, 0)
        }
    }

    // MARK: - Hints and learning capture as an O(1) lookup after freeze (JOB-3 Commit 4)

    func testPrepareAfterFreezeMatchesUnpreparedBitIdenticallyAndHandlesEdgeCases() async throws {
        // 1. Compare prepared vs unprepared LiveEyesTakeHints -> exact bit-identical EncoderHints & EyesLearningCapture.
        let audio = voicedSamples(seconds: 4.0)
        let makeTake: (ManualClock) -> LiveEyesTakeHints = { clock in
            let cam = ScriptedEyesCamera(mode: .normal(frames: 100, startOffset: 0, marker: 42))
            let source = EyesTakeSource(
                config: self.validConfig(modelHintDim: 8, keyUpWaitLimit: .seconds(5)),
                camera: cam,
                makeLiveEngine: { FakeEyesEngine(dimension: 8) },
                nowSeconds: { clock.now },
                captureForLearning: true,
                captureSyncFramesForOffset: true
            )
            return LiveEyesTakeHints(sessionID: DictationSessionID(), source: source)
        }

        let clockA = ManualClock()
        let unprepared = makeTake(clockA)
        try? await Task.sleep(for: .milliseconds(30))
        unprepared.noteAudioStart(at: clockA.now)
        unprepared.keyUp(at: clockA.now + 4.0)
        let stretch = TakeHintsStretch(map: .contiguous(0..<audio.count), waitLimit: .seconds(5), samples: audio)
        let baselineHints = await unprepared.hints(for: stretch)
        let baselineCapture = await unprepared.learningCapture()
        unprepared.end()

        let clockB = ManualClock()
        let prepared = makeTake(clockB)
        try? await Task.sleep(for: .milliseconds(30))
        prepared.noteAudioStart(at: clockB.now)
        for p in stride(from: 0, to: audio.count - 800, by: 1_600) {
            prepared.hearAudio(Array(audio[p..<min(audio.count - 800, p + 1_600)]))
        }
        prepared.keyUp(at: clockB.now + 4.0)
        prepared.prepareAfterFreeze(samples: audio)
        // Simulate plain words running while Eyes resolves and prepares hints + capture.
        try? await Task.sleep(for: .milliseconds(40))
        let fastHints = await prepared.hints(for: stretch)
        let fastCapture = await prepared.learningCapture()
        prepared.end()

        XCTAssertNotNil(baselineHints)
        XCTAssertEqual(fastHints?.dimension, baselineHints?.dimension)
        XCTAssertEqual(fastHints?.stepOffset, baselineHints?.stepOffset)
        XCTAssertEqual(fastHints?.stepCount, baselineHints?.stepCount)
        XCTAssertEqual(fastHints?.values, baselineHints?.values)
        XCTAssertEqual(fastHints?.hasNonZeroValues, baselineHints?.hasNonZeroValues)
        XCTAssertEqual(fastCapture?.halfInputs, baselineCapture?.halfInputs)
        XCTAssertEqual(fastCapture?.syncFrames.count, baselineCapture?.syncFrames.count)
        XCTAssertEqual(fastCapture?.stepSeenMask, baselineCapture?.stepSeenMask)

        // 2. Late engine still respects strict keyUpWaitLimit (prepareAfterFreeze never extends or blocks waitLimit).
        do {
            let clock = ManualClock()
            let cam = ScriptedEyesCamera(mode: .normal(frames: 50, startOffset: 0, marker: 42))
            let source = EyesTakeSource(
                config: self.validConfig(modelHintDim: 8, keyUpWaitLimit: .milliseconds(5)),
                camera: cam,
                makeLiveEngine: { FakeEyesEngine(dimension: 8, delayFinish: .milliseconds(250)) },
                nowSeconds: { clock.now },
                captureForLearning: true
            )
            let take = LiveEyesTakeHints(sessionID: DictationSessionID(), source: source)
            try? await Task.sleep(for: .milliseconds(20))
            take.keyUp(at: clock.now + 2.0)
            take.prepareAfterFreeze(samples: Array(audio.prefix(32_000)))
            let res = await take.hints(for: TakeHintsStretch(
                map: .contiguous(0..<32_000), waitLimit: .milliseconds(5), samples: Array(audio.prefix(32_000))
            ))
            XCTAssertNil(res, "late Eyes must still return nil within keyUpWaitLimit")
            take.end()
        }

        // 3. Cancelled mid-prepare & sub-second & replaced-audio fallback -> no hang, exact result.
        do {
            let clock = ManualClock()
            let cam = ScriptedEyesCamera(mode: .normal(frames: 10, startOffset: 0, marker: 42))
            let source = EyesTakeSource(
                config: self.validConfig(modelHintDim: 8, keyUpWaitLimit: .seconds(2)),
                camera: cam,
                makeLiveEngine: { FakeEyesEngine(dimension: 8) },
                nowSeconds: { clock.now },
                captureForLearning: true
            )
            let short = Array(audio.prefix(6_400))  // 0.4 s
            let take = LiveEyesTakeHints(sessionID: DictationSessionID(), source: source)
            take.hearAudio(short)
            take.keyUp(at: clock.now + 0.4)
            take.prepareAfterFreeze(samples: short)
            take.end()
            let afterEnd = await take.hints(for: TakeHintsStretch(map: .contiguous(0..<short.count), waitLimit: .milliseconds(50), samples: short))
            XCTAssertNil(afterEnd, "ended take must return nil immediately")
        }
    }

    // MARK: - Key-up flush QoS override (JOB-3 Commit 5)

    /// Verifies that the key-up `ore_eyes_finish` flush submitted onto `liveQueue`
    /// runs with at least `.userInitiated` QoS (promoting any queued live feeds via
    /// GCD QoS override so key-up never stalls on E-cores), and still tears down
    /// cleanly on cancel or sub-second takes.
    func testKeyUpFlushRunsAtUserInitiatedQoSAndHandlesCancelSubSecond() async throws {
        let clock = ManualClock()
        let engine = FakeEyesEngine(dimension: 8)
        let cam = ScriptedEyesCamera(mode: .normal(frames: 50, startOffset: 0, marker: 42))
        let source = EyesTakeSource(
            config: validConfig(modelHintDim: 8, keyUpWaitLimit: .seconds(5)),
            camera: cam,
            makeLiveEngine: { engine },
            nowSeconds: { clock.now }
        )
        let take = LiveEyesTakeHints(sessionID: DictationSessionID(), source: source)
        try? await Task.sleep(for: .milliseconds(25))
        take.keyUp(at: clock.now + 2.0)
        let audio = voicedSamples(seconds: 2.0)
        let hints = await take.hints(for: TakeHintsStretch(
            map: .contiguous(0..<audio.count), waitLimit: .seconds(5), samples: audio
        ))
        XCTAssertNotNil(hints)
        XCTAssertEqual(engine.finishCalls, 1)
        #if os(macOS) || os(iOS)
        XCTAssertGreaterThanOrEqual(
            engine.lastFinishQoS,
            QOS_CLASS_USER_INITIATED.rawValue,
            "key-up Eyes flush must run at >= QOS_CLASS_USER_INITIATED"
        )
        #endif
        take.end()

        // Sub-second take followed immediately by cancel/end never hangs.
        let subEngine = FakeEyesEngine(dimension: 8)
        let subTake = LiveEyesTakeHints(
            sessionID: DictationSessionID(),
            source: EyesTakeSource(
                config: validConfig(modelHintDim: 8, keyUpWaitLimit: .milliseconds(50)),
                camera: ScriptedEyesCamera(mode: .normal(frames: 8, startOffset: 0, marker: 11)),
                makeLiveEngine: { subEngine },
                nowSeconds: { clock.now }
            )
        )
        subTake.keyUp(at: clock.now + 0.35)
        subTake.end()
        let subHints = await subTake.hints(for: TakeHintsStretch(
            map: .contiguous(0..<5_600), waitLimit: .milliseconds(50)
        ))
        XCTAssertNil(subHints)
    }

    // MARK: - Owner-alone doors-shut fast path in DictationController (JOB-3 Commit 6)

    /// When `voiceCleanerTake.isKnownNotToClean` is already true (both doors proved
    /// shut during plain words), DictationController skips waiting for post-words
    /// Eyes hints, settles the English helper immediately, and lands exact same text
    /// without invoking `cleaner.finish`.
    func testOwnerAloneDoorsShutFastPathSkipsHintsWaitAndSettlesHelperImmediately() async {
        var scene = Scene()
        scene.lips = nil
        scene.door = 0.65
        scene.knownNotToClean = true
        scene.helper = "We should call the painter tomorrow, and ask about the paper."
        // Slow Eyes engine would normally stall if DictationController waited on hints.
        scene.eyesAfter = .milliseconds(300)
        let landing = await land(scene)
        XCTAssertEqual(landing.texts, ["We should call the painter tomorrow, and ask about the paper."])
        XCTAssertEqual(landing.cleaned.count, 0, "owner-alone doors-shut take must skip cleaner.finish when helper answers")
    }
}

extension EncoderHintsControllerTests {
    /// Feed returns before the native worker finishes its frame.
    private final class InFlightEyes: EyesEngineRunning, @unchecked Sendable {
        let dimension = 256
        let fileSHA256: Data? = Data(count: 32)
        let fed = ReadyLatch<Bool>()
        let pictures = ReadyLatch<Bool>(), half = ReadyLatch<Bool>()
        private var busy = false  // accessed only on liveQueue
        func begin() -> Bool {
            if busy { XCTAssertFalse(Thread.isMainThread) }
            busy = false
            return true
        }
        func feed(pixels: [UInt8], seen: [UInt8], count: Int) -> Bool {
            busy = true
            fed.resolve(true)
            return true
        }
        func finish(maxSteps: Int) -> [Float]? { busy = false; return nil }
        func setCapturePictures(_ enabled: Bool) {
            if !enabled { pictures.resolve(busy) }
        }
        func setCaptureHalfInput(_ enabled: Bool) {
            if !enabled { half.resolve(busy) }
        }
    }

    func testCounselStopWhileNativeFrameIsPending() async {
        let camera = ScriptedEyesCamera(mode: .normal(frames: 12, startOffset: 0, marker: 8))
        let engine = InFlightEyes()
        let source = EyesTakeSource(
            config: validConfig(modelHintDim: 256), camera: camera, makeLiveEngine: { engine },
            nowSeconds: { 100 }, steadyFaceParameters: nil,
            englishHelper: .init(open: { _ in nil }, read: { _, _, _, _, _ in nil })
        )
        let take = source.startTake(session: DictationSessionID())
        let started = await engine.fed.wait(upTo: .seconds(2))
        XCTAssertEqual(started, true)
        take.end()
        for disabled in [engine.pictures, engine.half] {
            let busy = await disabled.wait(upTo: .seconds(2))
            XCTAssertEqual(busy, false)
        }
    }
}
