import AppKit
import Carbon.HIToolbox
import CoreAudio
import DictationAudio
import DictationCore
import Foundation
import LocalASR
import os
import QuartzCore

/// Own crash-WAV: payload has already been dumped to disk, but the dimensions in the header are still
/// zero because the process did not reach `WAVWriter.close()`. With `isClosed` it did.
func writeAbandonedTestWAV(to url: URL, sampleBytes: Int = 3200, isClosed: Bool = false) throws {
    var data = Data()
    func u16(_ value: UInt16) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }
    func u32(_ value: UInt32) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }
    data.append(contentsOf: "RIFF".utf8)
    u32(isClosed ? UInt32(36 + sampleBytes) : 36)
    data.append(contentsOf: "WAVEfmt ".utf8)
    u32(16)
    u16(1)
    u16(1)
    u32(16_000)
    u32(32_000)
    u16(2)
    u16(16)
    data.append(contentsOf: "data".utf8)
    u32(isClosed ? UInt32(sampleBytes) : 0)
    data.append(Data(repeating: 7, count: sampleBytes))
    try data.write(to: url, options: .atomic)
    guard !isClosed else { return }
    // A crash leftover is old by the time the app relaunches. A fresh file
    // would be skipped by the import's live-recording guard — another running
    // instance may still be writing it.
    try FileManager.default.setAttributes(
        [.modificationDate: Date().addingTimeInterval(-120)],
        ofItemAtPath: url.path
    )
}

// False edges of the system.
//
// Application sources are compiled directly into the test bundle, so import
// there is no application here: everything is in one module.

/// General call log.
///
/// Needed where the order between different edges is important: for example, focus must
/// return before we touch the clipboard.
final class CallLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    func record(_ entry: String) {
        lock.lock()
        defer { lock.unlock() }
        storage.append(entry)
    }

    var entries: [String] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

// MARK: - Source of keyboard events

@MainActor
final class FakeHotkeyEventSource: HotkeyEventSource {
    var isTrusted = true
    /// Whether to give away a subscription token. `false` - the system has failed.
    var grantsFlagsMonitor = true
    var grantsKeyMonitor = true

    private(set) var flagsMonitorCount = 0
    private(set) var keyMonitorCount = 0
    private(set) var removedTokens: [String] = []

    private var flagsHandler: (@MainActor (HotkeyEvent) -> Void)?
    private var keyHandler: (@MainActor (HotkeyEvent) -> Void)?

    /// How many subscriptions are currently alive.
    var liveMonitorCount: Int {
        flagsMonitorCount + keyMonitorCount - removedTokens.count
    }

    func addFlagsMonitor(_ handler: @escaping @MainActor (HotkeyEvent) -> Void) -> Any? {
        guard grantsFlagsMonitor else { return nil }
        flagsMonitorCount += 1
        flagsHandler = handler
        return "flags-\(flagsMonitorCount)"
    }

    func addKeyDownMonitor(_ handler: @escaping @MainActor (HotkeyEvent) -> Void) -> Any? {
        guard grantsKeyMonitor else { return nil }
        keyMonitorCount += 1
        keyHandler = handler
        return "keys-\(keyMonitorCount)"
    }

    func removeMonitor(_ token: Any) {
        removedTokens.append(token as? String ?? "?")
    }

    /// Send a modifier event, as the system would do.
    func sendFlags(_ event: HotkeyEvent) {
        flagsHandler?(event)
    }

    func sendKeyDown(_ event: HotkeyEvent) {
        keyHandler?(event)
    }
}

// MARK: - Edges of text insertion

/// False edges of the system for insertion.
///
/// A class with a castle, not an actor: the `InputSystem` methods are synchronous - that’s how they are
/// is called by insertion, but the actor cannot be accessed synchronously.
final class FakeInputSystem: InputSystem, @unchecked Sendable {
    private let lock = NSLock()
    private var secureInput = false
    private var trusted = true
    private var frontmost: TargetApplication?
    private var activateResult = true
    /// What `heldModifiers()` will return on each call. Last element
    /// is repeated further.
    private var heldPlan: [CGEventFlags] = [[]]
    private var heldCalls = 0
    private var postError: TextInsertionError?
    private var pasteKey = CGKeyCode(kVK_ANSI_V)
    private var undoKey = CGKeyCode(kVK_ANSI_Z)
    private var keyAt: ContinuousClock.Instant?
    private var posted: [(keyCode: CGKeyCode, flags: CGEventFlags)] = []
    private var typed: [TypedKey] = []
    /// Runs after each typed key, outside the lock.
    var onType: (@Sendable () -> Void)?
    /// Runs after each post, outside the lock: a test plays the target here.
    var onPost: (@Sendable () -> Void)?
    /// Runs on each modifier poll, between the clipboard write and ⌘V.
    var onHeldModifiers: (@Sendable () -> Void)?
    /// Bringing an application forward puts it in front, as the system does.
    var activatePutsInFront = false
    /// The application a click put in front, and when. It has the keyboard at
    /// once; `frontmostApplication()` names it only 100 ms later.
    private var clicked: (application: TargetApplication, at: ContinuousClock.Instant)?
    /// The main thread has not heard of the click yet.
    private var isUnheard = false
    /// Who had the keyboard at each post.
    private var receivers: [TargetApplication?] = []

    let log: CallLog

    init(log: CallLog = CallLog()) {
        self.log = log
    }

    // MARK: Settings

    func setSecureInput(_ value: Bool) { withLock { secureInput = value } }
    func setTrusted(_ value: Bool) { withLock { trusted = value } }
    func setFrontmost(_ value: TargetApplication?) { withLock { frontmost = value; clicked = nil } }
    func click(_ application: TargetApplication) { withLock { clicked = (application, .now) } }
    /// The same, told on the main thread, as the real system does it.
    func clickHeardOnTheMainThread(_ application: TargetApplication) {
        withLock { clicked = (application, .now); isUnheard = true }
        DispatchQueue.main.async { [self] in withLock { isUnheard = false } }
    }
    func setActivateResult(_ value: Bool) { withLock { activateResult = value } }
    func setHeldPlan(_ plan: [CGEventFlags]) { withLock { heldPlan = plan.isEmpty ? [[]] : plan } }
    func setPostError(_ error: TextInsertionError?) { withLock { postError = error } }
    func setPasteKeyCode(_ keyCode: CGKeyCode) { withLock { pasteKey = keyCode } }
    func setUndoKeyCode(_ keyCode: CGKeyCode) { withLock { undoKey = keyCode } }
    /// The person types a letter.
    func typeALetter() { withLock { keyAt = .now } }

    // MARK: Observation

    var postedKeys: [(keyCode: CGKeyCode, flags: CGEventFlags)] { withLock { posted } }
    var receiversOfPosts: [TargetApplication?] { withLock { receivers } }
    var typedKeys: [TypedKey] { withLock { typed } }
    var heldModifiersCallCount: Int { withLock { heldCalls } }

    // MARK: InputSystem

    var isSecureInputEnabled: Bool { withLock { secureInput } }
    var isAccessibilityTrusted: Bool { withLock { trusted } }

    func frontmostApplication() -> TargetApplication? {
        withLock {
            if let clicked, !isUnheard, clicked.at.duration(to: .now) >= .milliseconds(100) {
                return clicked.application
            }
            return frontmost
        }
    }

    func secondsSinceAClick() -> TimeInterval {
        withLock { clicked.map { $0.at.duration(to: .now) / .seconds(1) } ?? .infinity }
    }

    func secondsSinceAKey() -> TimeInterval {
        withLock { keyAt.map { $0.duration(to: .now) / .seconds(1) } ?? .infinity }
    }

    func heldModifiers() -> CGEventFlags {
        let value = withLock {
            let value = heldPlan[min(heldCalls, heldPlan.count - 1)]
            heldCalls += 1
            return value
        }
        onHeldModifiers?()
        return value
    }

    func activate(_ target: TargetApplication) async -> Bool {
        log.record("activate")
        if activatePutsInFront { setFrontmost(target) }
        return withLock { activateResult }
    }

    func pasteKeyCode() async -> CGKeyCode { withLock { pasteKey } }
    func undoKeyCode() async -> CGKeyCode { withLock { undoKey } }

