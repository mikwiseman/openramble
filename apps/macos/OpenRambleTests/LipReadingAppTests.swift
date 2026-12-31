import AVFoundation
import CoreVideo
import DictationCore
import LocalASR
import os
import XCTest

/// Mac app wiring tests for hidden lip reading (REVIEW-1 #5, #6, #7, #8, #9, #10)
/// and `LipCameraCapture` lifecycle guarantees (`REVIEW-of-LipCameraCapture`).
///
/// Runs completely offline with zero real camera, zero real model weights, and
/// zero disk/log writes of pictures, crops, or scores.
@MainActor
final class LipReadingAppTests: XCTestCase {
    private var harness: AppHarness!
    private let sampleRate = 16_000

    override func setUp() async throws {
        harness = try AppHarness()
    }

    override func tearDown() async throws {
        harness.tearDown()
    }

    // MARK: - Helpers

    private final class ManualClock: @unchecked Sendable {
        private let lock = NSLock()
        private var current: Double = 50.0
        var now: Double { lock.withLock { current } }
        func advance(by seconds: Double) { lock.withLock { current += seconds } }
    }

    private struct NoiseGen {
        private var state: UInt64 = 0x243F_6A88_85A3_08D3
        mutating func next() -> Float {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(Double(state >> 11) / Double(1 << 53) * 2.0 - 1.0)
        }
    }

    private func makeLoudSpeech(seconds: Double) -> [Float] {
        makeSpeech(seconds: seconds, loudRoom: true)
    }

    private func makeSpeech(seconds: Double, loudRoom: Bool) -> [Float] {
        let count = Int(seconds * Double(sampleRate))
        var out = [Float](repeating: 0, count: count)
        var rng = NoiseGen()
        for i in 0..<count {
            let t = Double(i) / Double(sampleRate)
            let phase = t.truncatingRemainder(dividingBy: 0.40)
            var s: Float = 0
            if phase < 0.25 {
                let env = Float(sin(Double.pi * phase / 0.25))
                let h = 0.50 * sin(2 * Double.pi * 145 * t)
                    + 0.30 * sin(2 * Double.pi * 290 * t)
                    + 0.20 * sin(2 * Double.pi * 435 * t)
                s = 0.45 * env * Float(h)
            }
            out[i] = s + (loudRoom ? 0.25 : 0.0005) * rng.next()
        }
        return out
    }

    private actor LipTestGate {
        private var opened = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func pass() async {
            if opened { return }
            await withCheckedContinuation { waiters.append($0) }
        }

        func open() {
            opened = true
            let pending = waiters
            waiters.removeAll()
            for cont in pending { cont.resume() }
        }
    }

    private func makeFakeModelFile() throws -> String {
        let url = harness.root.appending(path: "dev-flare-q8.gguf", directoryHint: .notDirectory)
        try Data([0x47, 0x47, 0x55, 0x46]).write(to: url)
        return url.path
    }

    private final class FakeLipCamera: LipCameraCapturing, @unchecked Sendable {
        enum Mode: Sendable {
            case noPermission
            case noFace
            case normal(delay: Double, duration: Double)
        }

        private final class Take: LipCameraTake, @unchecked Sendable {
            let sessionID: DictationSessionID
            let cuts: AsyncStream<LipCutFrame>
            private let continuation: AsyncStream<LipCutFrame>.Continuation
            private weak var owner: FakeLipCamera?

            init(sessionID: DictationSessionID, owner: FakeLipCamera) {
                self.sessionID = sessionID
                self.owner = owner
                let (s, c) = AsyncStream.makeStream(of: LipCutFrame.self)
                cuts = s
                continuation = c
            }

            func yieldCut(_ cut: LipCutFrame) {
                continuation.yield(cut)
            }

            func finish(audioEndTimestamp: Double) async -> LipCutTakeSnapshot {
                continuation.finish()
                return owner?.finish(session: sessionID, end: audioEndTimestamp) ?? .empty
            }

            func cancel() async {
                continuation.finish()
                owner?.cancel(session: sessionID)
            }
        }

        private let lock = NSLock()
        private var mode: Mode
        private var activeSession: DictationSessionID?
        private var activeStart: Double = 0
        private var _starts = 0
        private var _cancelAlls = 0
        private var _cancels = 0

        init(mode: Mode = .normal(delay: 0, duration: 2.0)) { self.mode = mode }

        var starts: Int { lock.withLock { _starts } }
        var cancelAlls: Int { lock.withLock { _cancelAlls } }
        var cancels: Int { lock.withLock { _cancels } }
        var isActive: Bool { lock.withLock { activeSession != nil } }

        func startCapture(session: DictationSessionID, audioStartTimestamp: Double) async -> (any LipCameraTake)? {
            let currentMode: Mode = lock.withLock {
                _starts += 1
                if case .noPermission = mode { return mode }
                activeSession = session
                activeStart = audioStartTimestamp
                return mode
            }
            if case .noPermission = currentMode { return nil }
            let take = Take(sessionID: session, owner: self)
            if case let .normal(delay, _) = currentMode {
                take.yieldCut(LipCutFrame(
                    timestampSeconds: audioStartTimestamp + delay,
                    lip: [UInt8](repeating: 42, count: LipCutFrame.pixelsPerCrop),
                    face: [UInt8](repeating: 42, count: LipCutFrame.pixelsPerCrop),
                    faceSeen: true
                ))
            }
            return take
        }

        private func finish(session: DictationSessionID, end: Double) -> LipCutTakeSnapshot {
            let (ok, start, currentMode): (Bool, Double, Mode) = lock.withLock {
                guard activeSession == session else { return (false, 0, mode) }
                let s = activeStart
                activeSession = nil
                return (true, s, mode)
            }
            guard ok else { return .empty }
            switch currentMode {
            case .noPermission:
                return .empty
            case .noFace:
                return LipCutTakeSnapshot(
                    cameraUID: "fake",
                    audioStartTimestamp: start,
                    audioEndTimestamp: end,
                    cuts: (0..<20).map { LipCutFrame.unseen(at: start + Double($0) / 25.0) }
                )
            case let .normal(delay, duration):
                let span = max(duration, max(0, end - start))
                var cuts: [LipCutFrame] = []
                var idx = 0
                while true {
                    let t = start + delay + Double(idx) / 25.0
                    if t >= start + span - 1e-9 { break }
                    cuts.append(LipCutFrame(
                        timestampSeconds: t,
                        lip: [UInt8](repeating: 42, count: LipCutFrame.pixelsPerCrop),
                        face: [UInt8](repeating: 42, count: LipCutFrame.pixelsPerCrop),
                        faceSeen: true
                    ))
                    idx += 1
                }
                return LipCutTakeSnapshot(
                    cameraUID: "fake",
                    audioStartTimestamp: start,
                    audioEndTimestamp: end,
                    cuts: cuts
                )
            }
        }

        private func cancel(session: DictationSessionID) {
            lock.withLock {
                _cancels += 1
                if activeSession == session { activeSession = nil }
            }
        }

        func cancelAll() {
            lock.withLock {
                _cancelAlls += 1
                activeSession = nil
            }
        }
    }

    private final class FakeJoiner: LipPieceJoining, @unchecked Sendable {
        private let lock = NSLock()
        private var handler: @Sendable (LipPieceJoinRequest) async throws -> LipPieceJoinResult?
        private var _calls = 0
        private var _isReadyCalls = 0
        private var _beginTakeCalls = 0
        private var _feedCutCalls = 0
        private var _requests: [LipPieceJoinRequest] = []
        private var _cancelledSessions: [DictationSessionID] = []

        init(handler: @escaping @Sendable (LipPieceJoinRequest) async throws -> LipPieceJoinResult?) {
            self.handler = handler
        }

        var calls: Int { lock.withLock { _calls } }
        var isReadyCalls: Int { lock.withLock { _isReadyCalls } }
        var beginTakeCalls: Int { lock.withLock { _beginTakeCalls } }
        var feedCutCalls: Int { lock.withLock { _feedCutCalls } }
        var requests: [LipPieceJoinRequest] { lock.withLock { _requests } }
        var cancelledSessions: [DictationSessionID] { lock.withLock { _cancelledSessions } }

        var isReady: Bool {
            lock.withLock {
                _isReadyCalls += 1
                return true
            }
        }

        func setHandler(_ handler: @escaping @Sendable (LipPieceJoinRequest) async throws -> LipPieceJoinResult?) {
            lock.withLock { self.handler = handler }
        }

        func beginTake(session: DictationSessionID, gridStart: Double) async {
            lock.withLock { _beginTakeCalls += 1 }
        }

        func feedCut(_ cut: LipCutFrame, session: DictationSessionID) async {
            lock.withLock { _feedCutCalls += 1 }
        }

        func cancelTake(session: DictationSessionID) async {
            lock.withLock { _cancelledSessions.append(session) }
        }

        func joinPiece(_ request: LipPieceJoinRequest) async throws -> LipPieceJoinResult? {
            let fn = lock.withLock { () -> @Sendable (LipPieceJoinRequest) async throws -> LipPieceJoinResult? in
                _calls += 1
                _requests.append(request)
                return handler
            }
            return try await fn(request)
        }
    }

    private final class FakeCameraBackend: LipCameraHardwareBackend, @unchecked Sendable {
        private let lock = NSLock()
        private var _authorized: Bool
        private var _failStart: Bool
        private var _startCount = 0
        private var _stopCount = 0
        private var _runningTokens: Set<Int> = []
        private var _delegate: (any AVCaptureVideoDataOutputSampleBufferDelegate)?
        var delegate: (any AVCaptureVideoDataOutputSampleBufferDelegate)? { lock.withLock { _delegate } }

        private let checking: @Sendable () -> Void
        private let gettingReady: @Sendable () -> Void

        init(
            authorized: Bool = true, failStart: Bool = false, checking: @escaping @Sendable () -> Void = {},
            gettingReady: @escaping @Sendable () -> Void = {}
        ) {
            self.checking = checking
            self.gettingReady = gettingReady
            self._authorized = authorized
            self._failStart = failStart
        }

        var startCount: Int { lock.withLock { _startCount } }
        var stopCount: Int { lock.withLock { _stopCount } }
        var isRunning: Bool { lock.withLock { !_runningTokens.isEmpty } }

        func setFailStart(_ value: Bool) { lock.withLock { _failStart = value } }

        func isAuthorized() -> Bool {
            checking()
            return lock.withLock { _authorized }
        }

        func startSession(
            delegate: any AVCaptureVideoDataOutputSampleBufferDelegate,
            queue: DispatchQueue,
            isWanted: () -> Bool
        ) -> (cameraUID: String, stop: @Sendable () -> Void)? {
            gettingReady()
            guard isWanted() else { return nil }
            let token: Int? = lock.withLock {
                _startCount += 1
                if _failStart { return nil }
                let id = _startCount
                _delegate = delegate
                _runningTokens.insert(id)
                return id
            }
            guard let token else { return nil }
            return (
                cameraUID: "fake-backend-cam-\(token)",
                stop: { [weak self] in
                    self?.stopToken(token)
                }
            )
        }

        private func stopToken(_ token: Int) {
            lock.withLock {
                if _runningTokens.remove(token) != nil {
                    _stopCount += 1
                }
            }
        }
    }