    func post(keyCode: CGKeyCode, flags: CGEventFlags) throws {
        log.record("post")
        if let error = withLock({ postError }) { throw error }
        withLock {
            posted.append((keyCode, flags))
            receivers.append(clicked?.application ?? frontmost)
        }
        onPost?()
    }

    func typedKeys(for text: String) async -> [TypedKey] { TypedKey.keys(for: text, places: [:]) }

    func type(_ key: TypedKey) async throws {
        withLock { typed.append(key) }
        onType?()
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

final class FakePasteboard: DictationPasteboard, @unchecked Sendable {
    /// When the target reads the dictation.
    enum ReadMode {
        /// Right after ⌘V: the first time anyone asks.
        case afterPaste
        case never
        /// After the last look and just before the restore takes the
        /// transaction: the read that races the verdict.
        case duringRestore
    }

    private let lock = NSLock()
    private var written: [String] = []
    private var error: TextInsertionError?
    private var restoreError: TextInsertionError?
    private var transactions: [PasteboardTransaction] = []
    private var readMode = ReadMode.afterPaste
    private var readAt: ContinuousClock.Instant?
    var onBegin: (@Sendable () -> Void)?

    let log: CallLog

    init(log: CallLog = CallLog()) {
        self.log = log
    }

    func setError(_ error: TextInsertionError?) {
        lock.lock()
        defer { lock.unlock() }
        self.error = error
    }

    func setRestoreError(_ error: TextInsertionError?) {
        lock.lock()
        defer { lock.unlock() }
        restoreError = error
    }

    func setReadMode(_ mode: ReadMode) {
        lock.lock()
        defer { lock.unlock() }
        readMode = mode
    }

    var writtenTexts: [String] {
        lock.lock()
        defer { lock.unlock() }
        return written
    }

    func beginHostOnlyWrite(_ text: String) throws -> PasteboardTransaction {
        log.record("pasteboard")
        lock.lock()
        let failure = error
        if failure == nil { written.append(text) }
        lock.unlock()
        if let failure { throw failure }
        let transaction = PasteboardTransaction()
        lock.lock()
        transactions.append(transaction)
        readAt = nil
        lock.unlock()
        onBegin?()
        return transaction
    }

    func firstRead(of transaction: PasteboardTransaction) -> ContinuousClock.Instant? {
        lock.lock()
        defer { lock.unlock() }
        switch readMode {
        case .afterPaste:
            if readAt == nil { readAt = .now }
            return readAt
        case .never:
            return nil
        case .duringRestore:
            return readAt
        }
    }

    func stillHolds(_ transaction: PasteboardTransaction) -> Bool { true }

    func restore(_ transaction: PasteboardTransaction) throws {
        log.record("restore")
        lock.lock()
        transactions.removeAll { $0 == transaction }
        if readMode == .duringRestore, readAt == nil { readAt = .now }
        let failure = restoreError
        lock.unlock()
        if let failure { throw failure }
    }
}

// MARK: - Dictation edges

actor FakeCapture: AudioCapturing {
    private(set) var session: DictationSessionID?
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var abortCount = 0
    /// Is the microphone listening right now.
    ///
    /// This is what the "recording light goes off when we're not listening" promise rests on:
    /// you need to check it not by the state on the screen, but by whether the capture is closed.
    private(set) var isRecording = false
    /// What to return as recording duration.
    ///
    /// Shorter than the limit - and the session will end without recognition. This is how it is checked
    /// full circle of dictation without touching the real model.
    private var duration: TimeInterval = 2.0
    private var lostAudio: Duration?
    /// The take's PCM, when a test needs to say what it sounded like.
    private var bufferedSamples: [Float]?
    private var liveAudioSink: (@Sendable ([Float]) -> Void)?

    private let file: URL
    /// Each take has a file of its own, as with the real microphone: the file of
    /// a take that History holds is deleted in the background, and one that is
    /// deleted late must not take the next take's sound with it.
    private var takeFile: URL {
        guard startCount > 1 else { return file }
        let name = file.deletingPathExtension().lastPathComponent
        return file.deletingLastPathComponent().appending(path: "\(name)-\(startCount).\(file.pathExtension)")
    }
    /// Whether sound is being kept out of the take right now.
    nonisolated let pause = OSAllocatedUnfairLock(initialState: false)
    nonisolated func setPaused(_ paused: Bool) -> Bool {
        pause.withLock { $0 = paused }
        return true
    }

    /// Keep the microphone opening until the test lets it, in the style of
    /// `FakeInserter`'s hold: what happens during `.preparing` can be seen.
    private var isHoldingStarts = false
    private var heldStarts: [CheckedContinuation<Void, Never>] = []

    init(file: URL) { self.file = file }

    func setDuration(_ value: TimeInterval) { duration = value }
    func setLostAudio(_ value: Duration?) { lostAudio = value }
    func setBufferedSamples(_ samples: [Float]?) { bufferedSamples = samples }
    func setLiveAudioSink(_ sink: (@Sendable ([Float]) -> Void)?) { liveAudioSink = sink }
    func emitLiveAudio(_ samples: [Float]) { liveAudioSink?(samples) }

    func takeBufferedSamples() async -> [Float]? { bufferedSamples }

    /// Whoever listens along while the take runs.
    private var liveSink: (@Sendable (LiveSegmentEvent) -> Void)?
    private(set) var streamsUnbrokenSpeechHistory: [Bool] = []

    func setLiveSegmentSink(_ sink: (@Sendable (LiveSegmentEvent) -> Void)?) async { liveSink = sink }
    func setStreamsUnbrokenSpeech(_ enabled: Bool) async { streamsUnbrokenSpeechHistory.append(enabled) }

    /// The person has said this so far.
    func hear(_ samples: [Float]) { liveSink?(.look(samples: samples, baseOffset: 0)) }

    /// The person has paused after this, and it is recognized while they go on.
    func commit(_ samples: [Float]) { liveSink?(.commit(samples)) }

    func startSpeculative(_ samples: [Float]) {
        liveSink?(.startSpeculative(samples: samples, baseOffset: 0))
    }

    func holdStarts() { isHoldingStarts = true }

    func releaseStarts() {
        isHoldingStarts = false
        let held = heldStarts
        heldStarts = []
        for start in held { start.resume() }
    }

    /// The same for the moment after: the microphone runs and hears nothing.
    private var isHoldingWake = false
    private var heldWakes: [CheckedContinuation<Void, Never>] = []
    var isWaitingForWake: Bool { !heldWakes.isEmpty }

    func holdWake() { isHoldingWake = true }

    func releaseWake() {
        isHoldingWake = false
        let held = heldWakes
        heldWakes = []
        for wake in held { wake.resume() }
    }

    func waitUntilAwake() async -> Bool {
        if isHoldingWake {
            await withCheckedContinuation { heldWakes.append($0) }
        }
        return true
    }

    func startRecording(session: DictationSessionID, disposition: RecordingDisposition) async throws -> URL {
        self.session = session
        return try await startRecording()
    }

    func startRecording() async throws -> URL {
        if isHoldingStarts {
            await withCheckedContinuation { heldStarts.append($0) }
        }
        startCount += 1
        isRecording = true
        return takeFile
    }

    func stopRecording() async throws -> (url: URL, duration: TimeInterval) {
        stopCount += 1
        isRecording = false
        // Real sound: a take that is cut off goes into the list with it.
        try writeAbandonedTestWAV(to: takeFile, sampleBytes: 32_000, isClosed: true)
        return (takeFile, duration)
    }

    func freezeRecording() async throws -> CapturedRecording {
        let recording = try await stopRecording()
        return CapturedRecording(
            url: recording.url, duration: recording.duration, samples: bufferedSamples, lostAudio: lostAudio
        )
    }

    func abortRecording() async {
        abortCount += 1
        isRecording = false
    }
}

actor FakeInserter: TextInserting {
    private(set) var destinations: [TargetApplication?] = []
    private(set) var insertedTexts: [String] = []
    private(set) var returnPresses = 0
    nonisolated(unsafe) var frontmost: TargetApplication?
    /// How to refuse. Insertion failure is not uncommon: protected input revoked
    /// access, closed recipient window.
    private var error: TextInsertionError?
    /// Keep the insertion open until the test lets it finish.
    ///
    /// In life, `.inserting` lasts as long as ⌘V takes in someone else's application -
    /// long enough for a person to press Escape. Without a hold, the state passes
    /// between two lines of the test, and what the application says at this moment
    /// cannot be checked at all.
    private var isHolding = false
    private var held: CheckedContinuation<Void, Never>?

    func setError(_ error: TextInsertionError?) { self.error = error }

    func holdInsertions() { isHolding = true }

    func releaseInsertions() {
        isHolding = false
        held?.resume()
        held = nil
    }

    func insert(_ text: String, into target: TargetApplication?) async throws {
        if isHolding {
            await withCheckedContinuation { continuation in
                held = continuation
            }
        }
        if let error { throw error }
        destinations.append(target)
        insertedTexts.append(text)
    }

    func pressReturn() async throws { returnPresses += 1 }

    private(set) var takenBack: [TargetApplication?] = []
    nonisolated(unsafe) var somebodyTyped = false
    nonisolated(unsafe) var typedAt: ContinuousClock.Instant?

    func takeBack(from target: TargetApplication?, writtenAt: ContinuousClock.Instant) async throws {
        if let error { throw error }
        takenBack.append(target)
    }

    nonisolated func hasTyped(since writtenAt: ContinuousClock.Instant) -> Bool {
        somebodyTyped || typedAt.map { $0 > writtenAt } == true
    }

    nonisolated func frontmostApplication() -> TargetApplication? { frontmost }

    private let readWaitLock = NSLock()
    nonisolated(unsafe) private var readWaitEndCount = 0
    /// How many times a press asked the insertion to stop waiting for a read.
    nonisolated var readWaitEnds: Int { readWaitLock.withLock { readWaitEndCount } }
    nonisolated func endTheReadWait() { readWaitLock.withLock { readWaitEndCount += 1 } }
}

actor FakeOverlay: OverlayPresenting {
    private(set) var presentedStates: [DictationState] = []
    private(set) var notices: [DictationNotice] = []
    private(set) var dismissCount = 0
    /// A panel that takes this long to draw one state, as a busy window
    /// server does: whatever is queued behind it lands late.
    private var slowDraw: (state: DictationState, delay: Duration)?

    func drawSlowly(_ state: DictationState, taking delay: Duration) {
        slowDraw = (state, delay)
    }

    func present(_ state: DictationState, elapsed: TimeInterval) async {
        presentedStates.append(state)
        if let slowDraw, slowDraw.state == state {
            try? await Task.sleep(for: slowDraw.delay)
        }
    }

    func dismiss() async { dismissCount += 1 }

    func presentNotice(_ notice: DictationNotice) async { notices.append(notice) }
}

// MARK: - Permissions and key monitor

/// Deliberately nonisolated: the permission poll reads these off the main
/// thread, exactly like the real TCC-backed implementation.
nonisolated final class FakePermissions: PermissionReading, @unchecked Sendable {
    var accessibilityGranted: Bool
    var microphoneGranted: Bool
    var microphoneRefused = false

    init(accessibility: Bool = true, microphone: Bool = true) {
        accessibilityGranted = accessibility
        microphoneGranted = microphone
    }
}

@MainActor
final class FakeMicrophonePermissionFlow {
    var requestResult = true
    private(set) var requestCount = 0
    private(set) var openSettingsCount = 0
    private(set) var activationCount = 0

    func request() async -> Bool {
        requestCount += 1
        return requestResult
    }

    func openSettings() {
        openSettingsCount += 1
    }

    func activateApplication() {
        activationCount += 1
    }
}

@MainActor
final class FakeAccessibilityManager: AccessibilityManaging {
    var requestResult = false
    var resetError: Error?
    var relaunchError: Error?

    private(set) var requestCount = 0
    private(set) var openSettingsCount = 0
    private(set) var revealApplicationCount = 0
    private(set) var resetCount = 0
    private(set) var relaunchCount = 0

    func requestAccess() -> Bool {
        requestCount += 1
        return requestResult
    }

    func openSettings() {
        openSettingsCount += 1
    }

    func revealApplication() {
        revealApplicationCount += 1
    }

    func resetAccess() async throws {
        resetCount += 1
        if let resetError { throw resetError }
    }

    func relaunchApplication() async throws {
        relaunchCount += 1
        if let relaunchError { throw relaunchError }
    }
}

// MARK: - Entire application

/// Dummy application environment.
///
/// Collected in one place so that different sets of checks do not disperse in
/// how the application sees the computer. Notification centers are their own here, not
/// system: the check should neither hear the real sleep of the machine nor wake it up
/// other people's subscribers.
/// A dummy field of someone else's application: counts how many times it has been looked into.
///
/// We count the captures, not the result: the promise “turned off means not
/// read” breaks down already when accessing the field, even if you throw away what you read.
@MainActor
final class FakeFocusedField: FocusedFieldReading {
    var value: String?
    var selected: String?
    private(set) var captured = 0
    private(set) weak var lastHandle: FocusedFieldHandle?

    func captureFocusedField() -> FocusedFieldHandle? {
        captured += 1
        let handle = FocusedFieldHandle { [weak self] in self?.value }
        lastHandle = handle
        return handle
    }

    func selectedText() -> String? { selected }
}

final class FakeOnDeviceIntelligence: OnDeviceIntelligenceServicing, @unchecked Sendable {
    private let lock = NSLock()
    var available = true
    var rewrittenResult = "Revised text."
    var summaryResult = MeetingSummary(
        overview: "Aligned on shipping the unified release.",
        decisions: ["Ship macOS and iOS together."],
        actionItems: ["Verify TestFlight build."],
        openQuestions: []
    )
    private(set) var lastRewrite: (text: String, instruction: String)?
    private(set) var lastSummarizeTranscript: String?

    var isAvailable: Bool { lock.withLock { available } }

    func rewrite(text: String, instruction: String) async throws -> String {
        try lock.withLock {
            guard available else { throw OnDeviceIntelligenceError.unavailable }
            lastRewrite = (text, instruction)
            return rewrittenResult
        }
    }

    func summarize(transcript: String, title: String?) async throws -> MeetingSummary {
        try lock.withLock {
            guard available else { throw OnDeviceIntelligenceError.unavailable }
            lastSummarizeTranscript = transcript
            return summaryResult
        }
    }
}

@MainActor
final class AppHarness {
    let root: URL
    let suiteName: String
    let defaults: UserDefaults
    let focusedField = FakeFocusedField()
    let clipboardRestoreReporter = ClipboardRestoreReporter()
    let permissions = FakePermissions()
    let microphonePermissionFlow = FakeMicrophonePermissionFlow()
    let accessibilityManager = FakeAccessibilityManager()
    let monitor = FakeHotkeyMonitor()
    let copyMonitor = FakeShortcutMonitor()
    let editSelectionMonitor = FakeShortcutMonitor()
    let intelligence = FakeOnDeviceIntelligence()
    let recordingMonitor = FakeShortcutMonitor()
    let screenRecordingMonitor = FakeShortcutMonitor()
    let momentFlagMonitor = FakeShortcutMonitor()
    var soundVolumeDriver: any SoundVolumeDriving = NoOpSoundVolumeDriver()
    var microphoneLevelDriver: any MicrophoneLevelDriving = NoOpMicrophoneLevelDriver()
    /// The engine imported files are transcribed with.
    let importEngine = ScriptedImportRecognizer()
    let overlay = FakeOverlay()
    let capture: FakeCapture
    var captureMemoryLimit: (@Sendable (DictationSessionID) -> Void)?
    /// What the application gave the capture to report a broken take with.
    var captureFailure: (@Sendable (DictationSessionID, AudioCaptureError) -> Void)?
    let meetingCapture = FakeMeetingCapture()
    let nextMeetingCapture = OSAllocatedUnfairLock<FakeMeetingCapture?>(initialState: nil)
    let screenCapture = FakeScreenRecordingCapture()
    let announcer = FakeAnnouncer()
    /// The pages the browser was asked to show.
    var openedPages: [URL] = []
    /// How often the Settings pane for system audio was asked for.
    var systemAudioSettingsOpened = 0
    let inserter = FakeInserter()
    let workspaceNotifications = NotificationCenter()
    let notifications = NotificationCenter()
    let downloader = BlockingModelDownloader()

    /// Zero - permission polling is disabled: in the check they are changed by us, not
    /// system.
    var permissionPollInterval: TimeInterval = 0
    var recoveryInsertionDeadline: Duration = .seconds(2)
    var engineWarmupRetryDelay: Duration? = .milliseconds(10)
    var idleUnloadDelayOverride: Duration?
    var recordingRecoveryCompatibilityGrace: TimeInterval = 60
    var recordingRecoveryMaintenanceRetryDelay: TimeInterval = 0.01
    var recordingRecoveryIdleScanInterval: TimeInterval = 60
    var cleanupLegacyAgentStaging: @Sendable () throws -> Void = {}
    var screenCameraPermission: Permissions.CaptureState = .granted
    var screenMicrophonePermission: Permissions.CaptureState = .granted
    /// What the person answers when macOS asks for the camera, and how often it asked.
    var cameraAnswer: Permissions.CaptureState = .granted
    var cameraRequests = 0
    var screenDisplays = [ScreenDisplayOption(id: 1, name: "Built-in Retina Display")]

    /// Every prompt the "Still recording?" capsule was asked to show.
    var stillRecordingPrompts: [AppState.StillRecordingPrompt?] = []

    init() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(
                path: "openramble-harness-\(UUID().uuidString)",
                directoryHint: .isDirectory
            )
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // Recovery state belongs to this harness, never the shared temp root.
        capture = FakeCapture(file: try AppPaths(root: root).takes().appending(path: "test-take.wav"))

        suiteName = "is.waiwai.dictation.tests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw CocoaError(.fileNoSuchFile)
        }
        self.defaults = defaults
        // The call offer watches this Mac's real microphone and apps. A test
        // must never put its banner on the screen of whoever runs the suite.
        defaults.set(false, forKey: "detectCalls")

        Self.sweepStaleTestDomains(except: suiteName)
    }

    /// Sweep up the settings files left over from previous runs.
    ///
    /// Cleaning at the end of the test does not take everything: the settings service writes out
    /// empty file to disk after the test is over, and catch up
    /// she can't. Therefore, we sweep at the beginning - by this moment all the past has already
    /// added. Without this, each run left a couple of dozen files in
    /// the developer’s personal folder, and during the work they accumulated nearly a thousand.
    private static func sweepStaleTestDomains(except current: String) {
        guard let library = try? FileManager.default.url(
            for: .libraryDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        ) else { return }

        let preferences = library.appending(path: "Preferences", directoryHint: .isDirectory)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: preferences,
            includingPropertiesForKeys: nil
        ) else { return }

        let prefix = "is.waiwai.dictation.tests."
        for entry in entries
        where entry.lastPathComponent.hasPrefix(prefix)
            && entry.lastPathComponent != "\(current).plist" {
            try? FileManager.default.removeItem(at: entry)
        }
    }

    func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        // The domain is removed from the settings, but the file remains: the settings service still
        // writes the empty plist to disk. One run - one file; in time
        // there were nearly a thousand of them working on the project. We remove the file too.
        if let preferences = try? FileManager.default.url(
            for: .libraryDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        ) {
            let file = preferences
                .appending(path: "Preferences", directoryHint: .isDirectory)
                .appending(path: "\(suiteName).plist", directoryHint: .notDirectory)
            try? FileManager.default.removeItem(at: file)
        }
        try? FileManager.default.removeItem(at: root)
    }

    /// What recognition “hears”. There is no real model in the test, and there is no answer
    /// the dictation would break off halfway and the path to the insertion would remain unchecked.
    let transcription = FakeTranscription()

    /// Engine for warming up. It is not needed for routine checks: without it, warming up
    /// is considered passed. It is set where the heating itself is checked.
    var warmUpEngine: (any ASREngineAdapting)?
    /// Full recognition lifecycle seam for readiness/generation tests.
    /// When present it takes precedence over the legacy in-process engine.
    var recognizer: (any DictationRecognizing)?
    /// Counts attention sounds without making one. A suite that can be heard
    /// is a suite nobody can run while working.
    let sounds = SilentSounds()

    /// Real edges for the stress lab, which runs the shipping path end to end.
    /// Every other suite leaves them nil and gets the fakes above.
    var makeCaptureOverride: ((
        URL,
        @escaping @Sendable (DictationSessionID, AudioCaptureError) -> Void,
        @escaping @Sendable ([Float]) -> Void,
        @escaping @Sendable (DictationSessionID) -> Void,
        @escaping @Sendable () -> AudioDeviceID?
    ) -> any AudioCapturing)?
    /// The microphone the capture asks for at each key-down, as the app
    /// handed it over.
    var captureInputDevice: (@Sendable () -> AudioDeviceID?)?
    /// Which microphones are plugged in, by UID. Nil asks Core Audio.
    var inputDevices: (@Sendable (String) -> AudioDeviceID?)?
    /// Optional A2DP Shield protected input device resolver override for tests.
    var protectedInputDeviceOverride: (@Sendable (AudioRoutingPolicy) -> AudioDeviceID?)?
    var inserterOverride: (any TextInserting)?
    var overlayOverride: (any OverlayPresenting)?
    var targetOverride: TargetApplication?
    /// What the Mac says about protected typing. Off, as on a quiet desk.
    var typingProtection = TypingProtection.off
    /// Every text the application put on the clipboard. Nothing here touches
    /// the real one.
    private(set) var copied: [String] = []
    var copyFailure: (any Error)?
    /// How long a press over waiting words is still a tap.
    var waitingTapLimit: Duration = .milliseconds(120)
    /// How long auto-copied words remain visible before fading away.
    var copiedDismissDelay: Duration = .seconds(30)
    /// How long auto-copied words linger after hover exits.
    var copiedHoverResumeDelay: Duration = .milliseconds(80)
    /// The Mac's keyboards. English only, as on most desks, so no suite sees
    /// Hebrew unless it asks.
    var keyboardLanguages = KeyboardLanguages(current: "en", enabled: ["en"])
    /// Where a test announces a switch of keyboards.
    let keyboardNotifications = NotificationCenter()
    /// What "Learn from my dictations" finds on this Mac. Without it there is no helper,
    /// as on an Intel Mac.
    var lessons: LessonCenter.Surroundings?
    /// The bridge to the MacBook's three microphones, as the app gives it to itself.
    var threeMicProvider: OreThreeMicProvider?
    /// Optional microphone UID override for per-microphone Voice Lock tests.
    var activeInputDeviceUIDOverride: (@Sendable (AudioDeviceID?) -> String?)?
    /// Optional hidden lip-reading test overrides (off by default so existing tests
    /// run with zero camera/reader work).
    var lipReadingBuildEnabled: Bool = AppEnvironment.readsLips(whileAtRest: [])
    /// The tests have everything, also what a version leaves at rest. What ships then says
    /// `AtRestTests`.
    var atRest: Set<String> = []
    var makeLipCameraOverride: (@Sendable () -> any LipCameraCapturing)?
    var makeLipJoinerOverride: (@Sendable (LipReadingPolicy.LocalModelPath) -> any LipPieceJoining)?
    var makeLipVoiceMatcherOverride: (@Sendable (LipReadingPolicy.LocalModelPath) -> (any LipVoiceMatching)?)?
    var makeLipLearnerOverride: (@Sendable (LipReadingPolicy.LocalModelPath, URL) -> (any LipMapAdapting)?)?
    var lipLearningSyncScorerOverride: (@Sendable ([Float], Int, EyesLearningCapture) -> (mouthMatchScore: Double, acousticCondition: LipReadingPolicy.AcousticCondition?)?)?
    var lipLearningDateProviderOverride: (@Sendable () -> Date)?
    var lipReadingClockOverride: (@Sendable () -> Double)?
    /// A busy Mac needs more than the app's second. No test here is about that second.
    var lipReadingDeadlineOverride: Duration = .seconds(30)
    var lipReadingLanguageDetectorOverride: (@Sendable (String) -> Bool)?

    func makeState() -> AppState {
        let state = makeStateWithScreenFacingPanels()
        // The "Still recording?" capsule and its microphone look are real
        // screen and Core Audio work; a test records what would be shown.
        state.stillRecordingPresenter = { [weak self] prompt in self?.stillRecordingPrompts.append(prompt) }
        state.otherMicrophoneProbe = { false }
        // Everybody on a MacBook is offered the lip reader now. Whether the suite runs on one
        // must not matter, so a test that is about a MacBook says so.
        state.voicePack.isMacBook = false
        state.doubtsItsModel = false
        // No page of a test reaches the tester's Downloads or browser.
        state.pagesFolder = root
        state.openPage = { [weak self] page in self?.openedPages.append(page) }
        return state
    }

    private func makeStateWithScreenFacingPanels() -> AppState {
        AppState(
            environment: AppEnvironment(
                defaults: defaults,
                paths: AppPaths(root: root),
                permissions: permissions,
                accessibilityManager: accessibilityManager,
                hotkeyMonitor: monitor,
                lastTakeShortcutMonitor: copyMonitor,
                recordingShortcutMonitor: recordingMonitor,
                screenRecordingShortcutMonitor: screenRecordingMonitor,
                editSelectionShortcutMonitor: editSelectionMonitor,
                momentFlagShortcutMonitor: momentFlagMonitor,
                soundVolumeDriver: soundVolumeDriver,
                microphoneLevelDriver: microphoneLevelDriver,
                protectedInputDevice: protectedInputDeviceOverride ?? { _ in nil },
                intelligence: intelligence,
                inserter: inserterOverride ?? inserter,
                targetApplicationSnapshot: { [inserter, targetOverride] in
                    targetOverride ?? inserter.frontmostApplication()
                },
                overlay: overlayOverride ?? overlay,
                // Silent by design. The application sources are compiled into
                // this bundle, so a real `SystemSounds` here plays Submarine
                // through the speakers of whoever runs the suite — once per
                // failure path, across hundreds of tests.
                makeSounds: { [sounds] _ in sounds },
                makeCapture: makeCaptureOverride ?? { [weak self, capture] _, failure, _, memoryLimit, device in
                    self?.captureFailure = failure
                    self?.captureMemoryLimit = memoryLimit
                    self?.captureInputDevice = device
                    return capture
                },
                inputDevice: inputDevices ?? AudioInputDevices.deviceID(forUID:),
                transcribe: { [transcription] _ in
                    { _ in
                        transcription.count()
                        if let delay = transcription.delay {
                            try await Task.sleep(for: delay)
                        }
                        if let error = transcription.error { throw error }
                        return ASRResult(
                            text: transcription.text,
                            words: transcription.words,
                            audioDuration: 2,
                            processingDuration: 0.05,
                            usedSpeakerConditioning: transcription.usedSpeakerConditioning,
                            engineRun: 1
                        )
                    }
                },
                recoveryInsertionDeadline: recoveryInsertionDeadline,
                engineWarmupRetryDelay: engineWarmupRetryDelay,
                idleUnloadDelayOverride: idleUnloadDelayOverride,
                recordingRecoveryCompatibilityGrace: recordingRecoveryCompatibilityGrace,
                recordingRecoveryMaintenanceRetryDelay: recordingRecoveryMaintenanceRetryDelay,
                recordingRecoveryIdleScanInterval: recordingRecoveryIdleScanInterval,
                permissionPollInterval: permissionPollInterval,
                modelDownloader: downloader,
                requestMicrophoneAccess: { [permissions, microphonePermissionFlow] in
                    let granted = await microphonePermissionFlow.request()
                    if granted { permissions.microphoneGranted = true }
                    return granted
                },
                openMicrophoneSettings: { [microphonePermissionFlow] in
                    microphonePermissionFlow.openSettings()
                },
                activateApplication: { [microphonePermissionFlow] in
                    microphonePermissionFlow.activateApplication()
                },
                workspaceNotifications: workspaceNotifications,
                notifications: notifications,
                localTranscriber: recognizer ?? warmUpEngine.map { LocalTranscriber(engine: $0) },
                importRecognizer: importEngine,
                focusedFieldReader: focusedField,
                clipboardRestoreReporter: clipboardRestoreReporter,
                cleanupLegacyAgentStaging: cleanupLegacyAgentStaging,
                makeMeetingCapture: { [meetingCapture, nextMeetingCapture] directory, _, includeSystemAudio, onLevels, onSegment, _ in
                    let meetingCapture = nextMeetingCapture.withLock { next in
                        defer { next = nil }
                        return next ?? meetingCapture
                    }
                    meetingCapture.onLevels = onLevels
                    meetingCapture.prepare(directory: directory, includeSystemAudio: includeSystemAudio, onSegment: onSegment)
                    return meetingCapture
                },
                makeScreenMeetingCapture: { [meetingCapture] directory, _, _, includeSystemAudio, _, _, onSegment, _ in
                    meetingCapture.prepare(directory: directory, includeSystemAudio: includeSystemAudio, onSegment: onSegment)
                    return meetingCapture
                },
                makeScreenRecordingCapture: { [screenCapture] directory, options, onFailure, onBubbleChange in
                    screenCapture.onFailure = onFailure
                    screenCapture.configure(directory: directory, options: options, onBubbleChange: onBubbleChange)
                    return screenCapture
                },
                readScreenCapturePermissionState: { [weak self] in
                    (
                        self?.screenCameraPermission ?? .granted,
                        self?.screenMicrophonePermission ?? .granted
                    )
                },
                listScreenDisplays: { [weak self] in self?.screenDisplays ?? [] },
                announcer: announcer,
                openSystemAudioSettings: { [weak self] in self?.systemAudioSettingsOpened += 1 },
                requestCamera: { [weak self] in
                    guard let self else { return false }
                    cameraRequests += 1
                    screenCameraPermission = cameraAnswer
                    return cameraAnswer == .granted
                },
                // Inaudible in the app; silent in the suite all the same.
                playSystemAudioProbe: {},
                // Remove rather than trash: a suite that fills the developer's
                // Trash with fixtures is a suite nobody wants to run.
                trashItem: { try FileManager.default.removeItem(at: $0) },
                typingProtection: { [weak self] in self?.typingProtection ?? .off },
                typingProtectionPollInterval: .milliseconds(10),
                copyText: { [weak self] text in
                    if let failure = self?.copyFailure { throw failure }
                    self?.copied.append(text)
                },
                waitingTapLimit: waitingTapLimit,
                copiedDismissDelay: copiedDismissDelay,
                copiedHoverResumeDelay: copiedHoverResumeDelay,
                keyboardLanguages: { [weak self] in
                    self?.keyboardLanguages ?? KeyboardLanguages(current: "en", enabled: ["en"])
                },
                keyboardNotifications: keyboardNotifications,
                activeInputDeviceUID: activeInputDeviceUIDOverride ?? AudioInputDevices.recordingUID(of:),
                lipReadingBuildEnabled: lipReadingBuildEnabled,
                makeLipCamera: makeLipCameraOverride,
                makeLipJoiner: makeLipJoinerOverride,
                makeLipVoiceMatcher: makeLipVoiceMatcherOverride,
                makeLipLearner: makeLipLearnerOverride,
                lipLearningSyncScorer: lipLearningSyncScorerOverride,
                lipLearningDateProvider: lipLearningDateProviderOverride ?? { Date() },
                lipReadingClock: lipReadingClockOverride ?? { LipMonotonicClock.seconds() },
                lipReadingDeadline: lipReadingDeadlineOverride,
                lipReadingLanguageDetector: lipReadingLanguageDetectorOverride ?? SecondEars.isEnglish
            ).learning(in: lessons, atRest: atRest, microphones: threeMicProvider)
        )
    }

    /// The person switches keyboards, and the Mac says so.
    func switchKeyboard(to language: String) {
        keyboardLanguages.current = language
        keyboardNotifications.post(name: KeyboardLanguages.changes[0], object: nil)
    }

    /// The optional Hebrew model, verified and on disk.
    func installHebrewModelMarker() throws {
        try installMarker(for: try ModelManifest.bundledHebrew())
    }

    /// Where the Hebrew model would be installed under this harness.
    func hebrewModelDirectory() throws -> URL {
        try ModelInstallLayout(manifest: try ModelManifest.bundledHebrew(), root: try AppPaths(root: root).models()).modelDirectory
    }

    /// The 14 MB CoreML speaker diarization bundle, verified and on disk.
    func installDiarizationModelMarker() throws {
        try installMarker(for: try ModelManifest.bundledDiarization())
    }

    /// The real one, cloned like the voice.
    func installDiarizationModel(cloningFrom engineDirectory: URL) throws {
        try installMarker(for: try ModelManifest.bundledDiarization(), cloningFrom: engineDirectory)
    }

    /// The teacher behind "Learn from my dictations", verified and on disk.
    func installLessonTeacherMarker() throws {
        try installMarker(for: try ModelManifest.bundledLessonTeacher())
    }

    /// Where the speaker diarization model would be installed under this harness.
    func diarizationModelDirectory() throws -> URL {
        try ModelInstallLayout(manifest: try ModelManifest.bundledDiarization(), root: try AppPaths(root: root).models()).modelDirectory
    }

    /// Expand the test inventory and the label of the finished model.
    ///
    /// Sparse files: logical size matches manifest, but blocks on
    /// 483 MB does not occupy the disk. Marker captures the same size/mtime that
    /// records a production installation that has passed SHA check.
    func installModelMarker() throws {
        try installMarker(for: try ModelManifest.bundled())
    }

    /// The real model, cloned from an installed engine folder. A clone on APFS
    /// costs no space and leaves the source untouched.
    func installModel(cloningFrom engineDirectory: URL) throws {
        try installMarker(for: try ModelManifest.bundled(), cloningFrom: engineDirectory)
    }

    /// A Mac updated from the release before: only the model the current one replaced.
    func installPreviousModelMarker() throws {
        guard let previous = try ModelManifest.bundledPrevious() else { throw CocoaError(.fileNoSuchFile) }
        try installMarker(for: previous)
    }

    /// A Mac holding the earlier packaging of Voice v3 (pre-HF GGUF header metadata).
    func installEquivalentModelMarker() throws {
        guard let equivalent = try ModelManifest.bundledEquivalentCurrent() else {
            throw CocoaError(.fileNoSuchFile)
        }
        try installMarker(for: equivalent)
    }

    /// Where the equivalent earlier Voice v3 packaging would be installed under this harness.
    func equivalentModelDirectory() throws -> URL {
        guard let manifest = try ModelManifest.bundledEquivalentCurrent() else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try ModelInstallLayout(manifest: manifest, root: try AppPaths(root: root).models()).installedDirectory
    }

    /// Where the previous model would be installed under this harness.
    func previousModelDirectory() throws -> URL {
        guard let manifest = try ModelManifest.bundledPrevious() else { throw CocoaError(.fileNoSuchFile) }
        return try ModelInstallLayout(manifest: manifest, root: try AppPaths(root: root).models()).modelDirectory
    }

    private func installMarker(for manifest: ModelManifest, cloningFrom source: URL? = nil) throws {
        let paths = AppPaths(root: root)
        let layout = try ModelInstallLayout(manifest: manifest, root: try paths.models())
        try FileManager.default.createDirectory(
            at: layout.engineDirectory,
            withIntermediateDirectories: true
        )
        var installedFiles: [ModelReadyMarker.InstalledFile] = []
        for file in manifest.files {
            let url = layout.engineDirectory.appending(path: file.path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            if let source {
                try FileManager.default.copyItem(at: source.appending(path: file.path), to: url)
            } else {
                _ = FileManager.default.createFile(atPath: url.path, contents: nil)
                let handle = try FileHandle(forWritingTo: url)
                try handle.truncate(atOffset: UInt64(file.byteCount))
                try handle.close()
            }
            let values = try url.resourceValues(forKeys: [.contentModificationDateKey])
            installedFiles.append(
                .init(
                    path: file.path,
                    byteCount: file.byteCount,
                    modifiedAt: values.contentModificationDate,
                    identity: SecondEarFileStamp(of: url)
                )
            )
        }
        let marker = ModelReadyMarker(
            manifest: manifest,
            verifiedAt: Date(),
            installedFiles: installedFiles.sorted { $0.path < $1.path }
        )
        try JSONEncoder().encode(marker).write(to: layout.readyMarker)
    }
}