    private final class SpyPixelCutter: LipPixelBufferCutting, @unchecked Sendable {
        private let lock = NSLock()
        let seen: Bool
        private var _resetCount = 0

        init(seen: Bool = true) { self.seen = seen }
        var resetCount: Int { lock.withLock { _resetCount } }

        func resetTake() {
            lock.withLock { _resetCount += 1 }
        }

        func cutLips(in pixelBuffer: CVPixelBuffer, timestampSeconds: Double) -> LipCutFrame {
            guard seen else { return .unseen(at: timestampSeconds) }
            return LipCutFrame(
                timestampSeconds: timestampSeconds,
                lip: [UInt8](repeating: 99, count: LipCutFrame.pixelsPerCrop),
                face: [UInt8](repeating: 99, count: LipCutFrame.pixelsPerCrop),
                faceSeen: true
            )
        }
    }

    private func makeSyntheticGrayImage(width: Int = 640, height: Int = 480) -> GrayImage {
        var pixels = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                pixels[y * width + x] = UInt8((x * 3 + y * 5) & 0xFF)
            }
        }
        return GrayImage(width: width, height: height, pixels: pixels)
    }

    private func makeSyntheticDetection(
        centerX: Double = 320,
        centerY: Double = 220,
        faceWidth: Double = 200,
        mouthWidth: Double = 70,
        rollDegrees: Double = 0
    ) -> FaceDetection {
        let halfW = faceWidth * 0.5
        let rad = rollDegrees * Double.pi / 180.0
        let c = cos(rad)
        let s = sin(rad)
        func pt(_ dx: Double, _ dy: Double) -> Point2D {
            Point2D(x: centerX + c * dx - s * dy, y: centerY + s * dx + c * dy)
        }
        let halfMouth = mouthWidth * 0.5
        let raw = RawFaceLandmarks(
            boundingBox: Rect2D(x: centerX - halfW, y: centerY - halfW, width: faceWidth, height: faceWidth * 1.15),
            roll: rad,
            yaw: 0,
            pitch: 0,
            confidence: 0.99,
            leftEye: [pt(-halfW * 0.35, -halfW * 0.35)],
            rightEye: [pt(halfW * 0.35, -halfW * 0.35)],
            nose: [
                pt(0, -halfW * 0.15), pt(0, -halfW * 0.05),
                pt(-6, halfW * 0.10), pt(-3, halfW * 0.12), pt(0, halfW * 0.13),
                pt(3, halfW * 0.12), pt(6, halfW * 0.10),
            ],
            noseCrest: [pt(0, -halfW * 0.25), pt(0, -halfW * 0.15), pt(0, -halfW * 0.05), pt(0, halfW * 0.06)],
            outerLips: [
                pt(-halfMouth, halfW * 0.42),
                pt(0, halfW * 0.36),
                pt(halfMouth, halfW * 0.42),
                pt(0, halfW * 0.48),
            ],
            innerLips: [
                pt(-halfMouth * 0.8, halfW * 0.42),
                pt(0, halfW * 0.40),
                pt(halfMouth * 0.8, halfW * 0.42),
                pt(0, halfW * 0.44),
            ],
            faceContour: [
                pt(-halfW, 0),
                pt(0, halfW * 0.85),
                pt(halfW, 0),
            ]
        )
        return FaceDetection.from(raw: raw)!
    }

    private func makePixelBuffer() -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault, 64, 48, kCVPixelFormatType_32BGRA, nil, &pb
        )
        XCTAssertEqual(status, kCVReturnSuccess)
        return pb!
    }

    private func waitUntil(_ condition: @MainActor () async -> Bool) async throws {
        for _ in 0..<30_000 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTFail("timed out")
    }

    private func configureReadyApp(
        text: String = "um the bat sat",
        words: [ASRResult.Word]? = nil,
        duration: Double = 2.0,
        samples: [Float]? = nil,
        camera: FakeLipCamera,
        joiner: FakeJoiner,
        clock: ManualClock,
        switchOn: Bool = true,
        buildEnabled: Bool = true
    ) async throws -> AppState {
        try harness.installModelMarker()
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        if switchOn {
            let modelPath = try makeFakeModelFile()
            harness.defaults.set(true, forKey: AppState.lipReadingEnabledKey)
            harness.defaults.set(true, forKey: AppState.lipsWereAskedForKey)
            harness.defaults.set(modelPath, forKey: AppState.lipReadingModelPathKey)
        }
        harness.lipReadingBuildEnabled = buildEnabled
        harness.makeLipCameraOverride = { camera }
        harness.makeLipJoinerOverride = { _ in joiner }
        harness.lipReadingClockOverride = { clock.now }
        harness.transcription.text = text
        harness.transcription.words = words ?? text.split(separator: " ").enumerated().map {
            ASRResult.Word(text: String($1), start: Double($0) * 0.4 + 0.1, end: Double($0) * 0.4 + 0.38)
        }
        await harness.capture.setDuration(duration)
        await harness.capture.setBufferedSamples(samples ?? makeLoudSpeech(seconds: duration))
        let state = harness.makeState()
        if switchOn { (state.early, state.lipsMaySeeForTests) = (Self.aiming, true) }
        await state.refreshModelState()
        return state
    }

    /// What the lips need besides their switch.
    private static let aiming = EarlyAccess(isOn: true, choices: [Experiment.aimAtMe.id: true])

    private func dictate(
        _ state: AppState, clock: ManualClock, duration: Double = 2.0, hearing: [Float]? = nil
    ) async throws -> String? {
        let before = await harness.inserter.insertedTexts.count
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        if let hearing { await harness.capture.hear(hearing) }
        clock.advance(by: duration)
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle }
        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted.count, before + 1)
        return inserted.last
    }

    /// The film of a line comes out of the dictation's own camera, and only while lines are read.
    func testALessonOfTheLipsSeesWhatTheDictationSees() async throws {
        let state = try await configureReadyApp(
            camera: FakeLipCamera(), joiner: FakeJoiner { _ in nil }, clock: ManualClock(), switchOn: true
        )
        XCTAssertFalse(state.mayTeachLips, "nobody is offered one yet")
        XCTAssertFalse(try XCTUnwrap(state.lipReadingSource()).camera is LipLessonCamera)
        let lesson = try LipLesson(
            turn: 0, reader: "/reader", lips: XCTUnwrap(state.personalLips),
            surroundings: .init(look: { _ in nil }, rest: {}, start: { _ in throw CocoaError(.fileNoSuchFile) })
        )
        state.lipLesson = lesson
        XCTAssertTrue(state.needsTheMac, "a lesson of the voice stands still meanwhile")
        XCTAssertTrue(try XCTUnwrap(state.lipReadingSource()).camera is LipLessonCamera)
        state.leaveLipLesson()
        XCTAssertNil(state.lipLesson)
        XCTAssertFalse(state.needsTheMac)
        XCTAssertEqual(lesson.stage, .over(.left))
        XCTAssertFalse(try XCTUnwrap(state.lipReadingSource()).camera is LipLessonCamera)
    }

    /// The page of the lesson, with the cursor in it or in another app.
    private final class Page: ReadingPad {
        var isEditorFocused = true
    }

    private func readingLesson(knowsMouth: Bool = false) throws -> ReadingLesson {
        ReadingLesson(try XCTUnwrap(OneReading(known: nil)), knowsMouth: knowsMouth, surroundings: .init(
            voice: { _ in nil }, microphone: { nil }, measured: { voice, _ in voice }, keepVoice: { _, _ in true },
            keepWhisper: { _ in true }, lips: { _, _ in nil }, meetMouth: {}
        ))
    }

    /// One of the six lines only shows whose mouth it is, so the take doesn't wait for its reader.
    func testALineThatIsReadHasTheCameraAndNotTheReader() async throws {
        let state = try await configureReadyApp(
            camera: FakeLipCamera(), joiner: FakeJoiner { _ in nil }, clock: ManualClock(), switchOn: true
        )
        // Whether the MacBook aims doesn't matter for it.
        state.early.choices[Experiment.aimAtMe.id] = false
        XCTAssertNil(state.lipReadingSource())
        state.readingLesson = try readingLesson()
        harness.screenCameraPermission = .denied
        state.refreshScreenRecordingPermissions()
        XCTAssertTrue(state.isReadingLines)
        let page = Page()
        state.readingPad = page
        XCTAssertNil(state.lipReadingSource())
        harness.screenCameraPermission = .granted
        state.refreshScreenRecordingPermissions()
        let source = try XCTUnwrap(state.lipReadingSource())
        XCTAssertTrue(source.camera is LipLessonCamera)
        XCTAssertTrue(source.joiner is UnavailableLipPieceJoiner)
        page.isEditorFocused = false
        XCTAssertNil(state.lipReadingSource(), "the page is open, and the words go into another app")
        page.isEditorFocused = true
        XCTAssertNotNil(state.lipReadingSource())
        state.leaveReading()
        XCTAssertNil(state.readingLesson)
        XCTAssertNil(state.lipReadingSource())
    }

    /// While everyone is written it would light up in every dictation, and nobody would read those lips.
    func testTheCameraOpensForOnePersonOrForLinesThatAreRead() async throws {
        let camera = FakeLipCamera(mode: .normal(delay: 0, duration: 2.0)), clock = ManualClock()
        let state = try await configureReadyApp(text: "the bat sat", camera: camera, joiner: FakeJoiner { _ in nil }, clock: clock)
        state.lipsMaySeeForTests = nil
        let voice = ["mic": VoiceLockProfile(
            embedding: [Float](repeating: 1 / 16, count: VoiceLockGate.embeddingDimension),
            enrolledSeconds: 12, sampleCount: 3, enrolledDeviceUID: "mic"
        )]
        func isShut(_ why: String, line: UInt = #line) {
            XCTAssertNil(state.lipReadingSource(), why, line: line)
            XCTAssertNil(state.eyesTakeSource(), why, line: line)
        }
        XCTAssertTrue(state.isLipReadingSwitchActive)
        XCTAssertNotNil(state.lipReadingSource(), "nobody has to teach a voice for it")
        state.voiceLockProfiles = voice
        isShut("a voice is known, and everyone is written")
        _ = try await dictate(state, clock: clock)
        XCTAssertEqual(camera.starts, 0)

        // Whoever reads the lines is only about to teach their voice.
        state.voiceLockProfiles = [:]
        harness.screenCameraPermission = .granted
        state.refreshScreenRecordingPermissions()
        state.readingLesson = try readingLesson()
        isShut("a lesson whose page nobody sees")
        let page = Page()
        state.readingPad = page
        XCTAssertNotNil(state.lipReadingSource(), "lines are read")
        let before = camera.cancelAlls
        state.leaveReading()
        XCTAssertGreaterThan(camera.cancelAlls, before, "in the middle of a line, too")
        state.voiceLockProfiles = voice
        isShut("the page was left, and everyone is written")

        // The line before showed whose mouth it is, and the next one had begun with the camera.
        state.readingLesson = try readingLesson(knowsMouth: true)
        let line = DictationSessionID()
        state.practise(line, isForThePad: true)
        let begun = camera.cancelAlls
        state.practise(line, isForThePad: false)
        XCTAssertGreaterThan(camera.cancelAlls, begun, "they clicked into another app")
        let there = camera.cancelAlls
        state.practise(line, isForThePad: false)
        XCTAssertEqual(camera.cancelAlls, there, "what is said there is none of its lines")
        state.leaveReading()
        XCTAssertGreaterThan(camera.cancelAlls, there)

        state.voiceLockEnabled = true
        XCTAssertNotNil(state.lipReadingSource())
        harness.workspaceNotifications.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        isShut("nobody sits in front of a dark screen")
        harness.workspaceNotifications.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        XCTAssertNotNil(state.lipReadingSource())
        state.voiceLockEnabled = false
        isShut("everybody is written")
    }

    /// What was said into the page of the six lines is judged there, and nothing else is.
    func testALineThatIsReadReachesItsLesson() async throws {
        let clock = ManualClock()
        let state = try await configureReadyApp(
            text: "all of this was said by somebody else at the next table",
            camera: FakeLipCamera(), joiner: FakeJoiner { _ in nil }, clock: clock
        )
        let lesson = try readingLesson()
        state.readingLesson = lesson
        _ = try await dictate(state, clock: clock)
        XCTAssertNil(lesson.reading.last, "it was said into another app")

        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        state.practise(try XCTUnwrap(state.currentDictationSession), isForThePad: true)
        clock.advance(by: 2)
        harness.monitor.onRelease?()
        try await waitUntil { lesson.reading.last != nil }
        XCTAssertEqual(lesson.reading.last, .again(.otherWords))
    }

    /// It belongs to "Read my lips", for everybody who has turned that on. Nobody has to find another switch.
    func testWhereNobodyIsHeardTheLipsAreReadForEverybody() async throws {
        let state = harness.makeState()
        await state.refreshModelState()
        XCTAssertFalse(state.early.isOn)
        XCTAssertEqual(state.controller?.readsLipsWithoutASound?(), true)
    }

    /// A whisper that would wait for a click, and the lips where nothing aims, ask the network about one microphone.
    func testTheAppAsksTheNetworkAboutOneMicrophone() async throws {
        let opened = OSAllocatedUnfairLock(initialState: 0)
        harness.threeMicProvider = OreThreeMicProvider(isEnabled: { false }, keepers: OreKeeperLoader {
            opened.withLock { $0 += 1 }
            return nil
        })
        let state = harness.makeState()
        await state.refreshModelState()
        XCTAssertEqual(opened.withLock { $0 }, 0, "nobody has asked yet")
        let ask = try XCTUnwrap(state.controller?.signsOfOneMicrophone)
        let signs = await ask([Float](repeating: 0.01, count: 16_000))
        XCTAssertNil(signs, "this Mac has no file of the network")
        XCTAssertEqual(opened.withLock { $0 }, 1, "the question got there")
    }

    // MARK: - The camera's permission

    func testTheLipsAskForTheCameraOnceAndNeverDuringADictation() {
        XCTAssertEqual(LipsCamera(.granted, isDictating: true), .ready)
        XCTAssertEqual(LipsCamera(.notDetermined, isDictating: false), .ask)
        XCTAssertEqual(LipsCamera(.notDetermined, isDictating: true), .askLater)
        for refused in [Permissions.CaptureState.denied, .restricted] {
            XCTAssertEqual(LipsCamera(refused, isDictating: false), .refused)
        }
    }

    func testMacOSIsAskedForTheCameraWhenTheSwitchIsOnAndTheAnswerIsOpen() async throws {
        harness.screenCameraPermission = .notDetermined
        let state = try await stateForThePermission()
        try await waitUntil { state.screenCameraPermission == .granted }
        XCTAssertEqual(harness.cameraRequests, 1)
        XCTAssertFalse(state.lacksLipsCamera)
        state.askForLipsCamera()
        XCTAssertEqual(harness.cameraRequests, 1, "it has been answered")
    }

    func testTwoReasonsToAskAreOneQuestion() async throws {
        harness.screenCameraPermission = .notDetermined
        let state = try await stateForThePermission(switchOn: false)
        state.readsMyLips = true
        state.askForLipsCamera()
        try await waitUntil { state.screenCameraPermission == .granted }
        XCTAssertEqual(harness.cameraRequests, 1)
    }

    func testARefusedCameraIsSaidAndNotAskedForAgain() async throws {
        harness.screenCameraPermission = .notDetermined
        harness.cameraAnswer = .denied
        let state = try await stateForThePermission()
        try await waitUntil { state.lacksLipsCamera }
        state.askForLipsCamera()
        XCTAssertEqual(harness.cameraRequests, 1)
        // Allowed in the system's settings since.
        harness.screenCameraPermission = .granted
        state.refreshScreenRecordingPermissions()
        XCTAssertFalse(state.lacksLipsCamera)
    }

    func testNobodyIsAskedWithTheSwitchOff() async throws {
        harness.screenCameraPermission = .notDetermined
        let state = try await stateForThePermission(switchOn: false)
        XCTAssertTrue(state.isEngineReady)
        state.askForLipsCamera()
        XCTAssertEqual(harness.cameraRequests, 0)
        XCTAssertFalse(state.lacksLipsCamera)

        state.readsMyLips = true
        try await waitUntil { state.screenCameraPermission == .granted }
        XCTAssertEqual(harness.cameraRequests, 1, "switching it on asks")
    }

    private func stateForThePermission(switchOn: Bool = true) async throws -> AppState {
        try await configureReadyApp(
            camera: FakeLipCamera(), joiner: FakeJoiner { LipPieceJoinResult(joinedText: $0.todayText) },
            clock: ManualClock(), switchOn: switchOn
        )
    }

    // MARK: - Switch off & Release build: zero work, zero memory, zero TCC

    func testSwitchOffDoesNothingAllocatesNothingAndReturnsTodayText() async throws {
        let clock = ManualClock()
        let cameraFactoryCalls = CallLog()
        let joinerFactoryCalls = CallLog()
        try harness.installModelMarker()
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        harness.makeLipCameraOverride = {
            cameraFactoryCalls.record("camera")
            return FakeLipCamera()
        }
        harness.makeLipJoinerOverride = { _ in
            joinerFactoryCalls.record("joiner")
            return FakeJoiner { _ in LipPieceJoinResult(joinedText: "override") }
        }
        harness.transcription.text = "the bat sat"
        await harness.capture.setBufferedSamples(makeLoudSpeech(seconds: 2.0))
        let state = harness.makeState()
        await state.refreshModelState()

        XCTAssertNil(state.lipReadingSource())
        let pasted = try await dictate(state, clock: clock)
        XCTAssertEqual(pasted, "The bat sat")
        XCTAssertEqual(cameraFactoryCalls.entries, [], "switch off must never create camera")
        XCTAssertEqual(joinerFactoryCalls.entries, [], "switch off must never create joiner")
        XCTAssertNil(state.lipCameraStorage)
        XCTAssertNil(state.lipJoinerStorage)
        XCTAssertNil(state.lipTakeCoordinatorStorage)
    }

    /// The lip reader is one file: with it the row is there, without it neither row nor camera.
    func testTheLipReadersFileBringsAndTakesTheRow() async throws {
        let state = try await configureReadyApp(
            camera: FakeLipCamera(), joiner: FakeJoiner { _ in nil }, clock: ManualClock(), switchOn: false
        )
        XCTAssertFalse(state.showsReadsMyLipsSetting)

        let file = try AppPaths(root: harness.root).models()
            .appending(path: AppState.lipReaderFile, directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("GGUF".utf8).write(to: file)
        XCTAssertTrue(state.showsReadsMyLipsSetting)
        XCTAssertNil(state.lipReadingSource(), "off until somebody switches it on")

        harness.defaults.set(true, forKey: AppState.lipReadingEnabledKey)
        harness.defaults.set(true, forKey: AppState.lipsWereAskedForKey)
        state.early.choices[Experiment.aimAtMe.id] = false
        XCTAssertNil(state.lipReadingSource(), "nor while the MacBook doesn't aim")
        state.early = EarlyAccess(choices: [Experiment.aimAtMe.id: true])
        XCTAssertEqual(state.lipReadingSource()?.config.developerModelPath, EarlyAccess.isOffered ? file.path : nil, "also without a taught voice")
        XCTAssertFalse(state.lipsNeedVoiceLock)
        state.voiceLockProfiles = ["mic": VoiceLockProfile(
            embedding: [Float](repeating: 1 / 16, count: VoiceLockGate.embeddingDimension),
            enrolledSeconds: 12, sampleCount: 3, enrolledDeviceUID: "mic"
        )]
        XCTAssertNil(state.lipReadingSource(), "nor while everyone is written, though a voice is known")
        XCTAssertNil(state.eyesTakeSource())
        XCTAssertEqual(state.missingLips, ReadsMyLipsCopy.missing(HearsChoice.onlyMe.title()))
        XCTAssertTrue(state.lipsNeedVoiceLock)
        state.voiceLockEnabled = true
        XCTAssertEqual(state.lipReadingSource()?.config.developerModelPath, EarlyAccess.isOffered ? file.path : nil)

        try FileManager.default.removeItem(at: file)
        XCTAssertNil(state.lipReadingSource())
    }

    /// The row says then that the aiming is missing. The camera's light must not say anything else.
    func testWithoutTheAimingNoCameraOpens() async throws {
        let clock = ManualClock()
        let camera = FakeLipCamera(mode: .normal(delay: 0, duration: 2.0))
        let joiner = FakeJoiner { LipPieceJoinResult(joinedText: $0.todayText.replacingOccurrences(of: "bat", with: "cat")) }
        let state = try await configureReadyApp(text: "the bat sat", camera: camera, joiner: joiner, clock: clock)
        let without = EarlyAccess(isOn: true, choices: [Experiment.aimAtMe.id: false])
        for early in [without, EarlyAccess(isOn: false, choices: without.choices)] {
            state.early = early
            XCTAssertNil(state.lipReadingSource())
            let pasted = try await dictate(state, clock: clock)
            XCTAssertEqual(pasted, "The bat sat")
            XCTAssertEqual(camera.starts, 0)
            XCTAssertEqual(joiner.calls, 0)
        }
        state.early = Self.aiming
        let withLips = try await dictate(state, clock: clock)
        XCTAssertEqual(withLips, "The cat sat")
        XCTAssertEqual(camera.starts, 1)
    }

    /// With camera access denied, no lip take starts and a single-microphone sentence with a
    /// small whisper score is not routed to the English model to be replaced by length.
    func testWithoutCameraPermissionNoCameraOpensAndOneMicrophoneStaysUntouched() async throws {
        let clock = ManualClock()
        let camera = FakeLipCamera(mode: .noPermission)
        let joiner = FakeJoiner { _ in nil }
        let state = try await configureReadyApp(text: "the bat sat", camera: camera, joiner: joiner, clock: clock)
        state.lipsMaySeeForTests = nil
        XCTAssertNotNil(state.lipReadingSource())
        let controller = try XCTUnwrap(state.controller)
        let signsAsked = OSAllocatedUnfairLock(initialState: 0)
        controller.signsOfOneMicrophone = { _ in
            signsAsked.withLock { $0 += 1 }
            return AimSigns([0.11, 0, 0.89, 0, 0, 0])
        }
        controller.secondEar = {
            var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
            ear.sureEnglish = { _ in
                ["wrong", "english", "words"].map { TwoReaders.Word(text: $0, certainty: 0.99, start: 0, end: 0.3) }
            }
            return ear
        }

        for denied in [Permissions.CaptureState.denied, .restricted, .notDetermined] {
            harness.screenCameraPermission = denied
            XCTAssertNil(state.lipReadingSource(), "\(denied)")
            let pasted = try await dictate(state, clock: clock)
            XCTAssertEqual(pasted, "The bat sat", "\(denied)")
            XCTAssertEqual(camera.starts, 0, "\(denied)")
            XCTAssertEqual(signsAsked.withLock { $0 }, 0, "\(denied)")
        }

        harness.screenCameraPermission = .granted
        XCTAssertNotNil(state.lipReadingSource())
    }

    /// A busy Mac writes a whisper without the lips, and the row says so until they are in time again.
    func testTheRowKnowsThatTheLipsWereLate() async throws {
        let state = try await configureReadyApp(
            camera: FakeLipCamera(), joiner: FakeJoiner { _ in nil }, clock: ManualClock(), switchOn: true
        )
        XCTAssertFalse(state.lipsWereLate)
        state.controller?.onLips?(false)
        XCTAssertTrue(state.lipsWereLate)
        state.controller?.onLips?(true)
        XCTAssertFalse(state.lipsWereLate)
        state.controller?.onLips?(false)
        state.readsMyLips = false
        XCTAssertFalse(state.lipsWereLate)
        for language in AppLanguage.allCases where language != .english {
            XCTAssertNotEqual(ReadsMyLipsCopy.tooBusy(language: language), ReadsMyLipsCopy.tooBusy(language: .english), "\(language)")
        }
    }

    func testReleaseBuildIgnoresHiddenSwitchAndDoesZeroWork() async throws {
        let clock = ManualClock()
        let cameraFactoryCalls = CallLog()
        let joinerFactoryCalls = CallLog()
        try harness.installModelMarker()
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        // Even with defaults manually flipped on by a developer, Release build ignores them.
        let modelPath = try makeFakeModelFile()
        harness.defaults.set(true, forKey: AppState.lipReadingEnabledKey)
        harness.defaults.set(true, forKey: AppState.lipsWereAskedForKey)
        harness.defaults.set(modelPath, forKey: AppState.lipReadingModelPathKey)
        harness.lipReadingBuildEnabled = false
        harness.makeLipCameraOverride = {
            cameraFactoryCalls.record("camera")
            return FakeLipCamera()
        }
        harness.makeLipJoinerOverride = { _ in
            joinerFactoryCalls.record("joiner")
            return FakeJoiner { _ in LipPieceJoinResult(joinedText: "override") }
        }
        harness.transcription.text = "the bat sat"
        await harness.capture.setBufferedSamples(makeLoudSpeech(seconds: 2.0))
        let state = harness.makeState()
        await state.refreshModelState()

        XCTAssertNil(state.lipReadingSource())
        harness.keyboardNotifications.post(name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        harness.keyboardNotifications.post(name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
        let pasted = try await dictate(state, clock: clock)
        XCTAssertEqual(pasted, "The bat sat")
        XCTAssertEqual(cameraFactoryCalls.entries, [])
        XCTAssertEqual(joinerFactoryCalls.entries, [])
        XCTAssertNil(state.lipCameraStorage)
        XCTAssertNil(state.lipTakeCoordinatorStorage)
    }

    // MARK: - AppState end-to-end wiring + TextPipeline parity + Zero disk/log leakage

    func testAppStateWiresLipsThroughSameTextPipelineAndWritesNoPicturesCropsOrScoresToDisk() async throws {
        let clock = ManualClock()
        let camera = FakeLipCamera(mode: .normal(delay: 0, duration: 2.0))
        let joiner = FakeJoiner { req in
            LipPieceJoinResult(joinedText: req.todayText.replacingOccurrences(of: "bat", with: "cat"))
        }
        // With "um" still present, all four words reach the language detector. macOS can guess German.
        let transcript = "um the bat sat"
        harness.lipReadingLanguageDetectorOverride = { $0 == transcript }
        let state = try await configureReadyApp(
            text: transcript,
            camera: camera,
            joiner: joiner,
            clock: clock
        )
        state.addReplacement(spoken: "cat", written: "SuperCat")

        let filesBefore = Set(allFiles(under: harness.root))
        let pasted = try await dictate(state, clock: clock)
        XCTAssertEqual(pasted, "The SuperCat sat")
        XCTAssertEqual(camera.starts, 1)
        XCTAssertEqual(joiner.calls, 1)
        XCTAssertEqual(joiner.requests.first?.todayText, transcript)

        // Verify zero picture, crop, or score files were written to disk or support logs.
        let newFiles = Set(allFiles(under: harness.root)).subtracting(filesBefore)
        for url in newFiles {
            let name = url.lastPathComponent.lowercased()
            XCTAssertFalse(name.hasSuffix(".png") || name.hasSuffix(".jpg") || name.hasSuffix(".yuv") || name.contains("crop") || name.contains("lip"), "unexpected file on disk: \(url.path)")
            if name.hasSuffix(".jsonl"),
               let data = FileManager.default.contents(atPath: url.path),
               let text = String(data: data, encoding: .utf8) {
                XCTAssertFalse(text.contains("voiceOverRoomDB"))
                XCTAssertFalse(text.contains("voicing"))
                XCTAssertFalse(text.contains("lipScore"))
                XCTAssertFalse(text.contains("faceSeen"))
            }
        }
    }

    func testAppStateCyrillicTextReturnsTodayTextUnchanged() async throws {
        let clock = ManualClock()
        let camera = FakeLipCamera(mode: .normal(delay: 0, duration: 2.0))
        let joiner = FakeJoiner { _ in LipPieceJoinResult(joinedText: "english words") }
        let state = try await configureReadyApp(
            text: "привет мир",
            camera: camera,
            joiner: joiner,
            clock: clock
        )
        let pasted = try await dictate(state, clock: clock)
        XCTAssertEqual(pasted, "Привет мир")
        XCTAssertEqual(joiner.calls, 0)
    }

    func testAppStateQuietTakeNeverCallsIsReadyOrTouchesJoiner() async throws {
        let clock = ManualClock()
        let camera = FakeLipCamera(mode: .normal(delay: 0, duration: 2.0))
        let joiner = FakeJoiner { _ in LipPieceJoinResult(joinedText: "should never run") }
        let quiet = makeSpeech(seconds: 2.0, loudRoom: false)
        let state = try await configureReadyApp(
            text: "the bat sat",
            samples: quiet,
            camera: camera,
            joiner: joiner,
            clock: clock
        )

        let pasted = try await dictate(state, clock: clock, hearing: quiet)
        XCTAssertEqual(pasted, "The bat sat")
        XCTAssertEqual(joiner.isReadyCalls, 0, "quiet take must never call isReady or load reader")
        XCTAssertEqual(joiner.beginTakeCalls, 0)
        XCTAssertEqual(joiner.feedCutCalls, 0)
        XCTAssertEqual(joiner.calls, 0)
        XCTAssertEqual(joiner.cancelledSessions, [])
    }

    func testAppStateFeedsPicturesWhileKeyIsHeldAndWiresRealJoinerForLocalTranscriber() async throws {
        // 1. In a loud room, cuts reach the joiner while the key is still held.
        let clock = ManualClock()
        let camera = FakeLipCamera(mode: .normal(delay: 0, duration: 2.0))
        let joiner = FakeJoiner { req in
            LipPieceJoinResult(joinedText: req.todayText.replacingOccurrences(of: "bat", with: "cat"))
        }
        let state = try await configureReadyApp(
            text: "the bat sat",
            camera: camera,
            joiner: joiner,
            clock: clock
        )

        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        XCTAssertEqual(joiner.beginTakeCalls, 0, "nobody knows yet whether the room is loud")
        await harness.capture.hear(makeLoudSpeech(seconds: 2.0))
        try await waitUntil { joiner.beginTakeCalls == 1 && joiner.feedCutCalls >= 1 }
        XCTAssertEqual(joiner.calls, 0, "joinPiece runs only after key release")

        clock.advance(by: 2.0)
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle }
        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted.last, "The cat sat")
        XCTAssertEqual(joiner.calls, 1)

        // 2. Without a test override, resolvedLipJoiner wires OreLipPieceJoiner when
        //    AppState owns a real LocalTranscriber, and stays unloaded while switch is off.
        let realHarness = try AppHarness()
        defer { realHarness.tearDown() }
        try realHarness.installModelMarker()
        realHarness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        let modelURL = realHarness.root.appending(path: "dev-flare-q8.gguf", directoryHint: .notDirectory)
        try Data([0x47, 0x47, 0x55, 0x46]).write(to: modelURL)
        realHarness.defaults.set(true, forKey: AppState.lipReadingEnabledKey)
        realHarness.defaults.set(true, forKey: AppState.lipsWereAskedForKey)
        realHarness.defaults.set(modelURL.path, forKey: AppState.lipReadingModelPathKey)
        realHarness.lipReadingBuildEnabled = true
        realHarness.recognizer = LocalTranscriber(engine: OreAdapter(threadCount: 1, gpuEnabled: false))
        realHarness.makeLipCameraOverride = { FakeLipCamera() }
        let realState = realHarness.makeState()
        (realState.early, realState.lipsMaySeeForTests) = (Self.aiming, true)

        let source = try XCTUnwrap(realState.lipReadingSource())
        XCTAssertFalse(source.joiner is UnavailableLipPieceJoiner)
        XCTAssertTrue(source.joiner is any LipPieceJoinerResting)
        // Ear model is not prepared yet -> isReady returns false cleanly without loading lip weights.
        let readyBeforePrepare = await source.joiner.isReady
        XCTAssertFalse(readyBeforePrepare)
        realState.stopLipCameraForTermination()
    }

    /// The lips rest while Ramble writes everybody: the camera would look at one mouth for
    /// the words of a whole room.
    func testSourceSeesVoiceLockThatIsTurnedAfterTheKeyDown() async throws {
        let state = try await configureReadyApp(
            camera: FakeLipCamera(), joiner: FakeJoiner { _ in nil }, clock: ManualClock()
        )
        state.lipsMaySeeForTests = nil
        state.voiceLockProfiles = ["mic": VoiceLockProfile(
            embedding: [Float](repeating: 1 / 16, count: VoiceLockGate.embeddingDimension),
            enrolledSeconds: 12, sampleCount: 3, enrolledDeviceUID: "mic"
        )]
        XCTAssertNil(state.lipReadingSource(), "with “Everyone” the camera stays shut")
        state.voiceLockEnabled = true
        let source = try XCTUnwrap(state.lipReadingSource())
        XCTAssertTrue(source.isVoiceLockOn())
        state.voiceLockEnabled = false
        XCTAssertFalse(source.isVoiceLockOn())
        state.voiceLockEnabled = true
        XCTAssertTrue(source.isVoiceLockOn())
    }

    func testAppStateSecondTakeNeverWaitsBehindWedgedFirstTake() async throws {
        let clock = ManualClock()
        let camera = FakeLipCamera(mode: .normal(delay: 0, duration: 2.0))
        let take1Gate = LipTestGate()
        let joiner = FakeJoiner { _ in
            await take1Gate.pass()
            return LipPieceJoinResult(joinedText: "the cat sat")
        }
        let state = try await configureReadyApp(
            text: "the bat sat",
            camera: camera,
            joiner: joiner,
            clock: clock
        )

        // Take 1 blocks inside joiner on take1Gate.
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        clock.advance(by: 2.0)
        harness.monitor.onRelease?()
        try await waitUntil { joiner.calls == 1 }
        let take1Session = joiner.requests[0].sessionID

        // Press again immediately for Take 2 while Take 1 is blocked.
        joiner.setHandler { req in
            LipPieceJoinResult(joinedText: req.todayText.replacingOccurrences(of: "bat", with: "hat"))
        }
        harness.monitor.onPress?()
        try await waitUntil {
            let opened = await harness.capture.startCount
            return camera.starts == 2 && opened == 2
        }
        clock.advance(by: 2.0)
        harness.monitor.onRelease?()

        // Both takes must finish and paste WITHOUT opening take1Gate.
        try await waitUntil {
            let count = await harness.inserter.insertedTexts.count
            return state.dictationState == .idle && count == 2
        }
        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted, ["The bat sat", "The hat sat"])
        XCTAssertEqual(joiner.requests.count, 2)
        XCTAssertLessThan(take1Session, joiner.requests[1].sessionID)
        try await waitUntil { joiner.cancelledSessions.contains(take1Session) }

        await take1Gate.open()
    }

    // MARK: - Camera shutdown on lock, sleep, user switch, recording start, quit

    func testCameraStopsOnScreenLockSleepUserSwitchRecordingStartAndQuit() async throws {
        let clock = ManualClock()
        let camera = FakeLipCamera(mode: .normal(delay: 0, duration: 2.0))
        let joiner = FakeJoiner { req in LipPieceJoinResult(joinedText: req.todayText) }
        let state = try await configureReadyApp(camera: camera, joiner: joiner, clock: clock)

        // 1. Screen lock (`com.apple.screenIsLocked`)
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening && camera.isActive }
        let beforeLock = camera.cancelAlls
        harness.keyboardNotifications.post(name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        try await waitUntil { camera.cancelAlls > beforeLock && !camera.isActive }
        try await waitUntil { state.dictationState == .idle }
        harness.keyboardNotifications.post(name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)

        // 2. Display sleep (`screensDidSleepNotification`)
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening && camera.isActive }
        let beforeDisplaySleep = camera.cancelAlls
        harness.workspaceNotifications.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        try await waitUntil { camera.cancelAlls > beforeDisplaySleep && !camera.isActive }
        state.controller?.cancel()
        try await waitUntil { state.dictationState == .idle }
        // A press that waited in line until the displays slept: dictation goes on, without the camera.
        let startsBefore = camera.starts
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        state.controller?.cancel()
        try await waitUntil { state.dictationState == .idle }
        XCTAssertEqual(camera.starts, startsBefore)
        harness.workspaceNotifications.post(name: NSWorkspace.screensDidWakeNotification, object: nil)

        // 3. Mac sleep (`willSleepNotification`)
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening && camera.isActive }
        let beforeSleep = camera.cancelAlls
        harness.workspaceNotifications.post(name: NSWorkspace.willSleepNotification, object: nil)
        try await waitUntil { camera.cancelAlls > beforeSleep && !camera.isActive }
        try await waitUntil { state.dictationState == .idle }
        // Until it wakes, no key starts a take.
        harness.workspaceNotifications.post(name: NSWorkspace.didWakeNotification, object: nil)

        // 4. User switch (`sessionDidResignActiveNotification`)
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening && camera.isActive }
        let beforeSwitch = camera.cancelAlls
        harness.workspaceNotifications.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        try await waitUntil { camera.cancelAlls > beforeSwitch && !camera.isActive }
        try await waitUntil { state.dictationState == .idle }
        harness.workspaceNotifications.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)

        // 5. Audio recording starts (`startRecording`)
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening && camera.isActive }
        let beforeRecord = camera.cancelAlls
        state.startRecording(includingSystemAudio: false)
        XCTAssertGreaterThan(camera.cancelAlls, beforeRecord)
        XCTAssertFalse(camera.isActive)
        state.controller?.cancel()
        try await waitUntil { state.dictationState == .idle }

        // 6. App quit (`stopLipCameraForTermination`)
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening && camera.isActive }
        let beforeQuit = camera.cancelAlls
        state.stopLipCameraForTermination()
        XCTAssertGreaterThan(camera.cancelAlls, beforeQuit)
        XCTAssertFalse(camera.isActive)
    }

    // MARK: - LipCameraCapture direct unit tests (REVIEW-of-LipCameraCapture fixes)

    func testLipCameraCaptureLateFinishOfTake1NeverStopsTake2() async {
        let backend = FakeCameraBackend(authorized: true)
        let camera = LipCameraCapture(cutter: SpyPixelCutter(seen: true), backend: backend)

        let session1 = DictationSessionID()
        let take1 = await camera.startCapture(session: session1, audioStartTimestamp: 1.0)
        camera.drainCameraQueueForTesting()
        XCTAssertNotNil(take1)
        XCTAssertTrue(backend.isRunning)

        // Session 2 starts before session 1's late finish arrives.
        let session2 = DictationSessionID()
        let take2 = await camera.startCapture(session: session2, audioStartTimestamp: 2.0)
        camera.drainCameraQueueForTesting()
        XCTAssertNotNil(take2)
        XCTAssertTrue(backend.isRunning)

        // Late finish AND late cancel of session 1 must return empty AND must NOT stop session 2!
        let stopsBeforeStale = backend.stopCount
        let staleSnapshot = await take1?.finish(audioEndTimestamp: 1.5)
        await take1?.cancel()
        camera.drainCameraQueueForTesting()
        XCTAssertEqual(staleSnapshot, .empty)
        XCTAssertTrue(backend.isRunning, "late finish/cancel of take 1 must never stop take 2")
        XCTAssertEqual(backend.stopCount, stopsBeforeStale)

        // Delivering a frame still records into session 2.
        let pb = makePixelBuffer()
        camera.processPixelBuffer(pb, timestampSeconds: 2.1)
        let snap2 = await take2?.finish(audioEndTimestamp: 2.5)
        camera.drainCameraQueueForTesting()
        XCTAssertEqual(snap2?.cuts.count, 1)
        XCTAssertFalse(backend.isRunning)
        XCTAssertEqual(backend.stopCount, stopsBeforeStale + 1)

        // NoOpLipCameraCapture never starts a take.
        let noop = NoOpLipCameraCapture()
        let noopTake = await noop.startCapture(session: DictationSessionID(), audioStartTimestamp: 0)
        XCTAssertNil(noopTake)
        noop.cancelAll()
    }

    func testCancelDuringAuthorizationCannotStartHardwareAfterwards() async {
        let entered = DispatchSemaphore(value: 0), resume = DispatchSemaphore(value: 0)
        let backend = FakeCameraBackend(checking: {
            entered.signal()
            _ = resume.wait(timeout: .now() + 5)
        })
        let camera = LipCameraCapture(cutter: SpyPixelCutter(), backend: backend)
        let take = await camera.startCapture(session: DictationSessionID(), audioStartTimestamp: 0)
        XCTAssertEqual(entered.wait(timeout: .now() + 2), .success)
        camera.cancelAll()
        resume.signal()
        camera.drainCameraQueueForTesting()
        XCTAssertEqual(backend.startCount, 0)
        XCTAssertFalse(backend.isRunning)
        await take?.cancel()

        resume.signal()
        let next = await camera.startCapture(session: DictationSessionID(), audioStartTimestamp: 1)
        camera.drainCameraQueueForTesting()
        XCTAssertTrue(backend.isRunning)
        await next?.cancel()
        camera.drainCameraQueueForTesting()
        XCTAssertFalse(backend.isRunning)
    }

    /// macOS needs a while from the first line about the camera to its light, and in a short press
    /// the key is up by then.
    func testACameraThatIsStillGettingReadyWhenTheKeyIsUpNeverLightsUp() async {
        let entered = DispatchSemaphore(value: 0), resume = DispatchSemaphore(value: 0)
        let backend = FakeCameraBackend(gettingReady: {
            entered.signal()
            _ = resume.wait(timeout: .now() + 5)
        })
        let camera = LipCameraCapture(cutter: SpyPixelCutter(), backend: backend)
        let take = await camera.startCapture(session: DictationSessionID(), audioStartTimestamp: 0)
        XCTAssertEqual(entered.wait(timeout: .now() + 2), .success)
        camera.cancelAll()
        resume.signal()
        camera.drainCameraQueueForTesting()
        XCTAssertEqual(backend.startCount, 0)
        XCTAssertFalse(backend.isRunning)
        await take?.cancel()

        // The next press has it all the same.
        resume.signal()
        let next = await camera.startCapture(session: DictationSessionID(), audioStartTimestamp: 1)
        camera.drainCameraQueueForTesting()
        XCTAssertTrue(backend.isRunning)
        await next?.cancel()
        camera.drainCameraQueueForTesting()
        XCTAssertFalse(backend.isRunning)
    }

    func testCancelledStartCannotOpenTheCamera() async {
        let backend = FakeCameraBackend(authorized: true)
        let camera = LipCameraCapture(cutter: SpyPixelCutter(seen: true), backend: backend)
        let start = Task { @MainActor in
            await camera.startCapture(session: DictationSessionID(), audioStartTimestamp: 0)
        }
        start.cancel()
        let take = await start.value
        camera.drainCameraQueueForTesting()
        XCTAssertNil(take)
        XCTAssertEqual(backend.startCount, 0)
    }

    /// The start of take 1 is held up until take 2 has the camera. It comes too
    /// late for anything: take 2 keeps the camera and all of its pictures.
    func testLipCameraCaptureLateStartOfTake1NeverStopsTake2() async {
        let backend = FakeCameraBackend(authorized: true)
        let camera = LipCameraCapture(cutter: SpyPixelCutter(seen: true), backend: backend)
        let pb = makePixelBuffer()
        let session1 = DictationSessionID()
        let session2 = DictationSessionID()

        let take2 = await camera.startCapture(session: session2, audioStartTimestamp: 2.0)
        camera.drainCameraQueueForTesting()
        camera.processPixelBuffer(pb, timestampSeconds: 2.1)
        let take1 = await camera.startCapture(session: session1, audioStartTimestamp: 1.0)
        camera.drainCameraQueueForTesting()
        XCTAssertNil(take1)
        XCTAssertTrue(backend.isRunning)
        XCTAssertEqual(backend.startCount, 1)
        XCTAssertEqual(backend.stopCount, 0)

        camera.processPixelBuffer(pb, timestampSeconds: 2.2)
        let snapshot = await take2?.finish(audioEndTimestamp: 3.0)
        camera.drainCameraQueueForTesting()
        XCTAssertEqual(snapshot?.cuts.count, 2)
        XCTAssertFalse(backend.isRunning)

        // Also when take 2 is over by then: nobody would turn the camera off.
        let afterwards = await camera.startCapture(session: session1, audioStartTimestamp: 1.0)
        camera.drainCameraQueueForTesting()
        XCTAssertNil(afterwards)
        XCTAssertFalse(backend.isRunning)
        XCTAssertEqual(backend.startCount, 1)
    }

    func testOldOutputAndPrePressPictureCannotOccupyTheFirstSlotOfTheNextFilm() async throws {
        let backend = FakeCameraBackend()
        let camera = LipCameraCapture(cutter: SpyPixelCutter(), backend: backend)
        let first = await camera.startCapture(session: DictationSessionID(), audioStartTimestamp: 10)
        camera.drainCameraQueueForTesting()
        let old = try XCTUnwrap(backend.delegate as? LipCameraCapture.FrameDelegate)
        let second = await camera.startCapture(session: DictationSessionID(), audioStartTimestamp: 11)
        camera.drainCameraQueueForTesting()
        let current = try XCTUnwrap(backend.delegate as? LipCameraCapture.FrameDelegate)
        await first?.cancel()

        let image = makePixelBuffer()
        old.processPixelBuffer(image, timestampSeconds: 11.005)
        current.processPixelBuffer(image, timestampSeconds: 10.99)
        current.processPixelBuffer(image, timestampSeconds: 11.01)
        let film = await second?.finish(audioEndTimestamp: 12)
        camera.drainCameraQueueForTesting()
        XCTAssertEqual(film?.cuts.map(\.timestampSeconds), [11.01])
        XCTAssertFalse(backend.isRunning)
    }

    func testLipCameraCaptureDoesNotDrop30FpsTo15FpsAndThrottles60FpsTo30Fps() async {
        let backend = FakeCameraBackend(authorized: true)
        let camera = LipCameraCapture(cutter: SpyPixelCutter(seen: true), backend: backend)
        let pb = makePixelBuffer()

        // 1. 30 fps (33.33 ms spacing) keeps every frame instead of dropping every second frame.
        let take30 = await camera.startCapture(session: DictationSessionID(), audioStartTimestamp: 10.0)
        camera.drainCameraQueueForTesting()
        for i in 0..<30 {
            camera.processPixelBuffer(pb, timestampSeconds: 10.0 + Double(i) / 30.0)
        }
        let snap30 = await take30?.finish(audioEndTimestamp: 11.0)
        camera.drainCameraQueueForTesting()
        XCTAssertEqual(snap30?.cuts.count, 30, "30 fps webcam must keep all 30 frames/s, not 15")
        let aligned30 = snap30.flatMap { GridLipCropFinder().alignCrops(from: $0, windowStart: 10.0, windowEnd: 11.0) }
        XCTAssertEqual(aligned30?.seenFraction ?? 0, 1.0, accuracy: 1e-9)

        // 2. 60 fps (16.67 ms spacing) throttles to 30 fps (not 20 fps) and fills 100% of 25 Hz slots.
        let take60 = await camera.startCapture(session: DictationSessionID(), audioStartTimestamp: 20.0)
        camera.drainCameraQueueForTesting()
        for i in 0..<60 {
            camera.processPixelBuffer(pb, timestampSeconds: 20.0 + Double(i) / 60.0)
        }
        let snap60 = await take60?.finish(audioEndTimestamp: 21.0)
        camera.drainCameraQueueForTesting()
        XCTAssertEqual(snap60?.cuts.count, 30, "60 fps webcam must throttle to 30 fps, not 20")
        let aligned60 = snap60.flatMap { GridLipCropFinder().alignCrops(from: $0, windowStart: 20.0, windowEnd: 21.0) }
        XCTAssertEqual(aligned60?.seenFraction ?? 0, 1.0, accuracy: 1e-9)
    }

    func testLiveReaderCarriesTheUnsmoothedFaceIntoTheFilm() {
        let face = makeSyntheticDetection()
        let cut = LiveVisionFaceFinder().cutReader(frame: makeSyntheticGrayImage(), detection: face, timestampSeconds: 1)
        XCTAssertEqual(cut.faceObservation, EyesFaceObservation(
            faceCount: 1, centerX: face.mouthCenter.x, centerY: face.mouthCenter.y, size: face.faceWidth
        ))
    }

    func testLiveVisionFaceFinderSmoothsReaderAnchorsMatchesCropsPyOnTranslationAndResets() async throws {
        let gray = makeSyntheticGrayImage()
        let live = LiveVisionFaceFinder()
        let offline = LipReaderCutter()

        // 1. Pure translation (constant face shape moving across frame):
        //    causal translation-preserving smoother must match offline `LipReaderCutter.cut`
        //    picture-for-picture (0.0 px lag on translation).
        var translatedDetections: [FaceDetection?] = []
        var translatedGrays: [GrayImage] = []
        var liveCuts: [LipReaderFrame] = []
        for i in 0..<12 {
            let det = makeSyntheticDetection(centerX: 280 + Double(i) * 4.0, centerY: 210 + Double(i) * 2.0)
            translatedDetections.append(det)
            translatedGrays.append(gray)
            liveCuts.append(try XCTUnwrap(live.cutReaderFrame(frame: gray, detection: det)))
        }
        let offlineSeq = offline.cut(frames: translatedGrays, detections: translatedDetections)
        XCTAssertEqual(offlineSeq.frames.count, liveCuts.count)
        for i in 0..<liveCuts.count {
            XCTAssertEqual(liveCuts[i].lip.pixels, offlineSeq.frames[i].lip.pixels, "lip crop must match offline on pure translation at frame \(i)")
            XCTAssertEqual(liveCuts[i].face.pixels, offlineSeq.frames[i].face.pixels, "face crop must match offline on pure translation at frame \(i)")
        }

        // 2. Oscillating roll/scale jitter: causal 12-frame smoother must damp jitter
        //    substantially compared to unsmoothed single-frame `cutSingleFrame`.
        live.resetTake()
        var liveAngles: [Double] = []
        var rawAngles: [Double] = []
        for i in 0..<16 {
            let jitterDeg = (i % 2 == 0) ? 6.0 : -6.0
            let det = makeSyntheticDetection(rollDegrees: jitterDeg)
            let smoothed = try XCTUnwrap(live.cutReaderFrame(frame: gray, detection: det))
            let unsmoothed = offline.cutSingleFrame(frame: gray, detection: det)
            if i >= 6 {
                liveAngles.append(abs(smoothed.lipTransform.angleRadians))
                rawAngles.append(abs(unsmoothed.lipTransform.angleRadians))
            }
        }
        let maxLiveAngle = liveAngles.max() ?? 1.0
        let minRawAngle = rawAngles.min() ?? 0.0
        XCTAssertLessThan(maxLiveAngle, minRawAngle * 0.4, "causal smoothing must damp anchor roll jitter")

        // 3. Large face jump (> 0.5 * faceWidth) resets smoothing history immediately.
        let jumpedDet = makeSyntheticDetection(centerX: 500, centerY: 220, faceWidth: 180, rollDegrees: 10.0)
        let afterJump = try XCTUnwrap(live.cutReaderFrame(frame: gray, detection: jumpedDet))
        let freshJump = offline.cutSingleFrame(frame: gray, detection: jumpedDet)
        XCTAssertEqual(afterJump.lip.pixels, freshJump.lip.pixels, "large face jump must reset history")

        // 4. LipCameraCapture calls cutter.resetTake() on normal finish and NOT on stale finish(S1).
        let backend = FakeCameraBackend(authorized: true)
        let spyCutter = SpyPixelCutter(seen: true)
        let camera = LipCameraCapture(cutter: spyCutter, backend: backend)
        let s1 = DictationSessionID()
        let take1 = await camera.startCapture(session: s1, audioStartTimestamp: 0.0)
        camera.drainCameraQueueForTesting()
        let resetsAfterStart1 = spyCutter.resetCount

        let s2 = DictationSessionID()
        let take2 = await camera.startCapture(session: s2, audioStartTimestamp: 1.0)
        camera.drainCameraQueueForTesting()
        let resetsAfterStart2 = spyCutter.resetCount
        XCTAssertGreaterThan(resetsAfterStart2, resetsAfterStart1, "starting take 2 must reset take 1 smoothing state")

        // Stale finish of S1 must NOT reset S2's smoothing history!
        _ = await take1?.finish(audioEndTimestamp: 0.5)
        camera.drainCameraQueueForTesting()
        XCTAssertEqual(spyCutter.resetCount, resetsAfterStart2, "stale finish(S1) must not wipe S2 smoothing history")

        // Normal finish of S2 resets smoothing history cleanly.
        _ = await take2?.finish(audioEndTimestamp: 2.0)
        camera.drainCameraQueueForTesting()
        XCTAssertEqual(spyCutter.resetCount, resetsAfterStart2 + 1)
    }

    func testLiveVisionFaceFinderMouthCutDoesNotZoomWithPhonemeWidthAndSmooths() {
        let gray = makeSyntheticGrayImage()
        let live = LiveVisionFaceFinder()
        let unsmoothed = MouthMatcherCutter()

        // Prime median ratio at a normal 70 px mouth on a steady 200 px face.
        for _ in 0..<7 {
            _ = live.cutMouthMatcher(frame: gray, detection: makeSyntheticDetection(faceWidth: 200, mouthWidth: 70))
        }
        // Now alternate rounded narrow ("oo": 45 px) vs wide ("ee": 95 px) phonemes on the same 200 px face.
        let narrowDet = makeSyntheticDetection(faceWidth: 200, mouthWidth: 45)
        let wideDet = makeSyntheticDetection(faceWidth: 200, mouthWidth: 95)

        let rawNarrow = unsmoothed.cutSingleFrame(frame: gray, detection: narrowDet)
        let rawWide = unsmoothed.cutSingleFrame(frame: gray, detection: wideDet)
        // Sanity check: unsmoothed cutSingleFrame zooms wildly (> 2x box width jump!).
        XCTAssertGreaterThan(rawWide.sourceBox.width / rawNarrow.sourceBox.width, 1.8)

        let liveNarrow = live.cutMouthMatcher(frame: gray, detection: narrowDet)
        let liveWide = live.cutMouthMatcher(frame: gray, detection: wideDet)
        // LiveVisionFaceFinder holds a stable box width across rounded vs wide vowels.
        XCTAssertLessThan(abs(liveWide.sourceBox.width - liveNarrow.sourceBox.width), 5.0, "live mouth cut must not zoom with phoneme mouth width")

        // resetTake clears history so a new take with a different speaker scale adapts immediately.
        live.resetTake()
        let newSpeaker = makeSyntheticDetection(faceWidth: 120, mouthWidth: 42)
        let fresh = live.cutMouthMatcher(frame: gray, detection: newSpeaker)
        let expected = unsmoothed.cutSingleFrame(frame: gray, detection: newSpeaker)
        XCTAssertEqual(fresh.sourceBox.width, expected.sourceBox.width, accuracy: 1e-6)
    }

    func testAFaceMeasuresTheSameWhicheverEyeIsCalledTheLeftOne() throws {
        let eyes = ([Point2D(x: 36, y: 34)], [Point2D(x: 60, y: 34)])
        func face(_ left: [Point2D], _ right: [Point2D]) -> FaceDetection? {
            FaceDetection.from(raw: RawFaceLandmarks(
                boundingBox: Rect2D(x: 16, y: 12, width: 64, height: 72),
                leftEye: left,
                rightEye: right,
                outerLips: [Point2D(x: 36, y: 62), Point2D(x: 48, y: 56), Point2D(x: 60, y: 62), Point2D(x: 48, y: 68)],
                innerLips: [Point2D(x: 40, y: 62), Point2D(x: 48, y: 58), Point2D(x: 56, y: 62), Point2D(x: 48, y: 66)],
                faceContour: [Point2D(x: 16, y: 40), Point2D(x: 48, y: 84), Point2D(x: 80, y: 40)]
            ))
        }
        let straight = try XCTUnwrap(face(eyes.0, eyes.1))
        XCTAssertEqual(straight.faceHeight, 80, accuracy: 1e-9, "1.6 times from the eyes to the chin")
        XCTAssertEqual(face(eyes.1, eyes.0), straight)
    }

    func testVisionFaceFinderSelectsLargestFaceDeterministically() throws {
        func makeDetection(box: Rect2D, confidence: Float = 0.9) throws -> FaceDetection {
            let cx = box.x + box.width * 0.5
            let cy = box.y + box.height * 0.5
            let raw = RawFaceLandmarks(
                boundingBox: box,
                confidence: confidence,
                leftEye: [Point2D(x: cx - box.width * 0.2, y: cy - box.height * 0.15)],
                rightEye: [Point2D(x: cx + box.width * 0.2, y: cy - box.height * 0.15)],
                outerLips: [
                    Point2D(x: cx - box.width * 0.2, y: cy + box.height * 0.2),
                    Point2D(x: cx, y: cy + box.height * 0.15),
                    Point2D(x: cx + box.width * 0.2, y: cy + box.height * 0.2),
                    Point2D(x: cx, y: cy + box.height * 0.25),
                ],
                innerLips: [
                    Point2D(x: cx - box.width * 0.15, y: cy + box.height * 0.2),
                    Point2D(x: cx, y: cy + box.height * 0.18),
                    Point2D(x: cx + box.width * 0.15, y: cy + box.height * 0.2),
                    Point2D(x: cx, y: cy + box.height * 0.22),
                ]
            )
            return try XCTUnwrap(FaceDetection.from(raw: raw))
        }

        let smallBackground = try makeDetection(box: Rect2D(x: 10, y: 10, width: 40, height: 40), confidence: 1.0)
        let largeForeground = try makeDetection(box: Rect2D(x: 100, y: 40, width: 120, height: 120), confidence: 0.85)
        XCTAssertEqual(
            VisionFaceFinder.selectPrimaryFace(from: [smallBackground, largeForeground]),
            largeForeground
        )
        XCTAssertEqual(
            VisionFaceFinder.selectPrimaryFace(from: [largeForeground, smallBackground]),
            largeForeground
        )
        // The other one is measured as the first one is, also where it has no landmarks.
        XCTAssertNil(VisionFaceFinder.nextSize(beside: largeForeground, widths: [120]))
        XCTAssertEqual(
            try XCTUnwrap(VisionFaceFinder.nextSize(beside: largeForeground, widths: [40, 120, 60])),
            largeForeground.faceWidth / 2, accuracy: 1e-9
        )
        XCTAssertEqual(
            try XCTUnwrap(VisionFaceFinder.nextSize(beside: largeForeground, widths: [120, 120])),
            largeForeground.faceWidth, accuracy: 1e-9
        )
    }

    func testGrayImageFromPixelBufferConverts32BGRAUprightWithoutMirroring() throws {
        let width = 8
        let height = 4
        var maybeBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            nil,
            &maybeBuffer
        )
        XCTAssertEqual(status, kCVReturnSuccess)
        let pixelBuffer = try XCTUnwrap(maybeBuffer)

        XCTAssertEqual(CVPixelBufferLockBaseAddress(pixelBuffer, []), kCVReturnSuccess)
        if let base = CVPixelBufferGetBaseAddress(pixelBuffer) {
            let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
            let dst = base.assumingMemoryBound(to: UInt8.self)
            for y in 0..<height {
                for x in 0..<width {
                    let p = y * bytesPerRow + x * 4
                    let r: UInt8 = x < 4 ? 200 : 20
                    let g: UInt8 = y < 2 ? 150 : 50
                    let b: UInt8 = 40
                    dst[p] = b
                    dst[p + 1] = g
                    dst[p + 2] = r
                    dst[p + 3] = 255
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])

        let gray = try XCTUnwrap(GrayImage.fromPixelBuffer(pixelBuffer))
        XCTAssertEqual(gray.width, width)
        XCTAssertEqual(gray.height, height)
        // Exact BT.601 conversion in upright, non-mirrored coordinates:
        XCTAssertEqual(gray[0, 0], 152)
        XCTAssertEqual(gray[7, 0], 99)
        XCTAssertEqual(gray[0, 3], 94)
    }

    /// An app state that goes away in the middle of a take takes the camera with it.
    func testAppStateDeinitCancelsActiveLipCamera() async throws {
        let camera = FakeLipCamera(mode: .normal(delay: 0, duration: 2.0))
        var state: AppState? = try await configureReadyApp(
            camera: camera, joiner: FakeJoiner { LipPieceJoinResult(joinedText: $0.todayText) }, clock: ManualClock()
        )
        harness.monitor.onPress?()
        try await waitUntil { state?.dictationState == .listening && camera.isActive }
        let before = camera.cancelAlls
        weak var gone: AppState?
        gone = state
        state = nil
        try await waitUntil { gone == nil && camera.cancelAlls > before }
        XCTAssertFalse(camera.isActive)
    }

    func testLipCameraCaptureUnauthorizedNeverStartsSessionAndStopsOnDeinit() async throws {
        let deniedBackend = FakeCameraBackend(authorized: false)
        let deniedCamera = LipCameraCapture(cutter: SpyPixelCutter(seen: true), backend: deniedBackend)
        let take = await deniedCamera.startCapture(session: DictationSessionID(), audioStartTimestamp: 0)
        deniedCamera.drainCameraQueueForTesting()
        XCTAssertEqual(deniedBackend.startCount, 0)
        XCTAssertFalse(deniedBackend.isRunning)
        let snap = await take?.finish(audioEndTimestamp: 1.0)
        XCTAssertEqual(snap?.cuts.count, 0)

        // Deinit must stop a still-running capture session (async on queue, deadlock-free).
        let activeBackend = FakeCameraBackend(authorized: true)
        do {
            let scopedCamera = LipCameraCapture(cutter: SpyPixelCutter(seen: true), backend: activeBackend)
            _ = await scopedCamera.startCapture(session: DictationSessionID(), audioStartTimestamp: 0)
            scopedCamera.drainCameraQueueForTesting()
            XCTAssertTrue(activeBackend.isRunning)
        }
        try await waitUntil { !activeBackend.isRunning }
        XCTAssertFalse(activeBackend.isRunning, "LipCameraCapture.deinit must stop running AVCaptureSession")
    }

    func testLipCameraCaptureStartFailureLeavesNoSessionOrUIDAndRecoversNextTake() async {
        let backend = FakeCameraBackend(authorized: true, failStart: true)
        let camera = LipCameraCapture(cutter: SpyPixelCutter(seen: true), backend: backend)
        let pb = makePixelBuffer()

        // 1. Hardware fails to start (`startSession` returns nil, e.g. `!captureSession.isRunning`).
        let failedTake = await camera.startCapture(session: DictationSessionID(), audioStartTimestamp: 1.0)
        camera.drainCameraQueueForTesting()
        XCTAssertEqual(backend.startCount, 1)
        XCTAssertFalse(backend.isRunning)

        // Stream closes cleanly without hanging; stray frames are ignored; snapshot is empty with nil UID.
        var streamedCount = 0
        if let failedTake {
            for await _ in failedTake.cuts {
                streamedCount += 1
            }
        }
        XCTAssertEqual(streamedCount, 0)
        camera.processPixelBuffer(pb, timestampSeconds: 1.1)
        let failedSnap = await failedTake?.finish(audioEndTimestamp: 2.0)
        XCTAssertEqual(failedSnap, .empty)
        XCTAssertNil(failedSnap?.cameraUID)
        XCTAssertFalse(backend.isRunning)

        // 2. Subsequent take once camera recovers works normally.
        backend.setFailStart(false)
        let okTake = await camera.startCapture(session: DictationSessionID(), audioStartTimestamp: 5.0)
        camera.drainCameraQueueForTesting()
        XCTAssertTrue(backend.isRunning)
        camera.processPixelBuffer(pb, timestampSeconds: 5.1)
        let okSnap = await okTake?.finish(audioEndTimestamp: 6.0)
        camera.drainCameraQueueForTesting()
        XCTAssertEqual(okSnap?.cuts.count, 1)
        XCTAssertEqual(okSnap?.cameraUID, "fake-backend-cam-2")
        XCTAssertFalse(backend.isRunning)
    }

    // MARK: - Point 15: No lips while a screen recording uses the camera

    func testNoLipsWhileScreenRecordingUsesCamera() async throws {
        harness.defaults.set(true, forKey: AppState.systemAudioDeclinedKey)
        let clock = ManualClock()
        let camera = FakeLipCamera(mode: .normal(delay: 0, duration: 2.0))
        let joiner = FakeJoiner { req in
            LipPieceJoinResult(joinedText: req.todayText.replacingOccurrences(of: "bat", with: "cat"))
        }
        let state = try await configureReadyApp(
            text: "the bat sat",
            camera: camera,
            joiner: joiner,
            clock: clock
        )

        // 1. Setup preview with camera enabled blocks lips.
        state.screenRecordingOptions.cameraEnabled = true
        state.prepareScreenRecording()
        try await waitUntil { !state.screenDisplays.isEmpty }
        XCTAssertTrue(state.isScreenRecordingUsingCamera)
        XCTAssertNil(state.lipReadingSource())

        let pastedDuringSetup = try await dictate(state, clock: clock)
        XCTAssertEqual(pastedDuringSetup, "The bat sat")
        XCTAssertEqual(camera.starts, 0)
        XCTAssertEqual(joiner.calls, 0)

        // 2. Active screen recording with camera enabled blocks lips.
        state.startScreenRecording()
        try await waitUntil { state.meetingState == .recording }
        XCTAssertTrue(state.isScreenRecordingUsingCamera)
        XCTAssertNil(state.lipReadingSource())

        let pastedDuringRecording = try await dictate(state, clock: clock)
        XCTAssertEqual(pastedDuringRecording, "The bat sat")
        XCTAssertEqual(camera.starts, 0)
        XCTAssertEqual(joiner.calls, 0)

        // 3. Turning screen-recording camera OFF allows lips again.
        state.setRecordingCameraEnabled(false)
        try await waitUntil { !state.isCameraChanging && !state.screenRecordingOptions.cameraEnabled }
        XCTAssertFalse(state.isScreenRecordingUsingCamera)
        XCTAssertNotNil(state.lipReadingSource())

        let pastedCameraOff = try await dictate(state, clock: clock)
        XCTAssertEqual(pastedCameraOff, "The cat sat")
        XCTAssertEqual(camera.starts, 1)
        XCTAssertEqual(joiner.calls, 1)

        // 4. Turning screen-recording camera back ON mid-dictation immediately cancels lip camera.
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening && camera.isActive }
        let cancelsBefore = camera.cancelAlls
        state.setRecordingCameraEnabled(true)
        XCTAssertGreaterThan(camera.cancelAlls, cancelsBefore)
        XCTAssertFalse(camera.isActive)
        try await waitUntil { !state.isCameraChanging && state.screenRecordingOptions.cameraEnabled }
        state.controller?.cancel()
        try await waitUntil { state.dictationState == .idle }
        XCTAssertNil(state.lipReadingSource())

        state.stopRecording()
        try await waitUntil { state.meetingState == .idle }
    }

    // MARK: - Round 4: OreLipVoiceMatcher + SeeingLockRule app wiring

    private static func makeSyntheticSyncWeightsData() -> Data {
        let totalBytes = OreLipVoiceMatcher.weightBytes
        var data = Data(count: totalBytes)
        data.withUnsafeMutableBytes { raw in
            let base = raw.baseAddress!.assumingMemoryBound(to: UInt8.self)
            base[0] = UInt8(ascii: "B")
            base[1] = UInt8(ascii: "T")
            base[2] = UInt8(ascii: "S")
            base[3] = UInt8(ascii: "1")
            let hdr: [UInt32] = [1, 24, 40, 24, 24, 8, 56, 44, 22, 20, 11, 6, 9, 0, 0]
            for (i, v) in hdr.enumerated() {
                var le = v.littleEndian
                memcpy(base.advanced(by: 4 + i * 4), &le, 4)
            }
            let thrs: [Float] = [-1.0, 0.5, 0.5, 0.55]
            for (i, v) in thrs.enumerated() {
                var bits = v.bitPattern.littleEndian
                memcpy(base.advanced(by: 64 + i * 4), &bits, 4)
            }
        }
        return data
    }

    func testAppStateWiresOreLipVoiceMatcherBesideLipModelAndStaysLetterForLetterWhenAbsentOrOff() async throws {
        let clock = ManualClock()
        let camera = FakeLipCamera(mode: .normal(delay: 0, duration: 2.0))
        let joiner = FakeJoiner { req in
            LipPieceJoinResult(joinedText: req.todayText.replacingOccurrences(of: "bat", with: "cat"))
        }

        // 1. No sync weights file beside the lip reader's model: voiceMatcher is nil and
        //    dictation behaves letter-for-letter as today.
        let stateNoWeights = try await configureReadyApp(
            text: "the bat sat",
            camera: camera,
            joiner: joiner,
            clock: clock
        )
        let sourceNoWeights = try XCTUnwrap(stateNoWeights.lipReadingSource())
        XCTAssertNil(sourceNoWeights.voiceMatcher, "absent ore_sync.bin beside lip model must keep voiceMatcher nil")
        let pictures = EyesLearningCapture(
            cameraUID: nil, halfInputs: [], halfInputDimension: 0, totalSteps: 0, baseStep: 0, audioStepShift: 0,
            stepSeenMask: [], audioStartTime: 0,
            syncFrames: (0..<50).map {
                .init(timestampSeconds: Double($0) / 25, seen: true, mouth18x14: [UInt8](repeating: UInt8($0 * 5), count: 252), opening: 0.02, width: 0.25)
            }
        )
        let sound = makeLoudSpeech(seconds: 2)
        let unknown = await stateNoWeights.mouthMatch(sound, pictures)
        XCTAssertNil(unknown)
        let pastedNoWeights = try await dictate(stateNoWeights, clock: clock)
        XCTAssertEqual(pastedNoWeights, "The cat sat")

        // 2. Place a valid local ore_sync.bin beside the lip reader's model: AppState builds
        //    OreLipVoiceMatcher on the same switch and same camera (no downloads).
        let syncURL = harness.root.appending(path: "ore_sync.bin", directoryHint: .notDirectory)
        try Self.makeSyntheticSyncWeightsData().write(to: syncURL)
        stateNoWeights.stopLipCameraForTermination()
        let sourceWithWeights = try XCTUnwrap(stateNoWeights.lipReadingSource())
        XCTAssertTrue(sourceWithWeights.voiceMatcher is OreLipVoiceMatcher)
        XCTAssertEqual(sourceWithWeights.voiceMatcher?.isAvailable, true)
        let match = await stateNoWeights.mouthMatch(sound, pictures)
        XCTAssertNotNil(match)

        // 3. Switch off ignores ore_sync.bin completely and allocates no matcher.
        harness.defaults.set(false, forKey: AppState.lipReadingEnabledKey)
        stateNoWeights.stopLipCameraForTermination()
        XCTAssertNil(stateNoWeights.lipReadingSource())
        XCTAssertNil(stateNoWeights.lipVoiceMatcherStorage)
    }

    func testAppStateSeeingLockDropsStrangersUnderFrozenRuleAndNeverEmptiesTake() async throws {
        struct FixedVoiceMatcher: LipVoiceMatching {
            let signal: LipVoiceMatchGate.Signal
            func match(
                samples: [Float], sampleRate: Int, crops: LipCropSequence, snapshot: LipCutTakeSnapshot
            ) async -> LipVoiceMatchGate.Signal? {
                signal
            }
        }

        let words = [
            ASRResult.Word(text: "hey", start: 0.05, end: 0.30),
            ASRResult.Word(text: "stranger", start: 0.35, end: 0.65),
            ASRResult.Word(text: "open", start: 1.25, end: 1.55),
            ASRResult.Word(text: "notes", start: 1.60, end: 1.90),
        ]
        var fddt: [Float] = []
        for s in 0..<25 {
            let sim: Float = s < 15 ? 0.16 : 0.65
            fddt.append(contentsOf: [sim, sim, 0.0, 1.0])
        }
        let rawLogits: [Float] = [Float](repeating: -2.5, count: 30) + [Float](repeating: 1.6, count: 20)
        let unmarkedSignal = LipVoiceMatchGate.Signal(
            mouthMatch: rawLogits.map { $0 + 3.3 },
            faceSeen: [Bool](repeating: true, count: 50),
            ownerVoice: LipVoiceMatchGate.VoiceLikeness(fddt: fddt, enrollmentLikeness: nil),
            rawOwnerLogit: rawLogits
        )
        let markedCamSignal = LipVoiceMatchGate.Signal(
            mouthMatch: rawLogits.map { $0 + 3.3 },
            faceSeen: [Bool](repeating: true, count: 50),
            ownerVoice: LipVoiceMatchGate.VoiceLikeness(fddt: fddt, enrollmentLikeness: 0.72),
            rawOwnerLogit: rawLogits
        )

        let clock = ManualClock()
        let quiet = makeSpeech(seconds: 2.0, loudRoom: false)
        let joiner = FakeJoiner { _ in LipPieceJoinResult(joinedText: "should not run") }
        harness.transcription.usedSpeakerConditioning = true

        // 1. Without a recorded enrollment mark (enrollmentSelfLikeness == nil):
        //    letter-for-letter today's words (within-take I4 is removed).
        harness.makeLipVoiceMatcherOverride = { _ in FixedVoiceMatcher(signal: unmarkedSignal) }
        let stateUnmarked = try await configureReadyApp(
            text: "hey stranger open notes",
            words: words,
            samples: quiet,
            camera: FakeLipCamera(mode: .normal(delay: 0, duration: 2.0)),
            joiner: joiner,
            clock: clock
        )
        XCTAssertFalse(stateUnmarked.isMarkAnchoredVoiceLockSwitchActive, "mark-anchored Voice Lock switch must stay OFF by default")
        stateUnmarked.voiceLockProfiles = ["mic": VoiceLockProfile(
            embedding: [Float](repeating: 1 / 16, count: VoiceLockGate.embeddingDimension),
            enrolledSeconds: 12, sampleCount: 3, enrolledDeviceUID: "mic"
        )]
        stateUnmarked.voiceLockEnabled = true

        let untouched = try await dictate(stateUnmarked, clock: clock, hearing: quiet)
        XCTAssertEqual(untouched, "Hey stranger open notes")
        XCTAssertEqual(joiner.calls, 0)

        // 2. With a recorded enrollment mark + visible face: drops closed-mouth stranger words
        //    under frozen Round 5 M_Cam without touching the lip reader.
        harness.makeLipVoiceMatcherOverride = { _ in FixedVoiceMatcher(signal: markedCamSignal) }
        let stateMarked = try await configureReadyApp(
            text: "hey stranger open notes",
            words: words,
            samples: quiet,
            camera: FakeLipCamera(mode: .normal(delay: 0, duration: 2.0)),
            joiner: joiner,
            clock: clock
        )
        stateMarked.voiceLockProfiles = ["mic": VoiceLockProfile(
            embedding: [Float](repeating: 1 / 16, count: VoiceLockGate.embeddingDimension),
            enrolledSeconds: 12, sampleCount: 3, enrolledDeviceUID: "mic",
            enrollmentSelfLikeness: 0.72
        )]
        stateMarked.voiceLockEnabled = true

        let filtered = try await dictate(stateMarked, clock: clock, hearing: quiet)
        XCTAssertEqual(filtered, "Open notes")
        XCTAssertEqual(joiner.calls, 0)

        // 3. All-vetoed take: mouth alone must NEVER empty a take that M_NoCam kept -> keeps today's text.
        var allBorderlineFDDT: [Float] = []
        for _ in 0..<25 { allBorderlineFDDT.append(contentsOf: [0.16, 0.16, 0.0, 1.0]) }
        let allVetoSignal = LipVoiceMatchGate.Signal(
            mouthMatch: [Float](repeating: -2.5, count: 50),
            faceSeen: [Bool](repeating: true, count: 50),
            ownerVoice: LipVoiceMatchGate.VoiceLikeness(fddt: allBorderlineFDDT, enrollmentLikeness: 0.72),
            rawOwnerLogit: [Float](repeating: -2.5, count: 50)
        )
        harness.makeLipVoiceMatcherOverride = { _ in FixedVoiceMatcher(signal: allVetoSignal) }
        let stateNonEmpty = try await configureReadyApp(
            text: "hey stranger open notes",
            words: words,
            samples: quiet,
            camera: FakeLipCamera(mode: .normal(delay: 0, duration: 2.0)),
            joiner: joiner,
            clock: clock
        )
        stateNonEmpty.voiceLockProfiles = stateMarked.voiceLockProfiles
        stateNonEmpty.voiceLockEnabled = true

        let keptToday = try await dictate(stateNonEmpty, clock: clock, hearing: quiet)
        XCTAssertEqual(keptToday, "Hey stranger open notes")

        // 4. Camera-free mark-anchored switch stays OFF by default (returns nil -> untouched).
        let offOutcome = await stateNonEmpty.filterVoiceLockWordsWithMarkAnchor(words: words, samples: quiet)
        XCTAssertNil(offOutcome)
    }

    private func allFiles(under root: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey]
        ) else { return [] }
        var out: [URL] = []
        for case let url as URL in enumerator {
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                out.append(url)
            }
        }
        return out
    }
}