private extension AppEnvironment {
    func learning(
        in lessons: LessonCenter.Surroundings?, atRest: Set<String>, microphones: OreThreeMicProvider?
    ) -> AppEnvironment {
        var environment = self
        (environment.lessons, environment.atRest, environment.threeMicProvider) = (lessons, atRest, microphones)
        return environment
    }
}

// MARK: - Interface voice

/// Dummy VoiceOver.
///
/// Real advertisements go into the system and do not come back: without this
/// substitutions cannot be checked for any of them, and for a blind person they
/// there is the entire dictation interface.
@MainActor
final class FakeAnnouncer: AccessibilityAnnouncing {
    private(set) var announcements: [(message: String, urgent: Bool)] = []
    /// How many times the microphone-open tone played.
    private(set) var cues = 0

    var messages: [String] { announcements.map(\.message) }

    func announce(_ message: String, urgent: Bool) {
        announcements.append((message, urgent))
    }

    func playCue() {
        cues += 1
    }

    /// Forget what was said. Needed where one ad is checked, and before it
    /// Others were heard on the case.
    func reset() {
        announcements = []
        cues = 0
    }
}

// MARK: - Loading the model

/// A loader that doesn’t go anywhere and doesn’t let go until it’s allowed.
///
/// Needed to catch the application in the “loading” state and see
/// what other screens are doing with it at this moment.
final class BlockingModelDownloader: ModelDownloading, @unchecked Sendable {
    private let lock = NSLock()
    private var started = false
    private var released = false
    private var terminalError: ModelDownloadError = .cancelled
    private var urls: [URL] = []

    var hasStarted: Bool { lock.withLock { started } }
    /// Every address a download was asked from, in order.
    var requestedURLs: [URL] { lock.withLock { urls } }

    func release(throwing error: ModelDownloadError = .cancelled) {
        lock.withLock {
            terminalError = error
            released = true
        }
    }

    func download(
        from url: URL,
        expectedBytes: Int64,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws -> URL {
        lock.withLock {
            started = true
            urls.append(url)
        }

        onProgress(expectedBytes / 2)

        while !lock.withLock({ released }) {
            try await Task.sleep(for: .milliseconds(5))
        }

        // The released download ends with cancellation: bring the installation to
        // there is nothing to check the amounts here - there are no real model files.
        throw lock.withLock { terminalError }
    }
}

@MainActor
final class FakeHotkeyMonitor: HotkeyMonitoring {
    // Hardware state can change independently of callback delivery.
    var isKeyDown = true
    var pressedAt: ContinuousClock.Instant?
    var releasedAt: ContinuousClock.Instant?
    var onPress: (() -> Void)?
    var onRelease: (() -> Void)?
    var onDoubleTap: (() -> Void)?
    var onSingleTapWhileHandsFree: (() -> Void)?
    var onAbortShortcut: (() -> Void)?
    var onEscape: (() -> Void)?

    var isHandsFreeActive = false
    private(set) var isRunning = false
    private(set) var hotkey: DictationHotkey?
    private(set) var startCount = 0
    private(set) var stopCount = 0

    func setHotkey(_ hotkey: DictationHotkey) { self.hotkey = hotkey }

    func start() {
        startCount += 1
        isRunning = true
    }

    func stop() {
        stopCount += 1
        isRunning = false
    }
}


/// Pre-known recognition response.
final class FakeTranscription: @unchecked Sendable {
    var text = "Ping test"
    var usedSpeakerConditioning = false
    /// Word timings, for the takes where a pause matters.
    var words: [ASRResult.Word] = []
    var error: (any Error)?
    var delay: Duration?

    private let counted = OSAllocatedUnfairLock(initialState: 0)
    /// How often a dictation asked for its words, whatever came of it.
    var calls: Int { counted.withLock { $0 } }
    func count() { counted.withLock { $0 += 1 } }
}

/// An engine for which Core ML does not load, although the model files on disk are intact.
///
/// Exactly this kind of failure happens in life: the SHA-256 check passed, but the loading
/// fell into the neuromodule. Inspection of the disk cannot detect this condition.
final class FailingASREngine: ASREngineAdapting, @unchecked Sendable {
    func loadModels(from directory: URL) async throws {
        throw ASREngineError.modelsUnavailable("Core ML failed loading")
    }

    func transcribe(samples: [Float]) async throws -> ASRResult {
        throw ASREngineError.modelsNotLoaded
    }

    func unload() async {}
}

/// A healthy model behind a worker generation that times out transiently.
/// This is deliberately an app-layer transport error, not
/// `ASREngineError.modelsUnavailable`: verified files must survive it.
final class TransientWarmupASREngine: ASREngineAdapting, @unchecked Sendable {
    private let lock = NSLock()
    private var failuresRemaining: Int
    private var _loadAttempts = 0
    private var _inferences = 0

    init(failures: Int) {
        failuresRemaining = failures
    }

    var loadAttempts: Int { lock.withLock { _loadAttempts } }
    var inferences: Int { lock.withLock { _inferences } }

    func loadModels(from directory: URL) async throws {
        let shouldFail = lock.withLock {
            _loadAttempts += 1
            guard failuresRemaining > 0 else { return false }
            failuresRemaining -= 1
            return true
        }
        if shouldFail { throw ASREngineError.inferenceFailed("scripted load failure") }
    }


    func transcribe(samples: [Float]) async throws -> ASRResult {
        lock.withLock { _inferences += 1 }
        return ASRResult(text: "", audioDuration: 1, processingDuration: 0)
    }

    func unload() async {}
}

/// The importer's own engine, scripted: it says which model it was asked to
/// load and how many pieces it was given, and answers each with its number.
actor ScriptedImportRecognizer: DictationRecognizing {
    private(set) var prepared: [URL] = []
    private(set) var unloads = 0
    private(set) var decodes = 0
    private(set) var decodedSamples: [Int] = []
    private var loaded: URL?
    private var failsEveryDecode = false
    private var failsToLoad = false
    private var refused: String?
    private var held: CheckedContinuation<Void, Never>?
    private var holdsNextDecode = false
    private var heldDecode: Int?
    private var lines: [String] = []

    /// Every list of taught words handed over, in order.
    private(set) var vocabularies: [[String]] = []
    func setVocabulary(_ terms: [String]) { vocabularies.append(terms) }

    /// The languages handed over last, nil when none ever were.
    private(set) var languages: [String]?
    func setLanguages(_ codes: [String]) { languages = codes }

    var isPrepared: Bool { loaded != nil }
    var isBusy: Bool { false }
    /// A decode is waiting for `releaseDecode()`.
    var isDecodeWaiting: Bool { held != nil }

    func failEveryDecode() { failsEveryDecode = true }
    func failToLoad() { failsToLoad = true }
    /// Refuse the folders with this in their path, and open every other one.
    func refuse(_ part: String) { refused = part }
    func holdNextDecode() { holdsNextDecode = true }
    /// Hold the decode with this number, counting from one.
    func holdDecode(_ number: Int) { heldDecode = number }
    /// What each decode answers, in order, instead of its number.
    var detectsSpeech = false
    func hearSpeech() { detectsSpeech = true }
    func hasSpeechAfter(cutSample: Int, in samples: [Float]) async throws -> Bool? { detectsSpeech ? true : nil }

    func script(_ lines: [String]) { self.lines = lines }

    func releaseDecode() {
        held?.resume()
        held = nil
    }

    func prepare(modelDirectory: URL) async throws {
        if let refused, modelDirectory.path.contains(refused) { throw ASREngineError.modelsUnavailable("scripted") }
        if failsToLoad { throw ASREngineError.modelsUnavailable("scripted") }
        prepared.append(modelDirectory)
        loaded = modelDirectory
    }

    func transcribe(fileURL: URL) async throws -> ASRResult {
        throw ASREngineError.modelsNotLoaded
    }

    func transcribe(samples: [Float]) async throws -> ASRResult {
        guard loaded != nil else { throw ASREngineError.modelsNotLoaded }
        decodes += 1
        let number = decodes
        decodedSamples.append(samples.count)
        if holdsNextDecode || heldDecode == number {
            holdsNextDecode = false
            heldDecode = nil
            await withCheckedContinuation { held = $0 }
        }
        if failsEveryDecode { throw ASREngineError.inferenceFailed("scripted", code: -1) }
        let text = lines.indices.contains(number - 1) ? lines[number - 1] : "Piece \(number)."
        return ASRResult(text: text, audioDuration: Double(samples.count) / 16_000, processingDuration: 0)
    }

    func warmUpInference() async throws {}

    func unload() async {
        unloads += 1
        loaded = nil
    }

    func unloadIfIdle() async -> Bool { false }
}

actor ReadinessControlledRecognizer: DictationRecognizing {
    nonisolated let hasSpeakerConditioning: Bool
    /// Whose voice each file was read with, nothing where it was read without one.
    private(set) var personsAskedFor: [SpeakerConditioning?] = []

    init(hasSpeakerConditioning: Bool = false) { self.hasSpeakerConditioning = hasSpeakerConditioning }

    func transcribe(fileURL: URL, speakerConditioning: SpeakerConditioning?) async throws -> ASRResult {
        personsAskedFor.append(speakerConditioning)
        return try await transcribe(fileURL: fileURL)
    }

    private var prepared = false
    private(set) var warmUps = 0
    /// How many times the engine was actually asked to load the model.
    ///
    /// Separate from `warmUps`: the reported first-run stall is precisely the
    /// case where nothing ever asked, so "was it asked at all" has to be
    /// observable on its own.
    private(set) var prepares = 0
    private var observer: AsyncStream<Bool>.Continuation?
    private var holdsNextIdleUnload = false
    private var idleUnloadHold: CheckedContinuation<Void, Never>?

    var isIdleUnloadWaiting: Bool { idleUnloadHold != nil }

    func holdNextIdleUnload() { holdsNextIdleUnload = true }

    func finishIdleUnload() {
        idleUnloadHold?.resume()
        idleUnloadHold = nil
    }

    var isPrepared: Bool { prepared }
    var isBusy: Bool { false }

    /// How long the engine says it has rested. `nil`, like an engine that has
    /// never run, unless a test scripts it.
    private(set) var idleDuration: Duration?

    func setIdle(_ idle: Duration?) { idleDuration = idle }

    func readinessChanges() -> AsyncStream<Bool> {
        AsyncStream { continuation in
            observer = continuation
            continuation.yield(prepared)
        }
    }

    func prepare(modelDirectory: URL) async throws { prepares += 1 }

    /// What a file decode answers: "Recognize again" reads a take's kept audio.
    private var fileResult = ASRResult(text: "", audioDuration: 1, processingDuration: 0)
    private var fileHandler: (@Sendable (URL) async throws -> ASRResult)?
    private(set) var fileDecodes = 0

    func setFileResult(_ result: ASRResult) { fileResult = result }
    func setFileHandler(_ handler: (@Sendable (URL) async throws -> ASRResult)?) { fileHandler = handler }

    func transcribe(fileURL: URL) async throws -> ASRResult {
        fileDecodes += 1
        if let fileHandler { return try await fileHandler(fileURL) }
        return fileResult
    }

    /// What a sample-based decode answers, and whether it fails instead.
    private var samplesText = ""
    private var samplesError: (any Error)?
    private(set) var sampleDecodes = 0

    func setSamplesText(_ text: String) { samplesText = text }
    func setSamplesError(_ error: (any Error)?) { samplesError = error }

    /// Answers for the next sample decodes, in order, before `samplesText`.
    private var nextSamples: [ASRResult] = []
    func setNextSamples(_ results: [ASRResult]) { nextSamples = results }

    /// Let a note finish recording while its last answer is still in flight.
    private var holdsNextSample = false
    private var sampleHold: CheckedContinuation<Void, Never>?
    var isSampleWaiting: Bool { sampleHold != nil }
    func holdNextSample() { holdsNextSample = true }
    func finishSample() {
        sampleHold?.resume()
        sampleHold = nil
    }

    func transcribe(samples: [Float]) async throws -> ASRResult {
        sampleDecodes += 1
        if let samplesError { throw samplesError }
        let answer = nextSamples.isEmpty
            ? ASRResult(text: samplesText, audioDuration: 1, processingDuration: 0)
            : nextSamples.removeFirst()
        if holdsNextSample {
            holdsNextSample = false
            await withCheckedContinuation { sampleHold = $0 }
        }
        return answer
    }

    func warmUpInference() async throws {
        warmUps += 1
        setReady(true)
    }

    func unload() async {
        setReady(false)
    }

    func unloadIfIdle() async -> Bool {
        if holdsNextIdleUnload {
            holdsNextIdleUnload = false
            await withCheckedContinuation { idleUnloadHold = $0 }
        }
        setReady(false)
        return true
    }

    func setReady(_ value: Bool) {
        prepared = value
        observer?.yield(value)
    }
}

/// The attention sound, counted instead of played.
///
/// The application sources are compiled directly into this test bundle, so
/// anything that reaches `SystemSounds` reaches the speakers of whoever is
/// running the suite. Hundreds of tests exercise failure paths; the result was
/// a run that blurted Submarine at the person watching it.
final class SilentSounds: Sounding, @unchecked Sendable {
    private let lock = NSLock()
    private var played = 0

    var playCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return played
    }

    func playAttention() async {
        lock.withLock { played += 1 }
    }
}


/// Stands in for the shortcut watcher.
@MainActor
final class FakeShortcutMonitor: ShortcutMonitoring {
    var onPress: (() -> Void)?
    private(set) var isRunning = false
    private(set) var shortcut: KeyCombination?

    func setShortcut(_ shortcut: KeyCombination?) {
        self.shortcut = shortcut
        if shortcut == nil { isRunning = false }
    }

    func start() { if shortcut != nil { isRunning = true } }
    func stop() { isRunning = false }
}

// MARK: - Recording edges

/// Records nothing and answers instantly, so the recording flow — start, the
/// live timer, stop, filing — can be checked without a microphone.
final class FakeMeetingCapture: MeetingCapturing, @unchecked Sendable {
    private let lock = NSLock()
    var microphoneUIDs: @Sendable (Range<Int>) -> Set<String?> = { _ in [nil] }
    func microphoneUIDs(in frames: Range<Int>) -> Set<String?> { microphoneUIDs(frames) }
    private var current: MeetingCapture.State = .idle
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var pauseCount = 0
    private(set) var resumeCount = 0
    /// Where the app asked it to record, and whether it asked for the other side.
    private(set) var directory: URL?
    private(set) var includeSystemAudio: Bool?
    private var onSegment: (@Sendable (MeetingSegmentRef) -> Void)?
    /// Where the app wants to hear how loud both sides are.
    var onLevels: (@Sendable (MeetingCapture.Levels) -> Void)?
    /// What `health(of: .system)` reports.
    var systemHealth = MeetingCapture.ChannelHealth.none
    /// What `health(of: .microphone)` reports. Default is a working mic so
    /// existing tests of the other side do not also look like a dead You.
    var microphoneHealth = MeetingCapture.ChannelHealth(
        everDeliveredBuffers: true, everDeliveredAudio: true, lastBlockAt: .now, lastAudibleAt: .now
    )
    private(set) var recoverCount = 0
    private(set) var recoverSystemAudioCount = 0
    private(set) var healthReadCount = 0
    /// What `stop()` reports.
    var frames = 32_000
    var endReason: MeetingEndReason = .stoppedByUser
    var startError: MeetingCapture.Failure?
    var duringStart: (@MainActor @Sendable () async -> Void)?

    func prepare(directory: URL, includeSystemAudio: Bool, onSegment: @escaping @Sendable (MeetingSegmentRef) -> Void) {
        lock.withLock {
            self.directory = directory
            self.includeSystemAudio = includeSystemAudio
            self.onSegment = onSegment
            committedFrames = 0
        }
    }

    func health(of channel: MeetingChannel) async -> MeetingCapture.ChannelHealth {
        lock.withLock {
            healthReadCount += 1
            return channel == .system ? systemHealth : microphoneHealth
        }
    }

    func recoverMicrophone() async {
        lock.withLock { recoverCount += 1 }
    }

    func recoverSystemAudio() async {
        lock.withLock { recoverSystemAudioCount += 1 }
    }

    /// The final summary can cover more audio than we have written so far.
    private var committedFrames = 0
    var recordedThrough: Int {
        get { lock.withLock { committedFrames } }
        set { lock.withLock { committedFrames = newValue } }
    }

    /// Hand the app a stretch of the file, as the real recorder would.
    func emitSegment(_ segment: MeetingSegmentRef) {
        let handler = lock.withLock {
            committedFrames = max(committedFrames, segment.endFrame)
            return onSegment
        }
        handler?(segment)
    }

    func start() async throws {
        try lock.withLock {
            if let startError { throw startError }
            startCount += 1
            current = .recording
        }
        await duringStart?()
    }

    func pause() async throws {
        lock.withLock {
            pauseCount += 1
            current = .paused
        }
    }

    func resume() async throws {
        lock.withLock {
            resumeCount += 1
            current = .recording
        }
    }

    func stop() async throws -> MeetingCapture.Summary {
        lock.withLock {
            stopCount += 1
            current = .stopped
            return MeetingCapture.Summary(
                frameCount: frames,
                duration: Double(frames) / 16_000,
                microphoneDeviceName: "Fake Microphone",
                microphoneEverDeliveredBuffers: microphoneHealth.everDeliveredBuffers,
                microphoneEverDeliveredAudio: microphoneHealth.everDeliveredAudio,
                systemAudio: SystemAudioSummary(
                    wasRequested: includeSystemAudio ?? false,
                    everDeliveredBuffers: systemHealth.everDeliveredBuffers,
                    everDeliveredAudio: systemHealth.everDeliveredAudio,
                    outputTransport: includeSystemAudio == true ? "fake" : nil
                ),
                gaps: [],
                pauses: [],
                endReason: endReason
            )
        }
    }

    var frameCount: Int {
        get async { lock.withLock { frames } }
    }

    var state: MeetingCapture.State {
        get async { lock.withLock { current } }
    }
}

private final class FakeScreenAudioSink: MeetingAudioBlockSink, @unchecked Sendable {
    func receive(microphone: [Float], system: [Float], startFrame: Int) {}
    func anchor(hostNanoseconds: UInt64, frame: Int) {}
}

@MainActor
final class FakeScreenRecordingCapture: ScreenRecordingCapturing {
    let audioSink: any MeetingAudioBlockSink = FakeScreenAudioSink()
    private(set) var outputURL: URL?
    private(set) var displayName: String? = "Built-in Retina Display"
    private(set) var preparedCount = 0
    private(set) var startCount = 0
    private(set) var pauseCount = 0
    private(set) var resumeCount = 0
    private(set) var stopCount = 0
    private(set) var cameraUpdates: [Bool] = []
    private(set) var cameraEnded = false
    var onFailure: (@Sendable (String) -> Void)?
    var prepareError: Error?
    var startError: Error?
    var resumeError: Error?
    var stopError: Error?
    private var directory: URL?
    private var options = ScreenRecordingOptions()
    private var onBubbleChange: (@MainActor (ScreenRecordingOptions) -> Void)?

    func configure(
        directory: URL,
        options: ScreenRecordingOptions,
        onBubbleChange: @escaping @MainActor (ScreenRecordingOptions) -> Void
    ) {
        self.directory = directory
        self.options = options
        self.onBubbleChange = onBubbleChange
        cameraEnded = false
    }

    func prepare() async throws {
        preparedCount += 1
        if let prepareError { throw prepareError }
    }

    func start() async throws {
        startCount += 1
        if let startError { throw startError }
    }

    func pause() async throws { pauseCount += 1 }
    func resume() async throws {
        resumeCount += 1
        if let resumeError { throw resumeError }
    }

    func stop() async throws {
        stopCount += 1
        if let stopError { throw stopError }
        guard let directory else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: MeetingStore.videoFileName)
        _ = FileManager.default.createFile(atPath: url.path, contents: Data([0, 0, 0, 1]))
        outputURL = url
    }

    func endCamera() { cameraEnded = true }

    func updateCameraEnabled(_ enabled: Bool) async throws {
        cameraUpdates.append(enabled)
        options.cameraEnabled = enabled
        onBubbleChange?(options)
    }

    func updateBubblePosition(_ position: NormalizedPoint) {
        options.bubblePosition = position
        onBubbleChange?(options)
    }
}

extension OverlayModel {
    /// A voice for three seconds. No clock runs in a view that no window shows, so a picture of it had no lines.
    func growLines() {
        let field = size.reeds, now = CACurrentMediaTime()
        updateInputLevel(0.8)
        reeds.turn(to: .listening)
        for frame in 0..<180 {
            reeds.level = 0.8
            reeds.move(
                width: field.size.width / field.zoom, height: field.size.height / field.zoom, at: now - 3 + Double(frame) / 60
            )
        }
    }
}
