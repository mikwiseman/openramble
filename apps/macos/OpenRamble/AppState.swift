import AVFoundation
import AppKit
import Combine
import ServiceManagement
import DictationAudio
import DictationCore
import Foundation
import LocalASR
import RambleDevices
import SwiftUI
import VoiceLessons
import os

/// Field diagnostics for the engine — numbers and reasons only, never words.
///
/// This is how the warm/cold latency distribution and every unload decision
/// get verified against reality after a release, from the unified log alone.
/// The network gate separately enforces that no transcript text is ever
/// logged.
let engineLog = Logger(subsystem: "is.waiwai.dictation", category: "engine")

extension Duration {
    /// Seconds as a plain Double, for logging and arithmetic.
    var appSeconds: Double {
        Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}

/// Await worker-owned model preparation without transferring the caller's
/// cancellation to it. The dictation controller may abandon its short
/// foreground wait, while the persistent worker must be allowed to finish a
/// healthy load/specialization for the next take.
func awaitOwnedEnginePreparation(
    _ operation: @escaping @Sendable () async throws -> Void
) async throws {
    let owned = Task { try await operation() }
    try await owned.value
}

/// The edges of the system from which the application is built.
///
/// Here is exactly what cannot be touched in the test: user settings, folders on
/// disk, issued permissions, microphone, other people's applications and screen. In the application
/// real implementations are substituted, in the test - fake ones.
@MainActor
public struct AppEnvironment {
    public var defaults: UserDefaults
    public var paths: AppPaths
    public var permissions: any PermissionReading
    public var accessibilityManager: any AccessibilityManaging
    public var hotkeyMonitor: any HotkeyMonitoring
    /// A second watcher, for the shortcut that copies the last dictation.
    ///
    /// Its own monitor rather than another callback on the first: that one
    /// watches a bare modifier being held, this one watches a chord being
    /// pressed. Different events, different machinery.
    public var lastTakeShortcutMonitor: (any ShortcutMonitoring)?
    /// A third watcher, for the shortcut that starts and stops a recording.
    public var recordingShortcutMonitor: (any ShortcutMonitoring)?
    /// A fourth, for the shortcut that opens the screen recording choices.
    public var screenRecordingShortcutMonitor: (any ShortcutMonitoring)?
    /// A fifth, for on-device Edit Mode over selected text.
    public var editSelectionShortcutMonitor: (any ShortcutMonitoring)?
    /// A sixth, for dropping a Moment Flag (`⌃⌘M`) during dictations or meetings.
    public var momentFlagShortcutMonitor: (any ShortcutMonitoring)?
    /// A seventh, for dual-action Shape/Command dictation.
    /// Local media transport driver for auto-pausing playback during dictation.
    public var mediaTransportDriver: any MediaTransportDriving
    /// The volume of the Mac's own sound, turned down during dictation.
    public var soundVolumeDriver: any SoundVolumeDriving
    /// How far the microphone is turned up, in the sound settings of the Mac.
    public var microphoneLevelDriver: any MicrophoneLevelDriving
    /// Active-only Spacebar interceptor while hands-free dictation is running.
    public var spacebarPauseInterceptor: any SpacebarPauseIntercepting
    /// Resolves an A2DP-safe non-Bluetooth input device when Bluetooth audio protection is on.
    public var protectedInputDevice: @Sendable (AudioRoutingPolicy) -> AudioDeviceID?
    /// Strictly on-device Apple Foundation Models service for Edit Mode & summaries.
    public var intelligence: any OnDeviceIntelligenceServicing
    public var inserter: any TextInserting
    /// Lock-only destination snapshot maintained ahead of the hotkey. The
    /// shipping path never asks AppKit/WindowServer synchronously after the
    /// microphone has started.
    public var targetApplicationSnapshot: @Sendable () -> TargetApplication?
    public var overlay: any OverlayPresenting
    /// Builds the attention sound, given the live "sounds enabled" reading.
    ///
    /// A factory rather than a value because the setting is read at play time,
    /// and injected rather than constructed inside `setUp` because the
    /// application sources are compiled straight into the test bundle: a
    /// directly built `SystemSounds` meant every suite exercising a failure
    /// path played Submarine through the speakers of whoever ran the tests.
    /// A test must not be audible.
    public var makeSounds: @MainActor (@escaping @MainActor () -> Bool) -> any Sounding
    /// Capture factory: recording folder, crash handler, live microphone
    /// samples used by the recording waveform, the memory-limit handler, and
    /// the microphone to record through, asked again at every take.
    public var makeCapture: (
        URL,
        @escaping @Sendable (DictationSessionID, AudioCaptureError) -> Void,
        @escaping @Sendable ([Float]) -> Void,
        @escaping @Sendable (DictationSessionID) -> Void,
        @escaping @Sendable () -> AudioDeviceID?
    ) -> any AudioCapturing
    /// Which device a stored microphone UID names right now, or `nil` when
    /// that microphone is not connected. A system edge, so a test can plug
    /// and unplug one.
    public var inputDevice: @Sendable (String) -> AudioDeviceID?
    /// Resolves the active recording microphone's stable UID (either the
    /// explicit chosen device or the current system default). Injectable so
    /// tests never touch CoreAudio hardware.
    public var activeInputDeviceUID: @Sendable (AudioDeviceID?) -> String?
    /// How to recognize. Same system edge as microphone and insert: in
    /// in the application this is a model on disk, in the test this is a previously known answer. Without
    /// this seam, the entire dictation path in the application could not be checked
    /// at all - the tests only reached the start of recording.
    /// Recognition factory: give it the engine folder, get back the call that
    /// recognizes one recording.
    public var transcribe: (@escaping @Sendable () -> URL) -> @Sendable (URL) async throws -> ASRResult
    /// Retry insertion is a system edge too. Keep it injectable so the app
    /// and tests share the same bounded state transition.
    public var recoveryInsertionDeadline: Duration
    /// A worker timeout is not evidence that verified model files are bad.
    /// Preparation retries forever with a backoff ladder; this scale keeps the
    /// suite from sleeping production-scale intervals (nil = the real ladder).
    public var engineWarmupRetryDelay: Duration?
    /// Warning-tier rewarm settle window; injectable for the same reason.
    /// Test-only override for the one-hour idle-unload countdown, which
    /// suites never sleep through.
    public var idleUnloadDelayOverride: Duration?
    /// Crash-recovery timing is injectable so launch-to-idle maintenance can
    /// be proven without sleeping for the production compatibility window.
    public var recordingRecoveryCompatibilityGrace: TimeInterval
    public var recordingRecoveryMaintenanceRetryDelay: TimeInterval
    public var recordingRecoveryIdleScanInterval: TimeInterval
    /// How often to request permissions in the busiest mode. Zero - do not poll.
    public var permissionPollInterval: TimeInterval
    /// How to download the model. The only network that the application has.
    public var modelDownloader: any ModelDownloading
    /// System microphone prompt and the app/window transition that follows it.
    public var requestMicrophoneAccess: () async -> Bool
    public var openMicrophoneSettings: () -> Void
    public var activateApplication: () -> Void
    /// Desktop notifications: sleep and wake.
    public var workspaceNotifications: NotificationCenter
    /// General notification center: the audio device change comes from there.
    public var notifications: NotificationCenter
    /// The only production recognition lifecycle. Production owns the model
    /// in a private child process; tests may inject an in-process fake engine.
    public var localTranscriber: (any DictationRecognizing)?
    /// The engine imported files are transcribed with: a second one, so a
    /// file never takes the dictation engine or changes its model. See
    /// `RecordingImporter`.
    public var importRecognizer: (any DictationRecognizing)?
    /// How to read the field in which you inserted it. The only thing the app reads
    /// at other people’s windows, so there is a seam: “turned off means we can’t read” otherwise
    /// there is nothing to prove, but you will have to prove it in the README.
    public var focusedFieldReader: any FocusedFieldReading
    /// Where the inserter reports a clipboard it could not put back.
    public var clipboardRestoreReporter: ClipboardRestoreReporter
    /// One-release upgrade cleanup for voice files staged by the retired MCP
    /// helper. Test environments default to a no-op and never touch the real
    /// user's Darwin temporary directory.
    public var cleanupLegacyAgentStaging: @Sendable () throws -> Void
    /// How to record a long take — a meeting or a voice note — into a
    /// directory: given the directory, the preferred microphone, a level
    /// callback for the meters and a failure callback.
    public typealias MeetingCaptureFactory = (
        URL,
        AudioDeviceID?,
        Bool,
        @escaping @Sendable (MeetingCapture.Levels) -> Void,
        @escaping @Sendable (MeetingSegmentRef) -> Void,
        @escaping @Sendable (MeetingCapture.Failure) -> Void
    ) -> any MeetingCapturing
    public var makeMeetingCapture: MeetingCaptureFactory
    /// Screen recordings use the same meeting capture pipeline, with its
    /// aligned PCM also fed into the movie's AAC track. Kept as a separate
    /// factory so existing audio-only test seams and callers remain stable.
    public typealias ScreenMeetingCaptureFactory = (
        URL,
        AudioDeviceID?,
        Bool,
        Bool,
        (any MeetingAudioBlockSink)?,
        @escaping @Sendable (MeetingCapture.Levels) -> Void,
        @escaping @Sendable (MeetingSegmentRef) -> Void,
        @escaping @Sendable (MeetingCapture.Failure) -> Void
    ) -> any MeetingCapturing
    public var makeScreenMeetingCapture: ScreenMeetingCaptureFactory
    /// Builds the ScreenCaptureKit side of a screen recording.
    public typealias ScreenRecordingFactory = (
        URL,
        ScreenRecordingOptions,
        @escaping @Sendable (String) -> Void,
        @escaping @MainActor (ScreenRecordingOptions) -> Void
    ) -> any ScreenRecordingCapturing
    public var makeScreenRecordingCapture: ScreenRecordingFactory
    /// Privacy status and display discovery are injected so the screen flow
    /// can be tested without asking the test runner for TCC access or taking
    /// a real display snapshot.
    public typealias ScreenCapturePermissionStateReader = @MainActor () -> (
        camera: Permissions.CaptureState,
        microphone: Permissions.CaptureState
    )
    public var readScreenCapturePermissionState: ScreenCapturePermissionStateReader
    public var listScreenDisplays: @MainActor () async throws -> [ScreenDisplayOption]
    /// Spoken state changes the person cannot see — a meter that stopped.
    public var announcer: any AccessibilityAnnouncing
    public var openSystemAudioSettings: @MainActor () -> Void
    public var requestCamera: @MainActor () async -> Bool
    /// The inaudible tone that asks whether the other side can be heard.
    /// Played again every ten seconds while the answer is no, so a
    /// permission granted a moment after the first ask is noticed without
    /// waiting for someone on the call to speak.
    public var playSystemAudioProbe: @Sendable () -> Void

    /// The other side of the call, where this macOS can record it.
    public static func makeSystemAudioSource() -> (any MeetingAudioSource)? {
        if #available(macOS 14.2, *) { return SystemAudioTapSource() }
        return nil
    }
    /// Deleting a recording is a move to the Trash. Injectable so a test
    /// removes its fixtures instead of filling the developer's Trash.
    public var trashItem: @Sendable (URL) throws -> Void
    /// Whether typing is protected right now, and by which app. Injectable
    /// because the real answer is whatever the Mac running the suite is doing.
    public var typingProtection: @MainActor () -> TypingProtection
    /// How often that is asked again while protected words wait.
    public var typingProtectionPollInterval: Duration
    /// Puts words on this Mac's clipboard and no other device's. Injectable so
    /// a test never overwrites what its developer had copied.
    public var copyText: @MainActor (String) throws -> Void
    /// How long the key is held over waiting words before it means "dictate
    /// again" instead of "do what the block says".
    public var waitingTapLimit: Duration
    /// How long auto-copied words stay on the take block before fading away.
    public var copiedDismissDelay: Duration
    /// How long the copied block lingers after the pointer leaves it.
    public var copiedHoverResumeDelay: Duration
    /// The languages of this Mac's keyboards. Injectable because the real
    /// answer is whatever keyboard the developer running the suite has on.
    public var keyboardLanguages: @MainActor () -> KeyboardLanguages
    /// Where keyboard switches are announced: the distributed center.
    public var keyboardNotifications: NotificationCenter
    /// Whether this version includes the "Read my lips" camera path. The lips are asked
    /// only about a whisper that three microphones aimed at, so they rest with those. No
    /// page, menu or sentence turns them on then, nothing opens their camera, and the stored
    /// switch (`lipReadingEnabled`) stays as it is.
    ///
    /// Where the version has it, the switch still stays OFF by default so nothing runs,
    /// reads files, checks camera TCC, or allocates memory until the person turns it on.
    static func readsLips(whileAtRest atRest: Set<String>) -> Bool { !atRest.contains(Experiment.aimAtMe.id) }
    public static let defaultLipReadingBuildEnabled = readsLips(whileAtRest: Experiment.atRest)
    public var lipReadingBuildEnabled: Bool
    /// Optional lazy lip-camera factory (nil creates one `LipCameraCapture`
    /// only when the hidden switch is turned on).
    public var makeLipCamera: (@Sendable () -> any LipCameraCapturing)?
    /// Optional lazy lip-joiner factory (for tests and engine wiring).
    public var makeLipJoiner: (@Sendable (LipReadingPolicy.LocalModelPath) -> any LipPieceJoining)?
    /// Optional lazy lip-voice matcher factory (for tests; nil loads local
    /// `ore_sync` weights beside the lip reader's model when present).
    public var makeLipVoiceMatcher: (@Sendable (LipReadingPolicy.LocalModelPath) -> (any LipVoiceMatching)?)?
    /// Optional lazy lip-learner factory (for tests; nil opens local `ORMINE01` via `OreLipLearner`).
    public var makeLipLearner: (@Sendable (LipReadingPolicy.LocalModelPath, URL) -> (any LipMapAdapting)?)?
    /// Optional sync scorer override for lip-learning tests (nil uses `OreLipSyncScorer`).
    public var lipLearningSyncScorer: (@Sendable ([Float], Int, EyesLearningCapture) -> (mouthMatchScore: Double, acousticCondition: LipReadingPolicy.AcousticCondition?)?)?
    /// Optional calendar date provider for lip-learning tests (UTC calendar day only).
    public var lipLearningDateProvider: @Sendable () -> Date
    /// Monotonic seconds clock shared by lip capture and take alignment.
    public var lipReadingClock: @Sendable () -> Double
    /// Post-ear deadline budget for lip reading (default 1 s).
    public var lipReadingDeadline: Duration
    /// Language verifier for English utterances >= 4 words.
    public var lipReadingLanguageDetector: @Sendable (String) -> Bool
    /// What "Learn from my dictations" needs of this Mac. `nil` where the app has no
    /// helper to learn with, and in a test that is about something else.
    var lessons: LessonCenter.Surroundings?
    /// The bridge to the MacBook's three microphones. Nil while they rest.
    var threeMicProvider: OreThreeMicProvider?
    /// What this version leaves at rest. A test may have all of it.
    var atRest = Experiment.atRest
    #if arch(arm64) && RAMBLE_THREE_MIC_TRIAL
    var testMicrophones: ThreeMicTrial?
    #endif
    /// Shared with the worker supervisor so its off-main recovery loop can
    /// read the pressure tier without hopping through AppState.

    public init(
        defaults: UserDefaults,
        paths: AppPaths,
        permissions: any PermissionReading,
        accessibilityManager: any AccessibilityManaging,
        hotkeyMonitor: any HotkeyMonitoring,
        lastTakeShortcutMonitor: (any ShortcutMonitoring)? = nil,
        recordingShortcutMonitor: (any ShortcutMonitoring)? = nil,
        screenRecordingShortcutMonitor: (any ShortcutMonitoring)? = nil,
        editSelectionShortcutMonitor: (any ShortcutMonitoring)? = nil,
        momentFlagShortcutMonitor: (any ShortcutMonitoring)? = nil,
        mediaTransportDriver: any MediaTransportDriving = NoOpMediaTransportDriver(),
        soundVolumeDriver: any SoundVolumeDriving = NoOpSoundVolumeDriver(),
        microphoneLevelDriver: any MicrophoneLevelDriving = NoOpMicrophoneLevelDriver(),
        spacebarPauseInterceptor: any SpacebarPauseIntercepting = NoOpSpacebarPauseInterceptor(),
        protectedInputDevice: @escaping @Sendable (AudioRoutingPolicy) -> AudioDeviceID? = { _ in nil },
        intelligence: any OnDeviceIntelligenceServicing = OnDeviceIntelligence(),
        inserter: any TextInserting,
        targetApplicationSnapshot: @escaping @Sendable () -> TargetApplication? = { nil },
        overlay: any OverlayPresenting,
        makeSounds: @escaping @MainActor (@escaping @MainActor () -> Bool) -> any Sounding
            = { SystemSounds(enabled: $0) },
        makeCapture: @escaping (
            URL,
            @escaping @Sendable (DictationSessionID, AudioCaptureError) -> Void,
            @escaping @Sendable ([Float]) -> Void,
            @escaping @Sendable (DictationSessionID) -> Void,
            @escaping @Sendable () -> AudioDeviceID?
        ) -> any AudioCapturing,
        inputDevice: @escaping @Sendable (String) -> AudioDeviceID? = AudioInputDevices.deviceID(forUID:),
        transcribe: @escaping (@escaping @Sendable () -> URL) -> @Sendable (URL) async throws -> ASRResult,
        recoveryInsertionDeadline: Duration = TextInserter.insertionDeadline,
        engineWarmupRetryDelay: Duration? = nil,
        idleUnloadDelayOverride: Duration? = nil,
        recordingRecoveryCompatibilityGrace: TimeInterval = 60,
        recordingRecoveryMaintenanceRetryDelay: TimeInterval = 5,
        recordingRecoveryIdleScanInterval: TimeInterval = 60,
        permissionPollInterval: TimeInterval,
        modelDownloader: any ModelDownloading,
        requestMicrophoneAccess: @escaping () async -> Bool,
        openMicrophoneSettings: @escaping () -> Void,
        activateApplication: @escaping () -> Void,
        workspaceNotifications: NotificationCenter,
        notifications: NotificationCenter,
        localTranscriber: (any DictationRecognizing)? = nil,
        importRecognizer: (any DictationRecognizing)? = nil,
        focusedFieldReader: any FocusedFieldReading = SystemFocusedFieldReader(),
        clipboardRestoreReporter: ClipboardRestoreReporter,
        cleanupLegacyAgentStaging: @escaping @Sendable () throws -> Void = {},
        makeMeetingCapture: @escaping MeetingCaptureFactory = { directory, device, includeSystemAudio, onLevels, onSegment, onFailure in
            MeetingCapture(
                directory: directory,
                microphone: MicrophoneAudioSource(preferredInputDeviceID: device),
                systemAudio: includeSystemAudio ? AppEnvironment.makeSystemAudioSource() : nil,
                onLevels: onLevels,
                onSegment: onSegment,
                onFailure: onFailure
            )
        },
        makeScreenMeetingCapture: @escaping ScreenMeetingCaptureFactory = { directory, device, includeMicrophone, includeSystemAudio, audioSink, onLevels, onSegment, onFailure in
            MeetingCapture(
                directory: directory,
                microphone: includeMicrophone ? MicrophoneAudioSource(preferredInputDeviceID: device) : nil,
                systemAudio: includeSystemAudio ? AppEnvironment.makeSystemAudioSource() : nil,
                onLevels: onLevels,
                onSegment: onSegment,
                onFailure: onFailure,
                audioSink: audioSink
            )
        },
        makeScreenRecordingCapture: @escaping ScreenRecordingFactory = { directory, options, onFailure, onBubbleChange in
            ScreenRecordingCapture(
                directory: directory,
                options: options,
                onFailure: onFailure,
                onBubbleChange: onBubbleChange
            )
        },
        readScreenCapturePermissionState: @escaping ScreenCapturePermissionStateReader = {
            (Permissions.cameraCaptureState, Permissions.microphoneCaptureState)
        },
        listScreenDisplays: @escaping @MainActor () async throws -> [ScreenDisplayOption] = {
            try await ScreenRecordingCapture.displays()
        },
        announcer: any AccessibilityAnnouncing = SystemAccessibilityAnnouncer(),
        openSystemAudioSettings: @escaping @MainActor () -> Void = { Permissions.openSystemAudioSettings() },
        requestCamera: @escaping @MainActor () async -> Bool = { await Permissions.requestCamera() },
        playSystemAudioProbe: @escaping @Sendable () -> Void = SystemAudioProbe.play,
        trashItem: @escaping @Sendable (URL) throws -> Void = {
            try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
        },
        typingProtection: @escaping @MainActor () -> TypingProtection = { TypingProtection.current() },
        typingProtectionPollInterval: Duration = .milliseconds(700),
        copyText: @escaping @MainActor (String) throws -> Void = { try HostOnlyPasteboard().copyHostOnly($0) },
        waitingTapLimit: Duration = .milliseconds(600),
        copiedDismissDelay: Duration = .seconds(5),
        copiedHoverResumeDelay: Duration = .milliseconds(1800),
        keyboardLanguages: @escaping @MainActor () -> KeyboardLanguages = { KeyboardLanguages.system() },
        keyboardNotifications: NotificationCenter = DistributedNotificationCenter.default(),
        activeInputDeviceUID: @escaping @Sendable (AudioDeviceID?) -> String? = AudioInputDevices.recordingUID(of:),
        lipReadingBuildEnabled: Bool = AppEnvironment.defaultLipReadingBuildEnabled,
        makeLipCamera: (@Sendable () -> any LipCameraCapturing)? = nil,
        makeLipJoiner: (@Sendable (LipReadingPolicy.LocalModelPath) -> any LipPieceJoining)? = nil,
        makeLipVoiceMatcher: (@Sendable (LipReadingPolicy.LocalModelPath) -> (any LipVoiceMatching)?)? = nil,
        makeLipLearner: (@Sendable (LipReadingPolicy.LocalModelPath, URL) -> (any LipMapAdapting)?)? = nil,
        lipLearningSyncScorer: (@Sendable ([Float], Int, EyesLearningCapture) -> (mouthMatchScore: Double, acousticCondition: LipReadingPolicy.AcousticCondition?)?)? = nil,
        lipLearningDateProvider: @escaping @Sendable () -> Date = { Date() },
        lipReadingClock: @escaping @Sendable () -> Double = { LipMonotonicClock.seconds() },
        lipReadingDeadline: Duration = LipReadingPolicy.defaultDeadline,
        lipReadingLanguageDetector: (@Sendable (String) -> Bool)? = nil
    ) {
        self.defaults = defaults
        self.paths = paths
        self.permissions = permissions
        self.accessibilityManager = accessibilityManager
        self.hotkeyMonitor = hotkeyMonitor
        self.lastTakeShortcutMonitor = lastTakeShortcutMonitor
        self.recordingShortcutMonitor = recordingShortcutMonitor
        self.screenRecordingShortcutMonitor = screenRecordingShortcutMonitor
        self.editSelectionShortcutMonitor = editSelectionShortcutMonitor
        self.momentFlagShortcutMonitor = momentFlagShortcutMonitor
        self.mediaTransportDriver = mediaTransportDriver
        self.soundVolumeDriver = soundVolumeDriver
        self.microphoneLevelDriver = microphoneLevelDriver
        self.spacebarPauseInterceptor = spacebarPauseInterceptor
        self.protectedInputDevice = protectedInputDevice
        self.intelligence = intelligence
        self.inserter = inserter
        self.targetApplicationSnapshot = targetApplicationSnapshot
        self.overlay = overlay
        self.makeSounds = makeSounds
        self.makeCapture = makeCapture
        self.inputDevice = inputDevice
        self.activeInputDeviceUID = activeInputDeviceUID
        self.transcribe = transcribe
        self.recoveryInsertionDeadline = recoveryInsertionDeadline
        self.engineWarmupRetryDelay = engineWarmupRetryDelay
        self.idleUnloadDelayOverride = idleUnloadDelayOverride
        self.recordingRecoveryCompatibilityGrace = recordingRecoveryCompatibilityGrace
        self.recordingRecoveryMaintenanceRetryDelay = recordingRecoveryMaintenanceRetryDelay
        self.recordingRecoveryIdleScanInterval = recordingRecoveryIdleScanInterval
        self.permissionPollInterval = permissionPollInterval
        self.modelDownloader = modelDownloader
        self.requestMicrophoneAccess = requestMicrophoneAccess
        self.openMicrophoneSettings = openMicrophoneSettings
        self.activateApplication = activateApplication
        self.workspaceNotifications = workspaceNotifications
        self.notifications = notifications
        self.localTranscriber = localTranscriber
        self.importRecognizer = importRecognizer
        self.focusedFieldReader = focusedFieldReader
        self.clipboardRestoreReporter = clipboardRestoreReporter
        self.cleanupLegacyAgentStaging = cleanupLegacyAgentStaging
        self.makeMeetingCapture = makeMeetingCapture
        self.makeScreenMeetingCapture = makeScreenMeetingCapture
        self.makeScreenRecordingCapture = makeScreenRecordingCapture
        self.readScreenCapturePermissionState = readScreenCapturePermissionState
        self.listScreenDisplays = listScreenDisplays
        self.trashItem = trashItem
        self.typingProtection = typingProtection
        self.typingProtectionPollInterval = typingProtectionPollInterval
        self.copyText = copyText
        self.waitingTapLimit = waitingTapLimit
        self.copiedDismissDelay = copiedDismissDelay
        self.copiedHoverResumeDelay = copiedHoverResumeDelay
        self.keyboardLanguages = keyboardLanguages
        self.keyboardNotifications = keyboardNotifications
        self.announcer = announcer
        self.openSystemAudioSettings = openSystemAudioSettings
        self.requestCamera = requestCamera
        self.playSystemAudioProbe = playSystemAudioProbe
        self.lipReadingBuildEnabled = lipReadingBuildEnabled
        self.makeLipCamera = makeLipCamera
        self.makeLipJoiner = makeLipJoiner
        self.makeLipVoiceMatcher = makeLipVoiceMatcher
        self.makeLipLearner = makeLipLearner
        self.lipLearningSyncScorer = lipLearningSyncScorer
        self.lipLearningDateProvider = lipLearningDateProvider
        self.lipReadingClock = lipReadingClock
        self.lipReadingDeadline = lipReadingDeadline
        self.lipReadingLanguageDetector = lipReadingLanguageDetector ?? { SecondEars.isEnglish($0) }
    }

    /// What opens the MacBook's three microphones, or nil while they rest: then a take, spoken
    /// or whispered, goes the ordinary way with nothing of it beside it.
    static func threeMicrophones(
        isEnabled: @escaping @Sendable () -> Bool, atRest: Set<String> = Experiment.atRest,
        defaults: UserDefaults = .standard
    ) -> OreThreeMicProvider? {
        guard !atRest.contains(Experiment.aimAtMe.id) else { return nil }
        // Foundation's settings may be read from any thread.
        nonisolated(unsafe) let defaults = defaults
        return OreThreeMicProvider(
            isEnabled: isEnabled,
            joinMode: { ThreeMicSettings.joinMode(in: defaults) },
            isWhisperOwnerEnabled: { EarlyAccess(in: defaults, atRest: atRest).tries(.whisperOwner) },
            aimsAtMe: { EarlyAccess(in: defaults, atRest: atRest).tries(.aimAtMe, onlyMe: $0) }
        )
    }

    /// Real edges are what a working application is built from.
    public static func system() -> AppEnvironment {
        let transcriber = LocalTranscriber()
        let restoreReporter = ClipboardRestoreReporter()
        let visit = WritingVisit()
        let activeApplication = ActiveApplicationSnapshot(visit: visit)
        var inserter = TextInserter(restoreReporter: restoreReporter, visit: visit)
        inserter.currentSendItPolicy = { SendItTargetPolicy.saved(in: .standard) }
        let sharedMicrophoneFeed = SharedMicrophoneFeed()
        #if arch(arm64) && RAMBLE_THREE_MIC_TRIAL
        let testMicrophones = ThreeMicTrial()
        let tryThree: @Sendable () -> Bool = { testMicrophones.enabled(in: .standard) }
        #else
        let tryThree: @Sendable () -> Bool = { ThreeMicSettings.isEnabled(in: .standard) }
        #endif
        let threeMicProvider = threeMicrophones(isEnabled: tryThree)
        var environment = AppEnvironment(
            defaults: .standard,
            paths: .standard(),
            permissions: SystemPermissions(),
            accessibilityManager: SystemAccessibilityManager(),
            hotkeyMonitor: GlobalHotkeyMonitor(),
            // Carbon hot keys, all three: the one kind of shortcut that still
            // fires while typing is protected, and that the app in front does
            // not also receive. Record used to be an event monitor: ⌃⌘R
            // started a recording and ran the project in Xcode at once.
            lastTakeShortcutMonitor: CarbonShortcutMonitor(identifier: 1),
            recordingShortcutMonitor: CarbonShortcutMonitor(identifier: 2),
            screenRecordingShortcutMonitor: CarbonShortcutMonitor(identifier: 3),
            editSelectionShortcutMonitor: CarbonShortcutMonitor(identifier: 4),
            momentFlagShortcutMonitor: CarbonShortcutMonitor(identifier: 5),
            mediaTransportDriver: SystemMediaTransportDriver(),
            soundVolumeDriver: SystemSoundVolumeDriver(),
            microphoneLevelDriver: SystemMicrophoneLevelDriver(),
            spacebarPauseInterceptor: SystemSpacebarPauseInterceptor(),
            protectedInputDevice: AudioInputDevices.protectedInputDeviceID(policy:),
            inserter: inserter,
            targetApplicationSnapshot: { activeApplication.current() },
            overlay: DictationOverlay(),
            makeSounds: { SystemSounds(enabled: $0) },
            makeCapture: {
                MicrophoneCapture(
                    directory: $0,
                    onFailure: $1,
                    onSamples: $2,
                    onMemoryLimitReached: $3,
                    preferredInputDevice: $4,
                    sharedMicrophoneFeed: sharedMicrophoneFeed,
                    threeMicProvider: threeMicProvider
                )
            },
            transcribe: { engineDirectory in
                return { url in
                    // Measured, because this is the last span on the dictation
                    // path that nothing timed. `prepare` runs before every
                    // single recognition, and the `prepare` already in the
                    // speed line is a different call on a different path — so
                    // this one could take seconds while that one read 0.00.
                    let readyAt = ContinuousClock.now
                    try await transcriber.prepare(modelDirectory: engineDirectory())
                    let prepared = readyAt.duration(to: .now)
                    let result = try await transcriber.transcribe(dictationURL: url, speakerConditioning: nil)
                    return ASRResult(
                        text: result.text,
                        words: result.words,
                        audioDuration: result.audioDuration,
                        processingDuration: result.processingDuration,
                        engineDispatchDuration: result.engineDispatchDuration,
                        queueingDuration: result.queueingDuration
                            + Double(prepared.components.seconds)
                            + Double(prepared.components.attoseconds) / 1e18,
                        decodingDuration: result.decodingDuration,
                        melDuration: result.melDuration,
                        encodeDuration: result.encodeDuration,
                        decodeDuration: result.decodeDuration,
                        usedSpeakerConditioning: result.usedSpeakerConditioning
                    )
                }
            },
            permissionPollInterval: 1,
            modelDownloader: URLSessionModelDownloader(),
            requestMicrophoneAccess: { await Permissions.requestMicrophone() },
            openMicrophoneSettings: Permissions.openMicrophoneSettings,
            activateApplication: { NSApplication.shared.activate() },
            workspaceNotifications: NSWorkspace.shared.notificationCenter,
            notifications: .default,
            localTranscriber: transcriber,
            importRecognizer: LocalTranscriber(),
            clipboardRestoreReporter: restoreReporter,
            cleanupLegacyAgentStaging: {
                try LegacyAgentStagingCleanup.removeAbandonedAudio(
                    bundleIdentifier: Bundle.main.bundleIdentifier
                        ?? "is.waiwai.dictation"
                )
            },
            makeMeetingCapture: { directory, device, includeSystemAudio, onLevels, onSegment, onFailure in
                MeetingCapture(
                    directory: directory,
                    microphone: MicrophoneAudioSource(preferredInputDeviceID: device),
                    systemAudio: includeSystemAudio ? AppEnvironment.makeSystemAudioSource() : nil,
                    onLevels: onLevels,
                    onSegment: onSegment,
                    onFailure: onFailure,
                    sharedMicrophoneFeed: sharedMicrophoneFeed
                )
            },
            makeScreenMeetingCapture: { directory, device, includeMicrophone, includeSystemAudio, audioSink, onLevels, onSegment, onFailure in
                MeetingCapture(
                    directory: directory,
                    microphone: includeMicrophone ? MicrophoneAudioSource(preferredInputDeviceID: device) : nil,
                    systemAudio: includeSystemAudio ? AppEnvironment.makeSystemAudioSource() : nil,
                    onLevels: onLevels,
                    onSegment: onSegment,
                    onFailure: onFailure,
                    audioSink: audioSink,
                    sharedMicrophoneFeed: sharedMicrophoneFeed
                )
            },
        )
        environment.lessons = .system()
        environment.threeMicProvider = threeMicProvider
        #if arch(arm64) && RAMBLE_THREE_MIC_TRIAL
        environment.testMicrophones = testMicrophones
        #endif
        return environment
    }
}

/// All application state in one place.
///
/// Links hotkey, audio capture, recognition and insertion. Herself
/// dictation logic lives in `DictationController` - there is only connection here
/// system edges and what the interface sees.
///
/// A view is drawn again when a value that it read has changed, and only then.
/// What no view shows is marked as ignored, the sound level first of all: it
/// changes ten times a second, and the reeds ask for it with every picture.
@MainActor
@Observable
public final class AppState {
    /// Keeps macOS from putting the LSUIElement app into App Nap or background
    /// E-core throttling while a take is active (key-down through paste). Held
    /// only outside `.idle` so idle energy stays untouched.
    @ObservationIgnored private var dictationActivity: NSObjectProtocol?
    /// Keeps the display on while the screen is recorded: macOS ends the film
    /// with the picture, and the sound with it.
    @ObservationIgnored private(set) var filmActivity: NSObjectProtocol?
    /// The activity alone leaves the engine's decode on efficiency cores after
    /// the pause that is a take; the foreground role, held for the same span,
    /// does not. See `TakeTaskRole`.
    @ObservationIgnored private var takeTaskRole = TakeTaskRole()
    /// Periodic single-threadgroup GPU keep-awake while `.listening` so IOGPU
    /// never drops into deep sleep mid-take. Cancelled on every other state so
    /// idle GPU activity is strictly zero.
    @ObservationIgnored private var gpuKeepAwakeTask: Task<Void, Never>?
    /// Interval between listening GPU keep-awake pulses (internal for tests).
    @ObservationIgnored var gpuKeepAwakeInterval: Duration = .milliseconds(500)

    // Shown in the interface.
    public private(set) var dictationState: DictationState = .idle {
        didSet {
            guard oldValue != dictationState else { return }
            if dictationState == .inserting || oldValue == .inserting { showQuestion() }
            if dictationState != .listening {
                gpuKeepAwakeTask?.cancel()
                gpuKeepAwakeTask = nil
            }
            if dictationState == .idle {
                if let activity = dictationActivity {
                    ProcessInfo.processInfo.endActivity(activity)
                    dictationActivity = nil
                }
                takeTaskRole.end(appIsActive: NSApp?.isActive ?? false)
            } else if dictationActivity == nil {
                dictationActivity = ProcessInfo.processInfo.beginActivity(
                    options: [.userInitiated, .latencyCritical],
                    reason: "Active voice dictation"
                )
                takeTaskRole.begin()
            }
            lessons?.look()
            everydayLips?.look()
            switch dictationState {
            case .idle:
                diagnostics.record(.dictationIdle)
                evaluateVoiceUpgradeOffer()
                if lipsCameraWaits { askForLipsCamera() }
            case .preparing:
                diagnostics.record(.dictationPreparing)
            case .listening:
                syncLiveWordsPresentation()
                (overlay as? any TakeShowing)?.shownTake.expectsLiveWords = showsLivePreview && livePreviewCover == nil
                startGPUKeepAwake()
                diagnostics.record(.dictationListening)
            case .transcribing:
                transcriber?.prewarmGPUImmediately()
                diagnostics.record(.dictationTranscribing)
            case .inserting:
                diagnostics.record(.dictationInserting)
                // The paste's target reads the text from our main thread. The
                // last take's edit watch reads a field from that same thread,
                // synchronously, inside the target: while one waits on the
                // other, both stall. The new paste ends that watch anyway.
                editWatcher.cancel()
            }
        }
    }

    /// The active dictation session, cleared when dictation returns to idle.
    private(set) var currentDictationSession: DictationSessionID?
    /// Process identifier of the app where the current dictation belongs,
    /// including a late activation correction reported just after key-down.
    var currentDictationTargetPID: Int32? {
        guard let target = controller?.takeTarget else { return nil }
        return (target.reportedLate?() ?? target).processIdentifier
    }

    /// The next microphone can hear the room while the previous take is written.
    private(set) var microphoneHears = false
    /// What the menu bar's picture shows: red asks the person to speak, so it
    /// waits for the microphone as the panel does.
    var menuBarState: DictationState {
        if microphoneHears { return .listening }
        return dictationState == .listening ? .preparing : dictationState
    }

    private func startGPUKeepAwake() {
        gpuKeepAwakeTask?.cancel()
        transcriber?.wakeGPUImmediately()
        let interval = gpuKeepAwakeInterval
        guard interval > .zero else {
            gpuKeepAwakeTask = nil
            return
        }
        gpuKeepAwakeTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self, self.dictationState == .listening else { break }
                // A ramble can stay paused for an hour, and nothing is decoded in it.
                if !self.isRamblePaused { self.transcriber?.wakeGPUImmediately() }
            }
        }
    }
    /// Every route by which the files become usable starts preparation.
    ///
    /// Readiness arrives from more places than the two that used to start a
    /// warm-up: a finished install, yes, but also a plain look at the disk —
    /// the Settings page refreshes on open, and a run that begins before the
    /// download re-reads the result afterwards. Readiness discovered that way
    /// used to start nothing, and the app sat on a ready model with a cold
    /// engine that had never once been loaded, which is the one cold engine a
    /// key press cannot warm. Hanging the rule on the fact itself, rather than
    /// on the events that happen to produce it, is what makes it standing.
    public private(set) var modelState: ModelState = .notInstalled {
        didSet {
            guard modelState.isReady else { return }
            prepareEngineIfIdleAndCold()
            // What was switched on meanwhile has waited for this one.
            voicePack.goOn()
        }
    }
    public private(set) var accessibilityGranted = false
    public private(set) var accessibilityState: AccessibilityPermissionState = .denied
    /// The person came back from System Settings and the app is still not
    /// trusted. Only then is "Already on? Repair" offered: macOS may show the
    /// switch on for a stale entry that does not match this build.
    public private(set) var accessibilityReturnedWithoutGrant = false
    public private(set) var microphoneGranted = false
    /// macOS has answered "no" to the microphone question. From then on the
    /// system shows no question at all: only System Settings can change the
    /// answer, and setup says so instead of offering a button that asks again.
    public private(set) var microphoneRefused = false
    public private(set) var lastNotice: DictationNotice? {
        didSet {
            if lastNotice?.kind == .failure {
                diagnostics.record(.dictationFailed, failureReason: lastNotice?.reason)
            }
            // The reason is a case name from an allowlist, never the message:
            // which kind of paste failed is what a report has to answer.
            if lastNotice?.kind == .warning {
                diagnostics.record(.dictationWarning, failureReason: lastNotice?.reason)
            }
        }
    }
    public private(set) var isPreparingEngine = false {
        didSet { if !isPreparingEngine { reloadEyesIfIdle() } }
    }

    @ObservationIgnored private var eyesReloadPending = false

    func requestEyesReload() {
        eyesReloadPending = true
        reloadEyesIfIdle()
    }

    private func reloadEyesIfIdle() {
        guard eyesReloadPending, !isRecognitionInProgress, !isPreparingEngine, let transcriber else { return }
        eyesReloadPending = false
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard !isRecognitionInProgress, !isPreparingEngine, await transcriber.unloadIfIdle() else {
                eyesReloadPending = true
                return
            }
            isEngineReady = false
            prepareEngineIfIdleAndCold()
        }
    }
    /// What to show while the engine is preparing for the first dictation.
    ///
    /// The timer here counts the seconds, not the view: in the view it would show “0 s”
    /// all preparation - the state comes once at the beginning and once at
    /// end, that is, exactly when the counter is no longer needed.
    public private(set) var enginePreparation = EnginePreparationState.make(
        phase: .idle, elapsed: 0
    )
    @ObservationIgnored private var preparationTimer: Timer?
    @ObservationIgnored private var preparationStartedAt: Date?
    /// Is the preparation countdown in progress? Needed for tests: “the application is silent at rest.”
    public var isCountingEnginePreparation: Bool { preparationTimer != nil }
    public private(set) var isEngineReady = false {
        didSet {
            if oldValue != isEngineReady, !suppressDiagnosticsForGame {
                diagnostics.record(isEngineReady ? .engineReady : .engineUnavailable)
            }
            if isEngineReady { hasEngineBeenReady = true }
            if isEngineReady && lipReadingBuildEnabled {
                syncLipLearningRuntime()
                if !readsMyLips && has(.lips) { refreshScreenRecordingPermissions() }
                askForLipsCamera()
            }
            let arbiter = engineArbiter
            let ready = isEngineReady
            let job = transcriptions.last
            Task {
                await arbiter.setEngineReady(ready)
                if ready, let job, await job.queue.isPaused {
                    await job.queue.resume()
                    job.paused = false
                }
            }
        }
    }
    /// Whether the engine has ever been ready in this process.
    ///
    /// Splits two very different "not ready" states: the FIRST warm-up after
    /// install (blocks dictation with an honest message — there is genuinely
    /// nothing to recognize with yet) and a residency unload (recording must
    /// start instantly; the reload rides under the voice).
    public private(set) var hasEngineBeenReady = false
    /// The newer model while it is on offer or on its way, and nil otherwise.
    ///
    /// Dictation keeps using the previous model the whole time, so this is a
    /// separate state from `modelState`, which describes the model in use.
    public private(set) var upgradeState: ModelState?
    /// Whether the current model has a GitHub release mirror besides Hugging Face.
    public private(set) var modelHasMirror = true
    /// What the disk holds of the optional Hebrew model. It is an addition:
    /// `modelState` still describes the model every take needs.
    public private(set) var hebrewModelState: ModelState = .notInstalled
    /// Whether first-run setup shows the Hebrew model. Only a Mac with a
    /// Hebrew keyboard is asked there; Settings shows it to everyone. See
    /// `HebrewModelRule`.
    public private(set) var offersHebrewModelInSetup = false
    /// Whether this Mac can switch to a Hebrew keyboard: the thing that turns
    /// the Hebrew model on.
    public private(set) var hasHebrewKeyboard = false
    /// The version of the speech model that learned from this person's own
    /// dictations, on the few Macs that have one. See `PersonalModel`.
    public private(set) var personalModel: PersonalModel = .none
    /// Whether Ramble recognizes with that version. Off is the standard model.
    public var usesPersonalModel: Bool {
        didSet {
            guard oldValue != usesPersonalModel else { return }
            defaults.set(usesPersonalModel, forKey: Keys.usesPersonalModel)
            if !usesPersonalModel { voiceLessonsAllowed = false }
            lessons?.look()
            everydayLips?.look()
            Task { await refreshModelState() }
        }
    }
    /// An older Mac could use an installed model with no way to train one.
    /// Keep that choice across updates without giving a new helper access to History.
    var voiceLessonsAllowed: Bool {
        didSet {
            guard oldValue != voiceLessonsAllowed else { return }
            defaults.set(voiceLessonsAllowed, forKey: Keys.voiceLessonsAllowed)
            lessons?.look()
            everydayLips?.look()
        }
    }
    /// The recognizers that read a dictation once more, one for a language.
    let secondEars = SecondEars()
    /// Unified optional helper downloads behind "Only my voice" and "Read my lips".
    let voicePack = VoicePackController()
    let takeVoice = TakeVoice()
    /// "Learn from my dictations". `nil` on an Intel Mac and in a build without the helper.
    var lessons: LessonCenter?
    /// The window plays something. A lesson stands still for it.
    @ObservationIgnored var isPlayingBack = false {
        didSet { if isPlayingBack != oldValue { lessons?.look() } }
    }
    /// Whether there is a Hebrew model to offer at all.
    public var isHebrewModelAvailable: Bool { hebrewStore != nil }
    /// What the Hebrew model's button downloads.
    public private(set) var hebrewModelMegabytes = 0
    /// Optional 14 MB CoreML speaker diarization bundle state.
    public private(set) var diarizationModelState: ModelState = .notInstalled {
        didSet {
            tellMicrophonesOfTheVoice()
            tellWaitingVoicesApart()
        }
    }
    /// Somebody wants the voices in it told apart, and what that takes is on its way.
    public private(set) var recordingWaitingForVoices: UUID?
    public var isDiarizationModelAvailable: Bool { diarizationStore != nil }
    public private(set) var diarizationModelMegabytes = 0
    public private(set) var currentModelID = (try? ModelManifest.bundled().modelID) ?? "openramble-voice-v5-gguf"
    public private(set) var activeModelName = ""
    public private(set) var availableUpgradeName = (try? ModelManifest.bundled().displayName) ?? "OpenRamble Voice v5"
    public private(set) var isVoiceUpgradeOfferPresented = false { didSet { ask(upgradeRequest) } }
    var requestedPlace: WindowRequest? { didSet { ask(requestedPlace) } }
    /// The same for a sentence that was said to Ramble, while the next one is spoken.
    var placeOnceSilent: SwitchVisit?
    public private(set) var onboardingLaunchRequest: OnboardingLaunchRequest? { didSet { ask(welcomeRequest) } }
    /// Recording currently being diarized on-device, if any.
    public private(set) var diarizingRecordingID: UUID?
    /// Locally saved speaker Voiceprints (256-dim centroids, never synced).
    public private(set) var voiceprints: [Voiceprint] = []
    /// Locally taught Voice Lock profiles keyed by microphone UID (~1 KB each,
    /// excluded from cloud backups, removable in one click).
    public internal(set) var voiceLockProfiles: [String: VoiceLockProfile] = [:] {
        didSet {
            if oldValue != voiceLockProfiles {
                voiceLessonRevision += 1
                noteAudienceChanged()
            }
            tellMicrophonesOfTheVoice()
            if oldValue != voiceLockProfiles, readsMyLips, learnsYourLipsEnabled { lipLearningConsentChanged() }
            switchesMayDiffer()
            syncLiveWordsPresentation()
        }
    }
    /// Most recently updated Voice Lock profile (kept for callers observing profile presence).
    public internal(set) var voiceLockProfile: VoiceLockProfile?
    /// Whether `voice-lock-profile.json` exists on disk and could not be read.
    /// Keep camera and switch checks from reopening the file on every redraw.
    private(set) var hasUnreadableVoiceProfile = false
    /// Active Voice Lock teaching UI state (used by the page that teaches the voice).
    /// A test can put one here.
    public internal(set) var voiceLockTeachingState: VoiceLockTeachingState = .idle {
        didSet {
            guard voiceLockTeachingState == .completed, oldValue != .completed else { return }
            voiceOfferState.recordLesson(at: voiceOfferClock())
        }
    }
    /// Optional extra mark step requested when opening `VoicePage` from Settings
    /// or a post-dictation whisper offer.
    var pendingVoiceLockExtraMark: VoiceLockExtraMark?
    /// Empty-take session carried from the untaught-whisper overlay card so
    /// `VoicePage` can offer "Read it again" once the whisper lesson finishes.
    var whisperOfferReadAgainSession: DictationSessionID?
    var pendingWhisperReadAgainSession: DictationSessionID?
    /// The voice of the last whisper, for somebody who taught none. Only in memory.
    @ObservationIgnored var lastWhisper = LastWhisper()
    @ObservationIgnored var timesWhisperForgotten = 0
    /// When an empty take last may have been a whisper that was never taught.
    @ObservationIgnored var mayHaveWhisperedAt: Date?
    /// The same for dictations with words.
    @ObservationIgnored var whispersHeard = WhispersHeard()

    /// The sound of the lesson that was just read, while its page or the first
    /// run is open. It is in memory only.
    private var lessonSound: [Float]?
    var isReadingCafeLesson = false

    func keepCafeLesson(_ samples: [Float]) {
        lessonSound = samples
    }
    /// What Ramble writes of it in a café. A test can put one here.
    var cafeVisit: CafeVisit?
    /// Learned just now from the dictations on this Mac, with nothing read
    /// aloud: the page says so. It ends with the page.
    var isVoiceFromDictations = false

    /// Active Voice Lock teaching feedback shown beneath the read-aloud line.
    public enum VoiceLockTeachingFeedback: Sendable, Equatable {
        case tooQuiet
        case tooNoisy
        case anotherVoice
        case notAWhisper
        /// The whisper hardly rises over the room.
        case whisperTooFar
        case silence
        case microphoneMissing
        /// The disk refused it, so nothing would be known after a restart.
        case notSaved
    }

    /// Active Voice Lock teaching session state.
    public enum VoiceLockTeachingState: Sendable, Equatable {
        case idle
        case listening(
            enrolledSeconds: Double,
            requiredSeconds: Double,
            level: Float,
            promptIndex: Int,
            feedback: VoiceLockTeachingFeedback?
        )
        case microphoneDenied
        case completed
    }

    /// Friendly display name of the active microphone for Voice Lock UI.
    public var activeMicrophoneDisplayName: String {
        AudioInputDevices.recordingName(of: preferredInputDeviceID) ?? L10n.tr("System default")
    }

    /// The microphone UID Voice Lock currently evaluates against.
    public var activeVoiceLockDeviceUID: String? {
        activeInputDeviceUID(preferredInputDeviceID)
    }

    /// What has been taught on the active microphone, if anything.
    public var voiceLockProfileForActiveDevice: VoiceLockProfile? {
        voiceLockProfiles[VoiceLockProfileStore.deviceKey(for: activeVoiceLockDeviceUID)]
    }

    /// Whether only the person's own words are written: Voice Lock is on and
    /// knows the voice, on every microphone. Without its small model it cannot
    /// tell voices apart, and then it holds every dictation back.
    public var isVoiceLockActive: Bool { voiceLockEnabled && knowsVoice }

    /// Whether the person has taught Ramble their voice.
    var knowsVoice: Bool { voiceLockProfiles.values.contains { $0.isReady } }

    /// Only promise speaker filtering when the voice is known.
    /// Otherwise the caller opens the page that teaches it.
    func writeOnlyMe(_ onlyMe: Bool) -> Bool {
        if onlyMe && (!diarizationModelState.isReady || !knowsVoice) {
            return true
        }
        if !onlyMe, voiceLockEnabled { voiceOfferState.recordTurnedOff(at: voiceOfferClock()) }
        voiceLockEnabled = onlyMe
        return false
    }

    /// How much the installation button will download: the full volume or additional volume after the update.
    /// Published from the bundled manifest as soon as it is read, before any
    /// view can draw the button.
    public private(set) var remainingDownloadMegabytes = 0
    /// What a fresh start costs: both models, from nothing.
    ///
    /// The delete confirmation asks a different question from the download
    /// button — not "what is missing now" but "what will you pay to get this
    /// back" — and the answer is always both models, because deleting removes
    /// both. Asking `remainingDownloadMegabytes` there gives 0, which is why
    /// that sentence used to carry an `== 0 ? 586` and print a constant nobody
    /// recomputed when the manifests changed. Read from the bundled manifests,
    /// so it needs no fallback: a run that could not read them has no store,
    /// and therefore no model to offer for deletion.
    public var fullModelDownloadMegabytes: Int {
        Int((mainModelBytes + diarizationModelBytes + 500_000) / 1_000_000)
    }
    /// Text of unsuccessful insertion. Never written to disk by this slot;
    /// the take's words also reach History, and when that entry is deleted
    /// the slot goes with it, as Copy Last's does.
    public private(set) var recoveredText: String? {
        didSet {
            recoveredFile = nil
            recoveredEntryID = nil
            recoveredFromDeletedTake = false
            restoredTake = nil
            // Words that are gone cannot wait: deleting the take's History
            // entry takes the block with it.
            if recoveredText == nil {
                if lastNotice?.recoverableText != nil { lastNotice = nil }
                if waitingKeyHold != nil { endWaitingKeyHold() }
                waitingWords = nil
            }
        }
    }

    @ObservationIgnored private var recoveredFile: RecordingDisposition?

    /// Words that could not land, waiting on the take block where the person
    /// is working. A tap of the dictation key pastes them, or copies them
    /// after a paste nobody read while typing is protected; Later keeps them in History; holding the
    /// key starts a new take. Nothing here sends anyone to the menu bar.
    private(set) var waitingWords: WaitingWords? {
        didSet {
            guard oldValue != waitingWords else { return }
            waitingPresenter?.setWaiting(waitingWords, key: hotkey)
            showQuestion()
            watchTypingProtection()
            if waitingWords?.leavesByItself != true {
                copiedDismissal?.cancel()
                copiedDismissal = nil
                isWaitingHovered = false
            }
        }
    }

    /// What AI apps ask, the first one in the small window. See `AppState+Questions`.
    @ObservationIgnored var questions: [SpokenQuestion] = [] {
        didSet { showQuestion() }
    }
    /// The one that the running take answers.
    @ObservationIgnored var answered: (session: DictationSessionID, question: SpokenQuestion)? {
        didSet { showQuestion() }
    }
    /// They tell when whoever asked is gone.
    @ObservationIgnored var askers: [UUID: any DispatchSourceProcess] = [:]
    /// The key is down over it, and nobody knows yet whether that is a tap.
    @ObservationIgnored var questionUnderKey: (question: SpokenQuestion, limit: Task<Void, Never>)?

    /// Words hidden by another take, kept in memory until the block is free.
    private var unseenWaitingWords = UnseenWaitingWords()
    private var restoredTake: TakeSaveNotice?
    /// Words put off that no History has, the last put off first. The menu's row offers them
    /// one after the other until they are pasted, copied or deleted.
    private(set) var wordsKeptOnlyHere: [(words: String, fromDeletedTake: Bool)] = []
    /// Everything was deleted while the words of this take were on their way.
    @ObservationIgnored private(set) var isRunningTakeDeleted = false
    /// Correlates a running `openramble listen` request with the session it started.
    @ObservationIgnored private var activeListenRequestID: String?
    @ObservationIgnored private var activeListenSession: DictationSessionID?

    /// Whether a take waits for the one before it to be written.
    private var isTakeWaiting: Bool { controller?.isTakeWaiting == true }

    var waitingPresenter: (any WaitingWordsPresenting)? {
        overlay as? any WaitingWordsPresenting
    }
    var noticeActionPresenter: (any NoticeActionPresenting)? {
        overlay as? any NoticeActionPresenting
    }
    /// Wordless takes filed in History by session, so the whisper lesson
    /// finds the exact row even if another take arrived meanwhile.
    @ObservationIgnored var wordlessEntriesBySession: [DictationSessionID: HistoryEntry.ID] = [:]
    /// The key is down over waiting words and has not yet said whether it is
    /// a tap or a hold.
    @ObservationIgnored private var waitingKeyHold: Task<Void, Never>?
    @ObservationIgnored private var typingProtectionWatch: Task<Void, Never>?
    @ObservationIgnored private var copiedDismissal: Task<Void, Never>?
    @ObservationIgnored private var isWaitingHovered = false
    /// The History entry holding the words behind Insert Last. Nil while the
    /// entry is not written yet, or could not be: then nothing deletes them.
    @ObservationIgnored private var recoveredEntryID: HistoryEntry.ID?
    /// Whether `recoveredText` came from a stopped take cleared by Delete all.
    @ObservationIgnored private var recoveredFromDeletedTake = false
    /// Retained recovery files still linked to saved text-only History entries
    /// (for example, when paste failed and copying the WAV into History failed).
    @ObservationIgnored private var recoveryFilesByEntryID: [HistoryEntry.ID: RecordingDisposition] = [:]
    /// Suppresses immediate recovery-file retirement while `deleteHistoryEntries`
    /// stages deleted rows into `justDeleted` for Undo.
    @ObservationIgnored private var isDeletingHistoryWithUndo = false
    /// Technical-failure audio retained under the documented age/count/size
    /// limits. The menu exposes the count and an exact Finder destination;
    /// crash recovery is never a hidden disk write.
    public private(set) var recoveredRecordingCount = 0
    /// The date of the newest of them, so that Home can tell a new one from
    /// those the person has put away.
    public private(set) var newestRecoveredRecording: Date?
    /// One re-run at a time: the engine takes one call, and a queue of them
    /// would be a queue nobody asked for.
    private var retranscribingID: HistoryEntry.ID?
    @ObservationIgnored private var retranscriptionAttempt: UInt64 = 0
    @ObservationIgnored private var retranscriptionTask: Task<Void, Never>?
    public var isRetranscribing: Bool { retranscribingID != nil }
    /// Optional per-helper deadline override for tests; `nil` uses `LoudEmptyTake.helperRetryDeadline(forSamples:)`.
    @ObservationIgnored var helperRetryDeadline: Duration?
    /// Optional first-reader deadline override for tests; `nil` uses `LoudEmptyTake.firstReaderRetryDeadline(forDuration:)`.
    @ObservationIgnored var firstReaderRetryDeadline: Duration?
    /// Fail-closed recovery state after the bounded delete-intent lane could
    /// no longer retain exact identities. Ambiguous audio stays untouched and
    /// the menu exposes the Support folder instead of silently guessing.
    public private(set) var recordingRecoveryStorageFaulted = false
    /// Whether recording occurs without holding down a key is shown in the menu.
    public private(set) var isHandsFreeActive = false

    /// The last successful dictation is only in the process memory. There is a window from it
    /// edits are taught by the dictionary; The text never gets to disk.
    public struct LastDictation: Equatable {
        public let insertedText: String
        /// What the text was before the dictionary and cosmetics.
        ///
        /// Lives only in process memory and is overwritten by each dictation:
        /// one slot, not a story. This is where “copy verbatim” comes from and this is where
        /// training on edits recognizes protected spans - another honest one
        /// it has no source, it only sees the inserted text.
        public let provenance: PipelineProvenance
        /// The History entry that keeps these words, once History has them.
        /// They live only as long as it does: see `history`.
        public fileprivate(set) var historyEntryID: HistoryEntry.ID?
        var session: DictationSessionID?
        var targetProcessIdentifier: Int32?
    }
    public private(set) var lastDictation: LastDictation?

    /// What is said into the pad of "Show me around". It is played with and
    /// not kept: nothing of it in History, nothing counted, and afterwards the
    /// last dictation is the one from before.
    private struct Practice {
        var sessions: Set<DictationSessionID> = []
        var before: LastDictation?
    }
    @ObservationIgnored private var practice = Practice()

    func isPractice(_ session: DictationSessionID?) -> Bool {
        session.map { practice.sessions.contains($0) } ?? false
    }

    /// The take that is said into a pad with an English sentence over it.
    @ObservationIgnored var askedForEnglish: DictationSessionID?

    /// Whether the take that runs is for the pad.
    func practise(_ session: DictationSessionID, isForThePad: Bool) {
        lipTakeCoordinatorStorage?.setPractice(session, isForThePad: isForThePad)
        guard isForThePad else {
            // They clicked into another app in the middle of a line, so nobody reads it to the end.
            if practice.sessions.remove(session) != nil, isReadingLines { cancelLipCameraCapture() }
            return
        }
        guard !isPractice(session) else { return }
        if !isPractice(lastDictation?.session) { practice.before = lastDictation }
        practice.sessions.insert(session)
    }

    func endPractice() {
        if isPractice(lastDictation?.session) { lastDictation = practice.before }
        practice = Practice()
        padSigns = nil
    }

    /// The last take that brought no words, and why. The page where a sentence is tried
    /// says it: nothing else does, because no message comes for a try.
    struct EmptyTake: Equatable {
        enum Why { case nothing, tooQuiet, refused }
        let session: DictationSessionID
        let why: Why

        init(_ take: FinishedTake) {
            session = take.session
            why = take.voiceWasRefused ? .refused : take.wasTooQuiet ? .tooQuiet : .nothing
        }
    }
    private(set) var emptyTake: EmptyTake?

    /// Whether Ramble took the last dictation for a whisper, and what the lips
    /// changed in it. Only the pad of the walk asks for it, and it is gone with it.
    struct PadSigns: Equatable {
        let session: DictationSessionID
        /// Nil where nobody knows what would have been written without them.
        let lips: LipsTold?
        /// The sentence without the lips, and with them.
        let line: WindLine?

        init(_ signs: TakeSigns, _ report: LipsReport?) {
            session = signs.session
            line = signs.sawLips
                ? signs.withoutLips.map { WindLine(heard: $0, written: signs.withLips ?? signs.text) }
                : nil
            let isUnknown = signs.sawLips && signs.withLips != nil && signs.withoutLips == nil
            lips = isUnknown
                ? nil
                : LipsTold(isWhispered: signs.isWhispered, sawLips: signs.sawLips, line: line, report: report)
        }
    }
    private(set) var padSigns: PadSigns?
    @ObservationIgnored var isPadAsking = false {
        didSet { if !isPadAsking { padSigns = nil } }
    }

    /// The takes this run inserted before the last one, newest first, at most
    /// two: with the last take, what the menu offers again.
    ///
    /// Not a second history. Each is the text that was inserted, which History
    /// does not always hold (a take the person took back is kept there as it
    /// was heard), and each lives only as long as its History entry: a delete,
    /// Delete All or the Keep limit takes it from here too.
    private(set) var earlierTakes: [LastDictation] = []

    /// What the menu offers to copy: the newest of History, nothing else.
    ///
    /// Read from History rather than kept beside it. A second list in memory
    /// ignored the Keep limit and survived "Delete All", which made both of
    /// History's promises false. A take with no words has nothing to copy:
    /// offered here, it would put an empty string over the person's clipboard.
    public var recentDictations: [HistoryEntry] { Array(history.lazy.filter { !$0.text.isEmpty }.prefix(8)) }

    // MARK: - Recordings

    /// What the recorder is doing. Orthogonal to `dictationState`: a person
    /// can dictate into Slack while a meeting records, and both are true.
    public enum MeetingState: Equatable {
        case idle
        case starting
        case recording
        case paused
        case stopping
    }
    public private(set) var meetingState: MeetingState = .idle {
        didSet {
            guard oldValue != meetingState else { return }
            lessons?.look()
            everydayLips?.look()
            switch meetingState {
            case .idle: diagnostics.record(.recordingIdle)
            case .starting:
                declinedQuit = nil
                pendingGamePress = nil
                gameRunner?.interrupt()
                diagnostics.record(.recordingStarting)
            case .recording:
                gameRunner?.interrupt()
                diagnostics.record(.recordingActive)
            case .paused: diagnostics.record(.recordingPaused)
            case .stopping: diagnostics.record(.recordingStopping)
            }
            if meetingState == .recording, screenRecordingCapture != nil {
                filmActivity = ProcessInfo.processInfo.beginActivity(
                    options: [.userInitiated, .idleDisplaySleepDisabled],
                    reason: "Recording the screen"
                )
            } else if let activity = filmActivity {
                ProcessInfo.processInfo.endActivity(activity)
                filmActivity = nil
            }
            if meetingState == .recording { announcer.playCue() }
            if meetingState == .paused { announcer.announce(L10n.tr("Recording paused"), urgent: false) }
            // A model switch that waited for the recording happens now.
            if meetingState == .recording {
                resumePending = false
                let action = pendingRelease
                pendingRelease = nil
                if action == .paused { pauseRecording() }
                if action == .stopping { stopRecording() }
            }
            if meetingState != .idle {
                cancelVoiceOfferCheck()
                homeOffer = nil
            }
            if meetingState == .idle {
                recordContact = nil
                resumePending = false
                pendingRelease = nil
                applyPendingModelSwitch()
                evaluateVoiceUpgradeOffer()
            }
        }
    }
    /// Every finished recording, newest first.
    public private(set) var recordings: [MeetingRecordingMetadata] = []
    /// The recording in progress, once it has actually started.
    public private(set) var liveRecording: MeetingRecordingMetadata?
    /// What the app asks of its window, see `windowRequests`.
    let requests = PassthroughSubject<WindowRequest, Never>()
    /// Seconds on disk so far, refreshed once a second while recording.
    public private(set) var liveDuration: TimeInterval = 0
    /// The loudest sample per channel over the last stretch, for the meters.
    /// Not watched: who draws it asks for it.
    @ObservationIgnored public private(set) var liveLevels = MeetingCapture.Levels.silent
    /// The recording that most recently ended — the window selects it.
    public private(set) var lastFinishedRecordingID: UUID?
    /// What the importer is doing: files being read in, the recording being
    /// transcribed and how far, and the ones waiting behind it.
    private(set) var importActivity = RecordingImporter.Activity()
    /// Files opened from Finder ("Open With") waiting for the window to receive them.
    private(set) var pendingOpenedFiles: [URL] = []
    /// What a command asked of the window and the window has not done yet.
    var historyRequest: HistoryRequest?
    /// Whether the person is looking at Ramble's window now.
    @ObservationIgnored var isHistoryInFront: @MainActor () -> Bool = {
        NSApp?.isActive == true && WindowRaiser.matches(
            windowIdentifier: NSApp.keyWindow?.identifier?.rawValue, sceneID: RambleWindow.windowID
        )
    }
    /// The page of Ramble's window that the person has before them, or nil while the window is closed
    /// or lies behind another app. The window sets it.
    @ObservationIgnored var pageInSight: @MainActor () -> WindowPage? = { nil }
    /// What that window says by itself.
    private(set) var windowNotices = WindowNotices()
    var screenRecordingHint = ScreenRecordingHint.waiting {
        didSet {
            if oldValue.stored != screenRecordingHint.stored {
                defaults.set(screenRecordingHint.stored, forKey: Keys.screenRecordingHint)
            }
        }
    }
    public static let screenRecordingOptionsKey = "screenRecordingOptions"
    public var screenRecordingOptions: ScreenRecordingOptions {
        didSet {
            guard oldValue != screenRecordingOptions,
                  let data = try? JSONEncoder().encode(screenRecordingOptions)
            else { return }
            defaults.set(data, forKey: Self.screenRecordingOptionsKey)
            if oldValue.cameraEnabled != screenRecordingOptions.cameraEnabled {
                screenPreviewFailed = false
                diagnostics.record(screenRecordingOptions.cameraEnabled ? .cameraEnabled : .cameraDisabled)
                if screenRecordingOptions.cameraEnabled && isScreenRecordingSetupPresented {
                    cancelLipCameraCapture()
                }
            }
        }
    }
    public private(set) var isScreenRecordingSetupPresented = false {
        didSet {
            ask(screenRequest)
            guard oldValue != isScreenRecordingSetupPresented else { return }
            screenPreviewFailed = false
            if !isScreenRecordingSetupPresented { stopScreenPreview?() }
            diagnostics.record(isScreenRecordingSetupPresented ? .screenSetupOpened : .screenSetupClosed)
        }
    }
    public private(set) var screenDisplays: [ScreenDisplayOption] = []
    public private(set) var isLoadingScreenDisplays = false
    public private(set) var screenSetupIssue: ScreenRecordingSetupIssue?
    /// Camera permission is read again whenever the screen panel becomes
    /// active. Settings changes are external to the process, so a value that
    /// was captured when the panel opened must never be treated as permanent.
    public private(set) var screenCameraPermission: Permissions.CaptureState = .notDetermined
    public private(set) var screenMicrophonePermission: Permissions.CaptureState = .notDetermined
    /// Screen Recording is the one TCC grant that can remain stale in the
    /// current process after Settings accepts it. This flag is only set after
    /// the person has visited that pane and the next preflight still fails.
    public private(set) var screenRecordingRestartRequired = false
    public private(set) var isCameraChanging = false
    @ObservationIgnored private var screenRecordingSettingsOpened = false
    @ObservationIgnored var meetingStore: MeetingStore?
    @ObservationIgnored private var importer: RecordingImporter?
    let importRecognizer: (any DictationRecognizing)?
    /// The main model's folder while one of its versions is ready: what an
    /// imported file in the main model's languages is read with.
    @ObservationIgnored private var mainEngineDirectory: URL?
    @ObservationIgnored private var meetingCapture: (any MeetingCapturing)?
    @ObservationIgnored var screenRecordingCapture: (any ScreenRecordingCapturing)?
    @ObservationIgnored private var screenRecordingDirectory: URL?
    @ObservationIgnored private var screenRecordingHUD: ScreenRecordingHUD?
    @ObservationIgnored private var liveDurationTimer: Timer?
    /// Voice Lock could not say whose the running take is.
    @ObservationIgnored private var lockCouldNotCompareTake = false
    @ObservationIgnored private var audioCompactionInFlight = Set<UUID>()
    /// ⌘Q is waiting for the recording to end before the app may quit.
    @ObservationIgnored private var terminationPending = false
    /// Asks "Still recording?" when a long recording's call ends or the room
    /// stays quiet, and stops it when nobody answers. Audio recordings only.
    @ObservationIgnored private var longRecordingWatch: LongRecordingWatch?
    /// The loudest sample since the watch last looked, either channel.
    @ObservationIgnored private var longRecordingPeak: Float = 0
    /// Whether another app held the microphone at the last look, read every
    /// third second off the main thread.
    @ObservationIgnored private var otherAppUsesMicrophone = false
    @ObservationIgnored private var longRecordingLooks = 0
    /// How the watched recording was started, so Continue records the same way.
    @ObservationIgnored private var watchedRecordingOptions: (systemAudio: Bool, solo: Bool)?
    /// What the "Still recording?" capsule shows, `nil` when it is hidden.
    enum StillRecordingPrompt: Equatable {
        case question(callEnded: Bool)
        case stopped
    }
    private(set) var stillRecordingPrompt: StillRecordingPrompt?
    private let stillRecordingBanner = StillRecordingBanner()
    /// Tests replace the capsule so it never reaches the tester's screen.
    @ObservationIgnored var stillRecordingPresenter: ((StillRecordingPrompt?) -> Void)?
    /// The recording a page is made of, and how far the page is.
    var recordingPage: (id: UUID, step: RecordingPageStep)?
    /// The pictures of a screen recording being looked for, for its text.
    @ObservationIgnored private var agentPictures: Task<Void, Never>?
    /// Where pages go and what shows them. Tests keep both to themselves.
    @ObservationIgnored var pagesFolder = URL.downloadsDirectory
    @ObservationIgnored var openPage: @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }
    /// Whether another app is taking microphone input. Tests replace it.
    @ObservationIgnored var otherMicrophoneProbe: @Sendable () -> Bool = { AudioInputDevices.isAnotherProcessUsingMicrophone() }

    /// The transcript of the recording being made — or of the one that just
    /// ended and is still being decoded — with the paragraph in progress last.
    public var liveTranscript: [MeetingUtterance] { transcriptions.last?.words ?? [] }
    /// How far an m4a export has got, or nothing when none is running.
    /// One at a time: the encoder is the slow part and two would race.
    public private(set) var audioExportProgress: Double?
    private let audioExportCancelled = UncheckedBox<Bool>(false)
    /// Seconds of speech waiting for the engine. Measured from what was
    /// submitted and what came back, never modelled.
    public var transcriptBacklogSeconds: TimeInterval {
        Double(transcriptions.last?.pendingFrames ?? 0) / Double(MeetingWriter.sampleRate)
    }
    /// The queue stopped itself after repeated failures. The audio is safe.
    public var isTranscriptionPaused: Bool { transcriptions.last?.paused == true }
    /// Transcripts read from disk for the detail pane, by recording.
    public private(set) var loadedTranscripts: [UUID: [MeetingUtterance]] = [:]
    public var transcribingRecordingID: UUID? { transcriptions.last?.id }
    /// Dictation always wins the engine; meeting decodes wait their turn.
    private let engineArbiter = EngineArbiter()
    private let dictationPriority: Result<DictationPriority, any Error>
    @ObservationIgnored private var voiceLessonRevision = 0

    /// A new recording can start while the last one is still being written.
    /// The newest job drives the live controls. Each callback belongs to the
    /// recording that submitted it, through its last paragraph.
    private var transcriptions: [RecordingTranscription] = []

    private func transcription(for id: UUID) -> RecordingTranscription? {
        transcriptions.first { $0.id == id }
    }

    @MainActor
    @Observable
    fileprivate final class RecordingTranscription {
        let id: UUID
        let queue: MeetingTranscriptionQueue
        var pendingFrames = 0
        var paused = false
        var words: [MeetingUtterance] = []
        let input: (any MeetingCapturing)?
        @ObservationIgnored var audience: NoteAudience?
        @ObservationIgnored var assembler = MeetingUtteranceAssembler()
        @ObservationIgnored var closed: [MeetingUtterance] = []
        @ObservationIgnored var writeFailureReported = false
        @ObservationIgnored var submission: Task<Void, Never>?
        /// Silence cut from the file when nobody answered “Still recording?”
        @ObservationIgnored var cut: Int?

        init(id: UUID, queue: MeetingTranscriptionQueue, input: (any MeetingCapturing)?) {
            self.id = id
            self.queue = queue
            self.input = input
            audience = input == nil ? nil : NoteAudience()
        }

        func isPastCut(_ segment: MeetingSegmentRef) -> Bool {
            guard let cut else { return false }
            return segment.startFrame >= cut
        }
    }

    // MARK: - The other side

    /// Whether the record button captures what the Mac plays.
    public enum SystemAudioMode: Equatable {
        case unsupported
        case declined
        case enabled
    }
    public static let systemAudioDeclinedKey = "systemAudioDeclined"
    public static let systemAudioIntroShownKey = "systemAudioIntroShown"
    /// What the last recording found: "working" or "unheard".
    public static let systemAudioLastResultKey = "systemAudioLastResult"

    public var systemAudioMode: SystemAudioMode {
        // The settings are not watched. This changes together with the answer
        // in them, so a view that shows the answer is drawn again.
        _ = systemAudioPermission
        guard SystemAudioAvailability.isSupported else { return .unsupported }
        return defaults.bool(forKey: Self.systemAudioDeclinedKey) ? .declined : .enabled
    }
    /// The one-time explanation before the first recording of the other side.
    public private(set) var isSystemAudioIntroPresented = false { didSet { ask(recordRequest) } }
    /// Whether the other side is actually arriving, refreshed once a second.
    private(set) var liveCaptureHealth: CaptureHealth = .notRequested
    /// Whether the microphone is actually arriving. Independent of the other
    /// side: a meeting can capture others and still miss you.
    private(set) var liveMicrophoneHealth: MicrophoneHealth = .idle
    /// For the Settings row: what the app knows, never a guess.
    private(set) var systemAudioPermission: SystemAudioPermissionMode = .notChecked
    @ObservationIgnored private var systemAudioStartFailure: String?
    @ObservationIgnored private var microphoneStartFailure: String?
    /// Current uninterrupted capture period; a requested pause is not missing audio.
    @ObservationIgnored private var liveRecordingStartedAt: ContinuousClock.Instant?
    @ObservationIgnored private var lastAnnouncedHealth: String?
    @ObservationIgnored private var lastAnnouncedMicrophoneHealth: String?

    /// Finished dictations kept on disk, newest first, with their audio.
    ///
    /// Copy Last holds a copy of one entry's words. When that entry goes, by
    /// a delete, Delete All or the Keep limit, the copy goes with it: a
    /// deletion that left the words one click away would not be one.
    public internal(set) var history: [HistoryEntry] = [] {
        didSet {
            // A saved take may already be in memory when it is removed or replaced.
            // Invalidate this scan even on Delete → Undo. Live lessons are independent.
            if readingVoiceHistory { stopVoiceLockTeaching() }
            let retranscribedRemoved = retranscribingID.map { id in
                oldValue.contains(where: { $0.id == id }) && !history.contains(where: { $0.id == id })
            } == true
            let pastedRemoved = pastingEntryID.map { id in
                oldValue.contains(where: { $0.id == id }) && !history.contains(where: { $0.id == id })
            } == true
            let continuedRemoved = continuingHistoryEntryID.map { id in
                oldValue.contains(where: { $0.id == id }) && !history.contains(where: { $0.id == id })
            } == true
            if retranscribedRemoved { cancelRetranscription() }
            if retranscribedRemoved || pastedRemoved { invalidatePendingPaste() }
            if continuedRemoved { cancelContinuingTake() }
            if let kept = lastDictation?.historyEntryID, !history.contains(where: { $0.id == kept }) {
                editWatcher.cancel()
                lastDictation = nil
            }
            unseenWaitingWords.takes.removeAll { unseen in
                guard let kept = unseen.take?.entryID else { return false }
                return !history.contains { $0.id == kept }
            }
            if let kept = recoveredEntryID, !history.contains(where: { $0.id == kept }) {
                recoveredText = nil
                showUnseenWaitingWords()
            }
            if !isDeletingHistoryWithUndo {
                retireRemovedRecoveryFiles()
            }
            earlierTakes.removeAll { take in !history.contains { $0.id == take.historyEntryID } }
            takeOutOfSpotlight(whatLeft: oldValue)
            lessons?.dictationsChanged()
            dictationsOfLipsChanged()
            findOwnNames()
        }
    }

    /// Names the person says, spelled as Ramble already wrote them. Worked out
    /// from `history` alone and never saved.
    @ObservationIgnored private(set) var ownNames: [String] = []
    @ObservationIgnored private var ownNamesSearch: Task<Void, Never>?

    private func findOwnNames() {
        let takes = history.compactMap { $0.unconfirmedWords == nil ? $0.text : nil }
        ownNamesSearch?.cancel()
        ownNamesSearch = Task { [weak self] in
            let found = await Task.detached(priority: .utility) { OwnNames.found(in: takes) }.value
            guard !Task.isCancelled, let self, ownNames != found else { return }
            ownNames = found
            publishVocabulary()
        }
    }

    /// Waits until the names of the last change to `history` are known (tests).
    func ownNamesFound() async { await ownNamesSearch?.value }

    /// How many takes the history keeps. Changing it trims what is already
    /// stored, so lowering the number is a deletion the person can rely on.
    public var historyLimit: Int {
        didSet {
            guard oldValue != historyLimit else { return }
            defaults.set(historyLimit, forKey: DictationHistoryStore.limitKey)
            guard let historyStore, !historyErasePending else { return }
            history = (try? historyStore.applyLimit(historyLimit)) ?? history
        }
    }

    /// Cover dictated text in History until the person chooses to read it.
    public var coverHistoryText: Bool {
        didSet {
            guard oldValue != coverHistoryText else { return }
            defaults.set(coverHistoryText, forKey: Keys.coverHistoryText)
            syncLiveWordsPresentation()
            controller?.setLiveWordsCover(livePreviewCover)
            if coverHistoryText {
                (overlay as? any LivePreviewPresenting)?.setLivePreview(nil)
            }
        }
    }

    private var historyErasePending = false

    /// How long finished dictations remain in History.
    public var historyRetention: HistoryRetention {
        didSet {
            guard oldValue != historyRetention else { return }
            if historyErasePending {
                guard historyRetention != .never, let historyStore else { return }
                eraseOnOptOut(historyStore)
                if historyErasePending {
                    historyRetention = oldValue
                    return
                }
            }
            defaults.set(historyRetention.rawValue, forKey: Keys.historyRetention)
            let before = history
            applyHistoryRetention()
            lessons?.wereDeleted(Set(DictationHistoryStore.gone(from: before, to: history)))
        }
    }

    /// What's wrong with the dictionary. Until `nil`, the dictionary is write-locked.
    public private(set) var dictionaryProblem: ReplacementsStore.Problem?

    /// Voice snippets: spoken triggers that expand into exact links, addresses, or templates.
    public private(set) var snippets: [VoiceSnippet] = [] {
        didSet { publishVocabulary() }
    }
    public private(set) var snippetsProblem: ReplacementsStore.Problem?

    // Settings.
    public var hotkey: DictationHotkey {
        didSet {
            guard oldValue != hotkey else { return }
            defaults.set(hotkey.rawValue, forKey: Keys.hotkey)
            hotkeyMonitor.setHotkey(hotkey)
            // A block that names the key names the one that works now.
            waitingPresenter?.setWaiting(waitingWords, key: hotkey)
        }
    }

    public var soundsEnabled: Bool {
        didSet {
            guard oldValue != soundsEnabled else { return }
            defaults.set(soundsEnabled, forKey: Keys.sounds)
        }
    }

    /// Which microphone to record through, by its stable UID.
    ///
    /// `nil` means whatever the system calls default, which is what almost
    /// everyone wants and what the app did before this existed. The UID rather
    /// than the numeric device id, because the numbers are handed out per boot
    /// and reused — a stored one can name a different microphone tomorrow.
    public var inputDeviceUID: String? {
        didSet {
            guard oldValue != inputDeviceUID else { return }
            defaults.set(inputDeviceUID ?? "", forKey: Keys.inputDevice)
        }
    }

    /// The microphones this Mac can hear through, right now.
    public var availableInputDevices: [AudioInputDevice] { AudioInputDevices.available() }

    /// The chosen microphone as CoreAudio knows it, or `nil` for the default.
    ///
    /// A device that has been unplugged resolves to `nil` rather than failing:
    /// dictation still works through the default input, and `inputDeviceNotice`
    /// is what makes sure the person is told rather than left wondering why
    /// their headset is not being used.
    var preferredInputDeviceID: AudioDeviceID? {
        inputDeviceUID.flatMap(inputDevice) ?? protectedInputDevice(audioRoutingPolicy)
    }

    /// Set when the chosen microphone is not on this machine.
    public var inputDeviceNotice: String? {
        guard let inputDeviceUID, !inputDeviceUID.isEmpty else { return nil }
        guard inputDevice(inputDeviceUID) == nil else { return nil }
        return L10n.tr("The microphone you chose isn't connected. Dictation is using the system default.")
    }

    /// End every dictation with a space.
    ///
    /// Off by default: most dictations land in the middle of writing, where a
    /// stray space at the end is noise. On, it is for people who dictate in
    /// runs — without it the next phrase arrives welded to the last word.
    public var appendsTrailingSpace: Bool {
        didSet {
            guard oldValue != appendsTrailingSpace else { return }
            defaults.set(appendsTrailingSpace, forKey: Keys.trailingSpace)
        }
    }

    /// Finish a hands-free dictation when the talking stops.
    ///
    /// Hands-free only, and that is the whole design. While the key is held the
    /// person is holding it — they are saying with their hand that they have
    /// not finished, and a pause for thought is not an ending. Cutting a
    /// sentence off under a held key is what makes voice input feel hostile.
    var handsFreeEnd: SilencePolicy.Wait {
        didSet {
            guard oldValue != handsFreeEnd else { return }
            resetSilenceTimer()
            if handsFreeEnd != .manual {
                defaults.set(handsFreeEnd.rawValue, forKey: Keys.handsFreeSilenceSeconds)
            }
            // Keep the existing on/off value readable by older versions.
            defaults.set(stopsOnSilence, forKey: Keys.stopsOnSilence)
        }
    }

    public var stopsOnSilence: Bool {
        get { handsFreeEnd != .manual }
        set {
            handsFreeEnd = .init(
                enabled: newValue, seconds: defaults.integer(forKey: Keys.handsFreeSilenceSeconds)
            )
        }
    }

    /// The saved listening preference. Only a ready, explicitly taught voice
    /// can activate it. Ordinary dictations never create or complete a profile.
    public var voiceLockEnabled: Bool {
        didSet {
            guard oldValue != voiceLockEnabled else { return }
            noteAudienceChanged()
            controller?.audienceChanged()
            syncLiveWordsPresentation()
            defaults.set(voiceLockEnabled, forKey: Keys.voiceLockEnabled)
            if readsMyLips && learnsYourLipsEnabled { lipLearningConsentChanged() }
            if voiceLockEnabled {
                warmVoiceLockModelIfNeeded()
                // The lips come back with it.
                if readsMyLips { askForLipsCamera() }
            } else {
                gameRunner?.leave()
                invalidateVoiceLockEnrollment()
                // The lips rest with it, also in the middle of a sentence.
                if readsMyLips {
                    cancelLipCameraCapture()
                    restLipJoiner()
                }
            }
            tellMicrophonesOfTheVoice()
            voicePack.updatePlan()
            // Turned from Settings or the menu, too, while somebody speaks hands-free.
            if dictationState == .listening { lipsStartNext = readsMyLips && !lipsRest }
            switchesMayDiffer()
        }
    }

    /// Tracks the quiet. Reset per take, never shared between them.
    @ObservationIgnored private var silence = SilencePolicy()

    /// A bounded local technical history; the existing opt-out survives upgrades.
    public var detailedLogging: Bool {
        didSet {
            guard oldValue != detailedLogging else { return }
            defaults.set(detailedLogging, forKey: Keys.detailedLogging)
            EngineNotes.isDetailed = detailedLogging
            diagnostics.isEnabled = detailedLogging
        }
    }

    /// Where the app shows itself. Never nowhere — see `AppPresence`.
    public var presence: AppPresence {
        didSet {
            guard oldValue != presence else { return }
            defaults.set(presence.rawValue, forKey: Keys.presence)
            Self.applyDockPresence(presence)
        }
    }

    /// The Dock icon follows the choice; the menu bar icon follows it in the
    /// scene. `WindowFronting` keeps the app `.regular` while any main window
    /// is open (or minimized) and applies this choice once windows close.
    static func applyDockPresence(_ presence: AppPresence) {
        WindowFronting.syncActivationPolicy(presence: presence)
    }

    /// The shortcut that pastes the last take anywhere, or nothing.
    ///
    /// ⌃⌘V by default: one key away from the paste it stands in for.
    /// Clearing it is Off.
    public var lastTakeShortcut: KeyCombination? {
        didSet {
            guard oldValue != lastTakeShortcut else { return }
            defaults.set(lastTakeShortcut?.rawValue ?? "", forKey: Keys.lastTakeShortcut)
            applyCopyShortcut()
        }
    }

    /// The shortcut that starts and stops a recording, or nothing.
    ///
    /// Default is ⌃⌘R. Clearing it is Off — an empty defaults value, not a
    /// missing one, so the first launch and a deliberate clear stay different.
    public var recordingShortcut: KeyCombination? {
        didSet {
            guard oldValue != recordingShortcut else { return }
            defaults.set(recordingShortcut?.rawValue ?? "", forKey: Keys.recordingShortcut)
            applyRecordingShortcut()
        }
    }

    /// Point the second watcher at the chosen shortcut, or take it off the
    /// keyboard.
    private func applyCopyShortcut() {
        applyShortcutMonitor(lastTakeShortcutMonitor, shortcut: lastTakeShortcut)
    }

    private func applyRecordingShortcut() {
        applyShortcutMonitor(recordingShortcutMonitor, shortcut: recordingShortcut)
    }

    /// The shortcut that opens the screen recording choices and stops a
    /// recording, or nothing.
    ///
    /// Default is ⇧⌃⌘R: the Record chord with Shift. Clearing it is Off.
    public var screenRecordingShortcut: KeyCombination? {
        didSet {
            guard oldValue != screenRecordingShortcut else { return }
            defaults.set(screenRecordingShortcut?.rawValue ?? "", forKey: Keys.screenRecordingShortcut)
            applyScreenRecordingShortcut()
        }
    }

    private func applyScreenRecordingShortcut() {
        applyShortcutMonitor(screenRecordingShortcutMonitor, shortcut: screenRecordingShortcut)
    }

    /// The shortcut that edits the currently selected text with a spoken instruction.
    ///
    /// Default is ⌃⌘E. Clearing it is Off.
    public var editSelectionShortcut: KeyCombination? {
        didSet {
            guard oldValue != editSelectionShortcut else { return }
            defaults.set(editSelectionShortcut?.rawValue ?? "", forKey: Keys.editSelectionShortcut)
            applyEditSelectionShortcut()
        }
    }

    /// True while recording or applying an on-device voice edit to selected text.
    public private(set) var isEditingSelection = false

    /// The recording currently being summarized on-device, if any.
    public private(set) var summarizingRecordingID: UUID?

    /// Whether on-device Apple Intelligence is available on this Mac.
    public var isOnDeviceIntelligenceAvailable: Bool {
        intelligence.isAvailable
    }

    private func applyEditSelectionShortcut() {
        applyShortcutMonitor(editSelectionShortcutMonitor, shortcut: editSelectionShortcut)
    }

    private func applyMomentFlagShortcut() {
        applyShortcutMonitor(momentFlagShortcutMonitor, shortcut: momentFlagShortcut)
    }

    // MARK: - Roadmap Features State (#2, #4, #5, #6, #8, #9, #10, #11, #12, #14, #17, #19, #20, #21, #22, #23, #40)

    public var ramblePauseState = RamblePauseState()
    @ObservationIgnored var queuedPauseState: RamblePauseState?
    public var isRamblePaused = false {
        // A paused microphone may send no level callbacks before resuming.
        didSet { if oldValue != isRamblePaused { resetSilenceTimer() } }
    }
    public var pendingRecoveryDrafts: [CrashRecoveryDraft] = []

    /// The Mac's own sound goes down while the person dictates.
    public var quieterSound: Bool {
        didSet {
            guard oldValue != quieterSound else { return }
            defaults.set(quieterSound, forKey: RoadmapKeys.quieterSound)
            if !quieterSound {
                quieterSoundController.dictationEnded()
            } else {
                turnSoundDown()
            }
        }
    }

    public var checksWordsTwice: Bool {
        didSet {
            guard oldValue != checksWordsTwice else { return }
            defaults.set(checksWordsTwice, forKey: RoadmapKeys.checksWordsTwice)
            secondEars.isEnabled = checksWordsTwice
            if checksWordsTwice && secondEars.isAnyReady { controller?.secondEarEnabled() }
            voicePack.updatePlan()
            Task { await secondEars.onChange() }
        }
    }

    /// "Read my lips" camera choice, backed by `lipReadingEnabled`.
    /// Off by default; old stored values keep their meaning.
    public var readsMyLips: Bool {
        didSet {
            guard oldValue != readsMyLips else { return }
            defaults.set(readsMyLips, forKey: Self.lipReadingEnabledKey)
            defaults.set(true, forKey: WhatsNew.usedLips)
            tried(.lips)
            lipsWereLate = false
            let effectiveLearn = LearnLipsPolicy.effectiveSwitchValue(
                cameraSwitchOn: readsMyLips && lipReadingBuildEnabled,
                userPreference: defaults.object(forKey: Self.learnsYourLipsKey) as? Bool
            )
            isSyncingLearnsYourLips = true
            learnsYourLipsEnabled = effectiveLearn
            isSyncingLearnsYourLips = false
            if !readsMyLips {
                cancelLipCameraCapture()
                restLipJoiner()
            }
            lipLearningConsentChanged()
            switchOnWhatTheLipsNeed()
            tellMicrophonesOfTheVoice()
            voicePack.updatePlan()
            askForLipsCamera()
            if dictationState == .listening { lipsStartNext = readsMyLips && !lipsRest }
            switchesMayDiffer()
        }
    }

    /// The last whisper went in without the lips, because the Mac had no time for them.
    var lipsWereLate = false
    /// What one click on "Read my lips" brings, until the lips are turned off again.
    var fetchedForLips: [VoiceBundleItem] = []
    /// Nobody had asked for the better English before.
    @ObservationIgnored var fetchesEnglishForLips = false
    /// What became of the lips in the last dictation with the camera (`lipsObstacle`).
    var lastLips: LipsReport?
    /// A test has no model that could read lips.
    var lipsAreReadyForTests: Bool?
    /// Nor does everyone in it write for one person (`lipsMaySee`).
    var lipsMaySeeForTests: Bool?
    /// Only the capabilities are held for a take. Their explanations stay live.
    var switchesInTheWindow: [MainSwitch]?
    var lipsStartNext = false

    /// Whether the mouth in front of the camera has proven to be the person's, so that it
    /// may say words nobody heard (`KnownMouth`). This yes or no is all that is kept of it.
    var knowsYourMouth: Bool {
        didSet {
            guard oldValue != knowsYourMouth else { return }
            if knowsYourMouth {
                defaults.set(true, forKey: Self.knowsYourMouthKey)
            } else {
                defaults.removeObject(forKey: Self.knowsYourMouthKey)
            }
        }
    }

    @ObservationIgnored private var isSyncingLearnsYourLips = false

    /// "Learn my lips" switch: off by default until turned on, active only
    /// while the camera row is on. Stored `true` values keep their meaning.
    public var learnsYourLipsEnabled: Bool {
        didSet {
            guard oldValue != learnsYourLipsEnabled else { return }
            if !isSyncingLearnsYourLips {
                defaults.set(learnsYourLipsEnabled, forKey: Self.learnsYourLipsKey)
            }
            if !isSyncingLearnsYourLips { lipLearningConsentChanged() }
        }
    }

    /// Summary shown in Settings ("Learn my lips"): minutes learned, whether the
    /// personal version is active, and whether anything about this person's lips
    /// lies on the disk, learned here or made for them.
    public internal(set) var learnsYourLipsSummary: LearnLipsSummary = .empty
    /// The camera queue can still be opening a reader when permission changes.
    let personalLipRevision = OSAllocatedUnfairLock(initialState: UInt64(0))
    /// Most recently active camera key for lip learning summary display.
    @ObservationIgnored var activeLipLearningCameraKey: String?
    /// Most recently observed raw camera UID (used to query per-(camera, mic) offset).
    @ObservationIgnored var activeLipCameraUID: String?

    /// "Try new things early", and what the person chose for each experiment.
    var early: EarlyAccess {
        didSet {
            guard oldValue != early else { return }
            early.save(in: defaults)
            if oldValue.isOn != early.isOn { updater.earlyAccessChanged(isOn: early.isOn) }
            experimentsChanged()
            // Two of them change what the microphones do from the next take on.
            tellMicrophonesOfTheVoice()
        }
    }

    func isTrying(_ experiment: Experiment) -> Bool {
        early.tries(experiment, onlyMe: isVoiceLockActive, isMacBook: voicePack.isMacBook)
    }

    public var autoPauseMedia: Bool {
        didSet {
            guard oldValue != autoPauseMedia else { return }
            defaults.set(autoPauseMedia, forKey: RoadmapKeys.autoPauseMedia)
            mediaPlaybackController.setEnabled(autoPauseMedia)
        }
    }
    public var activeRepoContext: RepoContextSnapshot?
    /// The repository scan of the take in progress; the end of the take cancels it.
    @ObservationIgnored var repoContextScan: Task<Void, Never>?

    public var rollingChainsByHistoryID: [UUID: RollingRambleChain] = [:]
    /// Dictations that were deleted a moment ago and can still come back.
    private(set) var justDeleted: JustDeleted?
    @ObservationIgnored private var endOfUndo: Task<Void, Never>?
    public var continuingHistoryEntryID: UUID?
    /// The dictation session currently continuing `continuingHistoryEntryID`.
    @ObservationIgnored var continuingSessionID: DictationSessionID?
    /// Continuation sessions cancelled because their owning History row was deleted.
    @ObservationIgnored private var cancelledContinuingSessions: Set<DictationSessionID> = []
    public var shapedRambles: [UUID: ShapedRamble] = [:]
    public var shapingEntryID: UUID?

    /// Notes written by hand next to a recording, by an earlier version. They
    /// are shown and never written again.
    public internal(set) var meetingNotesByRecordingID: [UUID: [ManualNoteBullet]] = [:]

    public var sendItPolicy: SendItTargetPolicy {
        didSet {
            guard oldValue != sendItPolicy else { return }
            if let data = try? JSONEncoder().encode(sendItPolicy) {
                defaults.set(data, forKey: RoadmapKeys.sendItPolicy)
            }
        }
    }

    /// The AI apps that are told which words were whispered. None: nobody listens for a whisper.
    public var whisperNotePolicy: WhisperNotePolicy {
        didSet {
            guard oldValue != whisperNotePolicy, let data = try? JSONEncoder().encode(whisperNotePolicy) else { return }
            defaults.set(data, forKey: RoadmapKeys.whisperNotePolicy)
        }
    }

    public var translateTargetLanguage: String {
        didSet {
            guard oldValue != translateTargetLanguage else { return }
            defaults.set(translateTargetLanguage, forKey: RoadmapKeys.translateTargetLanguage)
        }
    }
    /// A dictation in another language, and which one: the language chosen
    /// for the next translation says nothing about this one.
    public struct Translation: Equatable, Sendable {
        public let text: String
        public let language: String
        /// It is what the page shows now, and not the words that were said.
        var isShown = true
    }
    public internal(set) var translations: [UUID: Translation] = [:]
    /// Why a dictation was not shaped or translated. It belongs to that one.
    public struct ShapeProblem: Equatable, Sendable {
        public let entryID: UUID
        public let message: String
    }
    public internal(set) var shapeProblem: ShapeProblem?

    public var rambleStats = RambleStatsSnapshot()
    /// How often this person whispered here, and what their lips changed.
    var whispersAndLips = WhispersAndLips()
    /// The person's other devices, with the same dictionary and numbers.
    private(set) var devices: Devices?
    public var momentFlagsByItemID: [UUID: MomentFlagTimeline] = [:]

    public var momentFlagShortcut: KeyCombination? {
        didSet {
            guard oldValue != momentFlagShortcut else { return }
            defaults.set(momentFlagShortcut?.rawValue ?? "", forKey: RoadmapKeys.momentFlagShortcut)
            applyMomentFlagShortcut()
        }
    }

    public let rollingRamblePolicy = RollingRamblePolicy()
    public let hardwareTriggers: HardwareTriggerController
    let rambleRecall = RambleRecall()
    @ObservationIgnored public var offlineTranslator: any OfflineTranslating = SystemOfflineTranslator()

    let mediaPlaybackController: MediaPlaybackController
    let quieterSoundController: QuieterSoundController
    let spacebarPauseInterceptor: any SpacebarPauseIntercepting
    let protectedInputDevice: @Sendable (AudioRoutingPolicy) -> AudioDeviceID?
    let momentFlagShortcutMonitor: (any ShortcutMonitoring)?
    @ObservationIgnored var crashRecoveryDraftStore: CrashRecoveryDraftStore?
    @ObservationIgnored var rambleStatsStore: RambleStatsStore?
    @ObservationIgnored var whispersAndLipsStore: WhispersAndLipsStore?
    /// The dictations are counted one after the other, in the order they ended.
    @ObservationIgnored var signsCounting: Task<Void, Never>?
    @ObservationIgnored var momentFlagsFileURL: URL?
    @ObservationIgnored var lastLivePreviewText: String?
    @ObservationIgnored nonisolated(unsafe) var recoveryCheckpointTask: Task<Void, Never>?

    /// A field in Settings is waiting for new keys. The app's own shortcuts rest
    /// meanwhile: the system would keep their keys from the field and do what
    /// they are for, so pressing one started a recording instead.
    public var isRecordingShortcut = false {
        didSet {
            guard oldValue != isRecordingShortcut else { return }
            applyDictationKeys()
            applyAllShortcuts()
        }
    }

    /// The dictation key, the side buttons and the clicker. They need
    /// Accessibility, and rest while a field in Settings waits for keys: the
    /// dictation key is often the ⌘ of the keys it waits for. A dictation that
    /// runs already keeps them, or nothing could end it.
    private func applyDictationKeys() {
        let isListening = isRecordingShortcut && dictationState == .idle
        if accessibilityGranted, !isListening, sessionIsAvailable {
            hotkeyMonitor.start()
            hardwareTriggers.startMonitoringIfNeeded(accessibilityTrusted: true)
        } else {
            hotkeyMonitor.stop()
            hardwareTriggers.stopMonitoring()
        }
    }

    private func applyAllShortcuts() {
        applyCopyShortcut()
        applyRecordingShortcut()
        applyScreenRecordingShortcut()
        applyEditSelectionShortcut()
        applyMomentFlagShortcut()
    }

    private func applyShortcutMonitor(
        _ monitor: (any ShortcutMonitoring)?,
        shortcut: KeyCombination?
    ) {
        guard let monitor else { return }
        monitor.setShortcut(shortcut)
        guard shortcut != nil else { return }
        guard !isRecordingShortcut else {
            monitor.stop()
            return
        }
        // A hot key needs no permission, unlike the dictation key: a recording
        // starts without Accessibility, and what does need it says so.
        if !monitor.isRunning { monitor.start() }
    }

    public var overlayPlacement: DictationOverlayPlacement {
        didSet {
            guard oldValue != overlayPlacement else { return }
            defaults.set(overlayPlacement.rawValue, forKey: Keys.overlayPlacement)
            (overlay as? any OverlayPlacementConfiguring)?.placement = overlayPlacement
            (overlay as? any OverlaySizeConfiguring)?.showSample()
        }
    }

    /// How large the listening window is while the person speaks.
    public var overlaySize: DictationOverlaySize {
        didSet {
            guard oldValue != overlaySize else { return }
            defaults.set(overlaySize.rawValue, forKey: Keys.overlaySize)
            let window = overlay as? any OverlaySizeConfiguring
            window?.size = overlaySize
            window?.showSample()
        }
    }

    /// The window draws the key that finishes a take with the hands free once, and once more for
    /// another key. After that only With details and the pointer show it.
    private var shownFinishKeys: [String] {
        defaults.stringArray(forKey: Keys.shownFinishKey)
            ?? defaults.string(forKey: Keys.shownFinishKey).map { [$0] } ?? []
    }

    /// Shows rolling partial text inside the dictation block while speaking.
    /// While words are visible, the panel is excluded from screen captures.
    public var showsLivePreview: Bool {
        didSet {
            guard oldValue != showsLivePreview else { return }
            defaults.set(showsLivePreview, forKey: Keys.showsLivePreview)
            syncLiveWordsPresentation()
            controller?.setLiveWordsAlwaysShows(showsLivePreview)
            if !showsLivePreview, (overlay as? any TakeShowing)?.shownTake.isPointedAt != true {
                (overlay as? any LivePreviewPresenting)?.setLivePreview(nil)
            }
        }
    }

    /// Opt-in botless call detection: offers a quiet "Record locally?" banner
    /// when a calling app is using the microphone while OpenRamble is idle.
    public var detectCalls: Bool {
        didSet {
            guard oldValue != detectCalls else { return }
            defaults.set(detectCalls, forKey: Keys.detectCalls)
            reconcileCallDetector()
        }
    }

    /// Opt-in on-device CoreSpotlight indexing for Library recordings and dictations.
    /// Turning this off immediately removes all OpenRamble items from Spotlight.
    public var spotlightIndexingEnabled: Bool {
        didSet {
            guard oldValue != spotlightIndexingEnabled else { return }
            defaults.set(spotlightIndexingEnabled, forKey: Keys.spotlightIndexingEnabled)
            if spotlightIndexingEnabled {
                reindexAllInSpotlight()
            } else {
                SpotlightIndexer.removeAll()
            }
        }
    }

    /// Recording or dictation ID opened from a macOS Spotlight result.
    public var pendingSpotlightItemID: UUID?

    /// Replacement dictionary. Changes only through the methods below: direct write bypassed
    /// would check that the dictionary can be saved at all.
    public private(set) var replacements: [DictionaryReplacement] {
        didSet { publishVocabulary() }
    }

    /// The written forms of the person's own dictionary, for the decoder.
    ///
    /// Only what the person taught. The built-in starter set is Russian
    /// spellings of English terms, which leaning toward the Latin form does
    /// not fix (measured: 1 of 34 with and without), and someone who never
    /// teaches a word decodes exactly as before. Entries marked
    /// `noAcousticBoost` stay text-only, as they always have.
    static func vocabularyTerms(from replacements: [DictionaryReplacement]) -> [String] {
        var seen = Set<String>()
        return replacements
            .filter { !$0.noAcousticBoost }
            .map(\.written)
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// Dictation and file transcription share the dictionary; dictation also
    /// receives take-scoped terms extracted from the active repository and field
    /// merged via `DynamicVocabularyPriority`.
    func publishVocabulary() {
        let base = Self.vocabularyTerms(from: replacements)
        let dictationTerms = effectiveRecognitionVocabulary
        let forms = TaughtForm.forms(for: replacements, snippets: snippets, ownNames: ownNames)
        // Only personal dictionary entries are names for the Russian reader.
        secondEars.setRussianVocabulary(base)
        Task { [transcriber, importRecognizer] in
            await transcriber?.setTaught(forms)
            await transcriber?.setVocabulary(dictationTerms)
            await importRecognizer?.setTaught(forms)
            await importRecognizer?.setVocabulary(base)
        }
    }

    /// The recognizer for dictation learns which languages the person writes
    /// in. The one for files doesn't: a file can hold anybody's voice.
    private func publishLanguages() {
        let keyboards = keyboardLanguages()
        let languages = PersonLanguages.codes(keyboards: keyboards.enabled, preferred: keyboards.preferred)
        Task { [transcriber] in await transcriber?.setLanguages(languages) }
    }

    private func captureFieldContextIfEnabled() {
        guard useFieldContext else { return }
        let value = focusedFieldReader.captureFocusedField()?.value()
        let terms = value.map { FieldContextTerms.extract(from: $0) } ?? []
        guard terms != activeFieldContextTerms else { return }
        activeFieldContextTerms = terms
        publishVocabulary()
    }

    func clearFieldContext() {
        guard !activeFieldContextTerms.isEmpty else { return }
        activeFieldContextTerms = []
        publishVocabulary()
    }

    private enum Keys {
        static let hotkey = "hotkey"
        static let sounds = "soundsEnabled"
        static let lastTakeShortcut = "copyShortcut"
        static let recordingShortcut = "recordingShortcut"
        static let screenRecordingShortcut = "screenRecordingShortcut"
        static let screenRecordingHint = "screenRecordingHint"
        static let editSelectionShortcut = "editSelectionShortcut"
        static let trailingSpace = "appendsTrailingSpace"
        static let inputDevice = "inputDeviceUID"
        static let presence = "presence"
        static let detailedLogging = "detailedLogging"
        static let stopsOnSilence = "stopsOnSilence"
        static let handsFreeSilenceSeconds = "handsFreeSilenceSeconds"
        static let overlayPlacement = "overlayPlacement"
        static let overlaySize = "overlaySize"
        static let shownFinishKey = "shownFinishKey"
        static let showsLivePreview = "showsLivePreview"
        static let coverHistoryText = "coverHistoryText"
        static let historyRetention = "historyRetention"
        static let detectCalls = "detectCalls"
        static let spotlightIndexingEnabled = "spotlightIndexingEnabled"
        static let voiceLockEnabled = "voiceLockEnabled"
        /// Hidden switch for raw three-channel built-in MacBook beamforming (off by default).
        static let threeMicrophonesEnabled = ThreeMicSettings.enabledKey
        /// Hidden switch for the three-microphone whisper owner rule (off by default).
        static let usesPersonalModel = "usesPersonalModel"
        static let voiceLessonsAllowed = "voiceLessonsAllowed"
        static let replacements = "replacements"
        static let snippets = "voiceSnippets"
        static let seenVoiceUpgradeModelID = "seenVoiceUpgradeModelID"
        /// macOS global setup: what pressing 🌐 does.
        static let fnUsage = "AppleFnUsageType"
    }

    let defaults: UserDefaults
    let diagnostics: DictationLogFile
    let paths: AppPaths
    private let permissions: any PermissionReading
    private let accessibilityManager: any AccessibilityManaging
    /// Keeps one level update in flight at a time. See `LevelUpdateGate`.
    private let levelGate = LevelUpdateGate()
    let hotkeyMonitor: any HotkeyMonitoring
    private let lastTakeShortcutMonitor: (any ShortcutMonitoring)?
    private let recordingShortcutMonitor: (any ShortcutMonitoring)?
    private let screenRecordingShortcutMonitor: (any ShortcutMonitoring)?
    private let editSelectionShortcutMonitor: (any ShortcutMonitoring)?
    let intelligence: any OnDeviceIntelligenceServicing
    let inserter: any TextInserting
    let targetApplicationSnapshot: @Sendable () -> TargetApplication?
    private let clipboardRestoreReporter: ClipboardRestoreReporter
    let overlay: any OverlayPresenting
    private let makeSounds: @MainActor (@escaping @MainActor () -> Bool) -> any Sounding
    private let makeCapture: (
        URL,
        @escaping @Sendable (DictationSessionID, AudioCaptureError) -> Void,
        @escaping @Sendable ([Float]) -> Void,
        @escaping @Sendable (DictationSessionID) -> Void,
        @escaping @Sendable () -> AudioDeviceID?
    ) -> any AudioCapturing
    private let inputDevice: @Sendable (String) -> AudioDeviceID?
    let activeInputDeviceUID: @Sendable (AudioDeviceID?) -> String?
    private let transcribe: (@escaping @Sendable () -> URL) -> @Sendable (URL) async throws -> ASRResult
    private let recoveryInsertionDeadline: Duration
    private let engineWarmupRetryDelayOverride: Duration?
    private let recordingRecoveryCompatibilityGrace: TimeInterval
    private let recordingRecoveryMaintenanceRetryDelay: TimeInterval
    private let recordingRecoveryIdleScanInterval: TimeInterval
    private let permissionPollInterval: TimeInterval
    let modelDownloader: any ModelDownloading
    private let requestMicrophoneAccess: () async -> Bool
    private let openMicrophoneSettingsPane: () -> Void
    /// System Settings was opened from here for the microphone, which is still off.
    @ObservationIgnored private var awaitsMicrophoneFromSettings = false
    private let activateApplication: () -> Void
    private let workspaceNotifications: NotificationCenter
    private let notifications: NotificationCenter
    private let replacementsStore: ReplacementsStore
    private let snippetsStore: SnippetsStore
    private let cleanupLegacyAgentStaging: @Sendable () throws -> Void
    private let makeMeetingCapture: AppEnvironment.MeetingCaptureFactory
    private let makeScreenMeetingCapture: AppEnvironment.ScreenMeetingCaptureFactory
    private let makeScreenRecordingCapture: AppEnvironment.ScreenRecordingFactory
    private let readScreenCapturePermissionState: AppEnvironment.ScreenCapturePermissionStateReader
    private let listScreenDisplays: @MainActor () async throws -> [ScreenDisplayOption]
    private let trashItem: @Sendable (URL) throws -> Void
    private let typingProtection: @MainActor () -> TypingProtection
    private let typingProtectionPollInterval: Duration
    let copyText: @MainActor (String) throws -> Void
    private let waitingTapLimit: Duration
    private let copiedDismissDelay: Duration
    private let copiedHoverResumeDelay: Duration
    private let announcer: any AccessibilityAnnouncing
    private let openSystemAudioSettingsPane: @MainActor () -> Void
    private let requestCamera: @MainActor () async -> Bool
    var lipsCameraWaits = false
    private let playSystemAudioProbe: @Sendable () -> Void
    @ObservationIgnored private var lastProbeAt: ContinuousClock.Instant?
    @ObservationIgnored private var silentSystemProbeAt: ContinuousClock.Instant?

    /// Updates. A separate object with its own subscribers: check mark
    /// autochecks live in Sparkle settings, not in our `defaults`.
    public let updater = SparkleUpdater()

    @ObservationIgnored private var store: ModelStore?
    /// A dictation without words has the model read. The model of a test is an
    /// empty file of the right size.
    @ObservationIgnored var doubtsItsModel = true
    @ObservationIgnored private var didReadEveryByte = false
    /// Identical Voice v3 weights shipped under the pre-HF GGUF header metadata.
    /// Honored as current so Macs that already hold it do not re-download 486 MB.
    @ObservationIgnored private var equivalentCurrentStore: ModelStore?
    /// The model the current one replaced, if this Mac still holds it. It
    /// keeps dictation working until the current model verifies and loads.
    @ObservationIgnored private var previousStore: ModelStore?
    @ObservationIgnored private var primaryEngineDirectory: URL?
    @ObservationIgnored private var equivalentCurrentEngineDirectory: URL?
    @ObservationIgnored var currentEngineDirectory: URL?
    @ObservationIgnored private var previousEngineDirectory: URL?
    private var hebrewStore: ModelStore?
    @ObservationIgnored private var hebrewEngineDirectory: URL?
    /// The Hebrew store is downloading or deleting: its own word is final
    /// until it finishes, and a look at the disk would contradict it.
    @ObservationIgnored private var isHebrewStoreBusy = false
    private var diarizationStore: ModelStore?
    @ObservationIgnored var diarizationModelDirectory: URL?
    private(set) var diarizationModelBytes: Int64 = 0
    @ObservationIgnored private var diarizationModelFileCount = 0
    @ObservationIgnored private var currentModelName = (try? ModelManifest.bundled().displayName) ?? "OpenRamble Voice v5"
    @ObservationIgnored private var previousModelName = ""
    @ObservationIgnored private var installCancelRequested = false
    @ObservationIgnored private var isDiarizationStoreBusy = false
    @ObservationIgnored private var voiceprintStore: VoiceprintStore?
    @ObservationIgnored var voiceLockStore: VoiceLockProfileStore?
    @ObservationIgnored var voiceCleanerOwnerStore: VoiceCleanerOwnerStore?
    @ObservationIgnored var usualVoicesStore: UsualVoiceStore?
    @ObservationIgnored var voiceOfferStateStore: VoiceOfferStateStore?
    @ObservationIgnored var pendingDeletionStore: PendingDeletionStore?
    /// The buttons that have not done all they said.
    private(set) var deletionProblems: [DeletionScope: DeletionProblem] = [:]
    @ObservationIgnored var voiceCleaners: VoiceCleaners?
    @ObservationIgnored var threeMicDirectionStore: OreThreeMicDirectionStore?
    @ObservationIgnored var whisperOwnerPlaceStore: OreWhisperOwnerPlaceStore?
    @ObservationIgnored let whisperOwnerLoader = OreWhisperOwnerLoader()
    @ObservationIgnored var threeMicProvider: OreThreeMicProvider? { didSet { tellMicrophonesOfTheVoice() } }
    #if arch(arm64) && RAMBLE_THREE_MIC_TRIAL
    let testMicrophones: ThreeMicTrial?
    #endif
    @ObservationIgnored var cleanerOwnerTask: Task<Void, Never>?
    @ObservationIgnored var cleanerModelsFolder: URL?
    /// Settings ask for the lesson once more; see `refreshCleanerNeedsLesson`.
    var cleanerNeedsLesson = false
    /// Test seams for the hidden voice cleaner; nil in production.
    @ObservationIgnored var makeVoiceCleaner: ((URL) -> any VoiceCleanerBacking)?
    @ObservationIgnored var locateVoiceCleanerFile: (@Sendable (URL) -> URL?)?
    @ObservationIgnored var cleanerMarksOfSound: (@Sendable ([Float], VoiceLockProfile) async -> [Float]?)?
    @ObservationIgnored var cleanerLikenessOfSound: (@Sendable ([Float], VoiceLockProfile) async -> Float?)?
    @ObservationIgnored var cleanerReadSound: (@Sendable ([Float], SpeakerConditioning, @escaping @Sendable () -> Bool) async throws -> ASRResult)?
    let voiceLockGate = VoiceLockGate()
    @ObservationIgnored private var readingVoiceHistory = false
    @ObservationIgnored var voiceLockTeachingTask: Task<Void, Never>? {
        didSet { if voiceLockTeachingTask == nil { readingVoiceHistory = false } }
    }
    @ObservationIgnored var voiceLockTeachingSource: LessonMicrophone?
    @ObservationIgnored var voiceLockResetGeneration: UInt64 = 0
    let speakerDiarizer = CoreMLSpeakerDiarizer()
    /// Turns sound into a voice in place of the speaker model. Only tests set it.
    @ObservationIgnored var voiceOfSound: (@Sendable ([Float]) async -> [Float]?)?
    /// The game runner, built lazily while a door may be shown.
    @ObservationIgnored var gameRunner: GameRunner?
    @ObservationIgnored private var gamePermissionTask: Task<Bool, Never>?
    @ObservationIgnored private var gameGrantRevision = 0
    private var pendingGamePress: (handsFree: Bool, hardware: Bool, target: TargetApplication?)? {
        didSet {
            // The key has to know hands-free before it can begin: the next press ends it.
            let isHandsFree = pendingGamePress?.handsFree == true
            guard isHandsFree != (oldValue?.handsFree == true) else { return }
            hotkeyMonitor.isHandsFreeActive = isHandsFree
        }
    }
    /// Allow can end a pending press between two taps. The second one still
    /// writes where the first one was made.
    @ObservationIgnored private var firstTapDestination: (() -> TargetApplication?)?
    /// The take that the last press of the dictation key began, if it began one.
    @ObservationIgnored private var keyTake: DictationSessionID?
    /// Only the take begun last can still be open. When a mouse button began it,
    /// the key's release and its shortcuts are not about it.
    private var keyBeganLastTake: Bool { keyTake != nil && keyTake == controller?.lastAdmission }

    var gameCaptureActive: Bool {
        pendingGamePress != nil || dictationState != .idle || meetingState != .idle
    }

    /// Test seams for `GameRunner`, so tests never open a real microphone,
    /// loudspeaker, or CoreML speaker model.
    @ObservationIgnored var gameKeyIsDown: (UInt16) -> Bool = {
        CGEventSource.keyState(.combinedSessionState, key: $0)
    }
    @ObservationIgnored var makeGameMicrophone: (@Sendable (AudioDeviceID?) -> any MeetingAudioSource)?
    @ObservationIgnored var makeGameOutput: (@MainActor () -> any GameNoiseOutput)?
    @ObservationIgnored var makeGameRecognizer: (@MainActor () -> any GameRecognizing)?
    // Conditioning runs synchronously on its speaker actor. Never put page
    // work ahead of the person's own voice check.
    @ObservationIgnored var gameDiarizer: any GameVoiceModel = CoreMLSpeakerDiarizer()
    @ObservationIgnored var gameSpeakerConditioning: (@Sendable ([Float]) async -> SpeakerConditioning?)?
    @ObservationIgnored var gameStreamStallTimeout: Duration? = GameRunner.defaultStreamStallTimeout
    /// Suspends while a game-only cold warm-up runs so no diagnostic entry is
    /// written to the support log during the game.
    @ObservationIgnored private var suppressDiagnosticsForGame = false
    private let callDetector = CallDetector()
    private let callDetectionBanner = CallDetectionBanner()
    /// The engine refused Hebrew files that passed verification. Kept until
    /// the person repairs or removes them, as `engineLoadFailure` is.
    @ObservationIgnored private var hebrewLoadFailure: String?
    @ObservationIgnored private var personalModelFolder: PersonalModelFolder?
    @ObservationIgnored private var shippedModelFile: ModelManifest.File?
    @ObservationIgnored private let lessonSurroundings: LessonCenter.Surroundings?
    /// The personal version the engine refused. A newer one lies in another
    /// folder and is tried again.
    @ObservationIgnored private var refusedPersonalModel: URL?
    let keyboardLanguages: @MainActor () -> KeyboardLanguages
    private let keyboardNotifications: NotificationCenter
    let lipReadingBuildEnabled: Bool
    let makeLipCamera: (@Sendable () -> any LipCameraCapturing)?
    let makeLipJoiner: (@Sendable (LipReadingPolicy.LocalModelPath) -> any LipPieceJoining)?
    let makeLipVoiceMatcher: (@Sendable (LipReadingPolicy.LocalModelPath) -> (any LipVoiceMatching)?)?
    let makeLipLearner: (@Sendable (LipReadingPolicy.LocalModelPath, URL) -> (any LipMapAdapting)?)?
    let lipLearningSyncScorer: (@Sendable ([Float], Int, EyesLearningCapture) -> (mouthMatchScore: Double, acousticCondition: LipReadingPolicy.AcousticCondition?)?)?
    let lipLearningDateProvider: @Sendable () -> Date
    let lipReadingClock: @Sendable () -> Double
    let lipReadingDeadline: Duration
    let lipReadingLanguageDetector: @Sendable (String) -> Bool
    /// Lazily created only when the hidden lip-reading switch is enabled.
    /// `nonisolated(unsafe)` so `AppState.deinit` can guarantee camera shutdown.
    @ObservationIgnored nonisolated(unsafe) var lipCameraStorage: (any LipCameraCapturing)?
    @ObservationIgnored var lipJoinerStorage: (path: String, joiner: any LipPieceJoining)?
    /// Only where the file of a trial lies there (`russianLips`).
    @ObservationIgnored var russianLipsReader: OreRussianLips?
    @ObservationIgnored var lipVoiceMatcherStorage: (path: String, matcher: (any LipVoiceMatching)?)?
    @ObservationIgnored var lipTakeCoordinatorStorage: LipTakeCoordinator?
    @ObservationIgnored var lipLearnerStorage: (path: String, learner: any LipMapAdapting)?
    @ObservationIgnored var lipLearnCoordinatorStorage: LearnLipsCoordinator?
    /// "Let Ramble learn my lips", from its first line until the page has told how it ended.
    var lipLesson: LipLesson?
    /// What dictations teach the lips, once the person has said yes (`lipsMayLearn`).
    var everydayLips: EverydayLips?
    /// A test has no helper to learn with.
    var canTeachLipsForTests: Bool?
    var learnsLipsFromDictationsForTests: Bool?
    /// Or it has one that doesn't lie in an app, and a Mac that nobody leaves alone for a night.
    @ObservationIgnored var lipHelperForTests: URL?
    @ObservationIgnored var lipSurroundingsForTests: ((inout EverydayLips.Surroundings) -> Void)?
    /// The six lines after which Ramble knows the person, until their page is left.
    var readingLesson: ReadingLesson?
    /// Where those lines are read into. The camera opens for nothing else then.
    @ObservationIgnored weak var readingPad: (any ReadingPad)?
    @ObservationIgnored var lipSyncScorerStorage: (path: String, scorer: OreLipSyncScorer)?
    @ObservationIgnored var cameraOffsetTrackerStorage: (path: String, tracker: any CameraOffsetTracking)?
    @ObservationIgnored var lipLearningPrepTask: Task<Void, Never>?
    /// Which of the two folders recognition loads from; see `ModelLineup`.
    @ObservationIgnored private(set) var activeModel: ActiveModelDirectory?
    /// The lineup chose another model while a dictation was running.
    @ObservationIgnored private var modelSwitchPending = false
    @ObservationIgnored var historyStore: DictationHistoryStore?
    /// When the History folder was last searched for files that no entry names.
    @ObservationIgnored private var lastHistorySweep = Date.distantPast
    private var mainModelBytes: Int64 = 0
    @ObservationIgnored private var mainModelFileCount = 0
    @ObservationIgnored var transcriber: (any DictationRecognizing)?
    @ObservationIgnored private var recordingRecovery: RecordingRecoveryStore?
    @ObservationIgnored private var recordingRecoveryMaintenanceTask: Task<Void, Never>?
    @ObservationIgnored private var soundPackingTask: Task<Void, Never>?
    /// Sounds that cannot be packed. They are not tried again before the next launch.
    @ObservationIgnored private var soundsLeftAlone: Set<String> = []
    /// Unfinished dictations that are in the list since this launch, by file name.
    @ObservationIgnored private var takenUp: Set<String> = []
    @ObservationIgnored private var engineReadinessTask: Task<Void, Never>?
    @ObservationIgnored var controller: DictationController?
    /// Is the model being installed right now?
    @ObservationIgnored private(set) var isInstalling = false
    /// Core ML failure during warm-up. The files on the disk are intact, so inspection
    /// does not see the failure disk - the state is kept here until explicit recovery.
    @ObservationIgnored private var engineLoadFailure: String?
    /// Retry/Delete recovery are performed one at a time and block the hotkey.
    var isRecoveryOperationActive: Bool { pasteTask != nil }
    @ObservationIgnored private var recoveryGeneration: UInt64 = 0
    @ObservationIgnored private var pasteTask: Task<Void, Never>?
    @ObservationIgnored private var pastingEntryID: HistoryEntry.ID?
    /// A press of the dictation key while a paste of the last take finishes
    /// its paste, and whether that key is up again. If the text landed, the
    /// person went on: the press starts its take once the paste is done.
    @ObservationIgnored private var pressDuringRecovery: (target: TargetApplication?, released: ContinuousClock.Instant?)?
    @ObservationIgnored var microphoneLevelDriver: any MicrophoneLevelDriving
    /// How far the microphone was turned up in the take that is running or just ended.
    @ObservationIgnored var takeLevel: MicrophoneLevel?
    /// Watches how long words can still be taken back.
    @ObservationIgnored var takeBackWatch: Task<Void, Never>?
    /// Somebody just turned the microphone up, and this is what it did. Until the next dictation,
    /// on every page that asked for it.
    var louderMicrophone: String?
    @ObservationIgnored var openSoundInputSettings: @MainActor () -> Void = Permissions.openSoundInputSettings
    /// History could not keep the take (or its recording) now ending. Said
    /// inside the take's one notice, by `takeEndingNotice`.
    @ObservationIgnored private var takeSaveNotice: TakeSaveNotice?
    /// Model preparation is single-flight at the AppState boundary as well as
    /// inside the worker. This keeps UI state and recovery decisions causal
    /// when startup, wake and memory-pressure events arrive together.
    @ObservationIgnored private var engineWarmupTask: Task<EngineWarmupOutcome, Never>?
    @ObservationIgnored private var engineWarmupTaskRevision = 0
    /// At most one bounded retry loop may exist. A transient worker failure
    /// never becomes a model-redownload request.
    @ObservationIgnored private var engineWarmupRetryTask: Task<Void, Never>?
    @ObservationIgnored private var engineWarmupRetryRevision = 0

    /// Observer of edits of inserted text - learns the dictionary automatically.
    let editWatcher: EditLearningWatcher
    private let focusedFieldReader: any FocusedFieldReading
    @ObservationIgnored var activeFieldContextTerms: [String] = []

    /// Whether to learn from edits of inserted text. Only the field is read
    /// where the application itself inserted it, and only in the first half a minute.
    ///
    /// **Disabled by default.** This is the only place where the application
    /// looks into the contents of someone else's window - and the promise of the product sounds like
    /// “we read exactly the bundle id of the active application: not the screen, not the content.”
    /// While the toggle switch was set to `true` and it was not in the settings, the promise was
    /// false, and the person had no way to notice it. Inclusion is conscious
    /// human action, not our default.
    public var learnFromEdits: Bool {
        didSet {
            guard oldValue != learnFromEdits else { return }
            defaults.set(learnFromEdits, forKey: Self.learnFromEditsKey)
            if !learnFromEdits { editWatcher.cancel() }
        }
    }
    nonisolated static let learnFromEditsKey = "learnFromEdits"

    /// Whether the person writes "ещё" or "еще", "вы" or "Вы", as four numbers.
    /// Learned from saved "Always" corrections in Ramble's own window, and with
    /// `learnFromEdits` from what they change and type beside a dictation.
    @ObservationIgnored private(set) var writingHabits: WritingHabits {
        didSet {
            guard oldValue != writingHabits, let data = try? JSONEncoder().encode(writingHabits) else { return }
            defaults.set(data, forKey: Self.writingHabitsKey)
        }
    }

    nonisolated static let writingHabitsKey = "writingHabits"

    /// Counts and dates of post-dictation voice / whisper offers (`VoiceOfferPolicy`),
    /// in `voice-offer-state.json`. Never stores words, audio, or speaker identity.
    var voiceOfferState: VoiceOfferState {
        didSet {
            guard oldValue != voiceOfferState else { return }
            _ = finishDeletion(for: .forgetMyVoice)
            try? voiceOfferStateStore?.save(voiceOfferState)
        }
    }

    /// How like his sample the person sounds, for each microphone, as in `usual-voices.json`.
    @ObservationIgnored var usualVoices: [String: UsualVoice] = [:] {
        didSet {
            guard oldValue != usualVoices else { return }
            _ = finishDeletion(for: .forgetMyVoice)
            try? usualVoicesStore?.save(usualVoices)
        }
    }

    nonisolated static let voiceOfferStateKey = VoiceOfferStateStore.olderKey
    @ObservationIgnored var voiceOfferTask: Task<Void, Never>?
    @ObservationIgnored var voiceOfferRevision: UInt64 = 0
    @ObservationIgnored var voiceOfferClock: @MainActor () -> Date = { Date() }
    /// The newest thing that Home offers, one at a time and only in memory.
    var homeOffer: VoiceOffer? {
        didSet { homeOfferIsSeen = false }
    }
    @ObservationIgnored var homeOfferIsSeen = false
    @ObservationIgnored var homeOfferMadeAt: Date?
    @ObservationIgnored var voiceOfferCountVoices: (@Sendable ([Float]) async -> SpeakerVoiceCounts?)?
    @ObservationIgnored var voiceOfferFreeSpaceBytes: (@Sendable () -> Int64?)?
    /// What Voice Lock finds in a sound; tests have no model for that.
    @ObservationIgnored var personInSound: (@Sendable ([Float]) async -> SpeakerConditioning?)?

    /// Whether to read uncommon names and code identifiers from the currently
    /// focused text field at dictation start to bias that single take in RAM.
    ///
    /// **Disabled by default.** Like `learnFromEdits`, requires explicit opt-in;
    /// extracted terms are never persisted and are cleared when the take ends.
    public var useFieldContext: Bool {
        didSet {
            guard oldValue != useFieldContext else { return }
            defaults.set(useFieldContext, forKey: Self.useFieldContextKey)
            if !useFieldContext { clearFieldContext() }
        }
    }
    nonisolated static let useFieldContextKey = "useFieldContext"

    /// Hidden switch for streaming long unbroken takes in overlapped valley
    /// pieces, from 30 s on and in English from 45 s on.
    /// Off by default; preserves today's exact behavior until opted in.
    public nonisolated static let streamLongTakesKey = "streamLongTakes"

    /// Hidden switch for `LostWords`: recovers stretches of >= 0.8 s where the
    /// owner most likely spoke and nothing was written, at most one extra reading
    /// per take. Off with `defaults write is.waiwai.dictation findsLostWords -bool NO`.
    public nonisolated static let findsLostWordsKey = "findsLostWords"

    var findsLostWords: Bool {
        defaults.object(forKey: Self.findsLostWordsKey) as? Bool ?? SettingsDefaults.findsLostWords
    }

    private func syncStreamLongTakes() {
        controller?.streamsUnbrokenTakes = streamsLongTakes
        controller?.streamsUnbrokenEnglishTakes = streamsLongTakes
        controller?.findsLostWords = findsLostWords
    }
    private var streamsLongTakes: Bool { defaults.bool(forKey: Self.streamLongTakesKey) }


    /// Last speed measurement. Only in memory, only numbers.
    public private(set) var lastSpeed: DictationSpeedReport?

    /// Start at login. An app without a Dock icon that doesn't
    /// started after reboot, indistinguishable from broken: key
    /// is silent, and there is no one to explain why.
    public var launchAtLogin: Bool {
        didSet {
            guard oldValue != launchAtLogin, !isReconcilingLaunchAtLogin else { return }
            applyLaunchAtLogin()
        }
    }
    @ObservationIgnored private var isReconcilingLaunchAtLogin = false
    @ObservationIgnored private var didCompleteInitialPermissionRefresh = false

    // Timers and subscriptions are marked `nonisolated(unsafe)` because they are removed
    // `deinit`, and it is for an isolated class - outside of isolation. They only touch them
    // from the main thread: the application lives entirely on it.
    @ObservationIgnored nonisolated(unsafe) private var permissionTimer: Timer?
    @ObservationIgnored nonisolated(unsafe) private var systemObservers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []

    public var isDictationReady: Bool {
        !terminationPending && sessionIsAvailable && accessibilityGranted && microphoneGranted && modelState.isReady
            && (isEngineReady || hasEngineBeenReady)
    }

    /// How often permissions are now polled. Zero - polling is not running.
    ///
    /// Outwardly visible on purpose: the promise “at rest the application does nothing”
    /// is checked with this particular number.
    public private(set) var permissionPollingInterval: TimeInterval = 0

    public var isPollingPermissions: Bool { permissionTimer != nil }

    /// Who can see the Mac now. What only a person looking at it needs rests
    /// while nobody can.
    private var audience = Audience() {
        didSet { if audience.isThere != oldValue.isThere { audienceChanged() } }
    }

    /// Warning about the selected key, if any.
    public var hotkeyWarning: String? {
        HotkeyAdvice.warning(
            for: hotkey,
            fnUsage: FnKeyUsage(rawValue: defaults.object(forKey: Keys.fnUsage) as? Int)
        )
    }

    /// macOS opens something of its own with this key (such as Emoji & Symbols
    /// on `🌐`). Keyboard settings can take the system action off the key.
    var macUsesHotkeyToo: Bool {
        guard let warning = hotkeyWarning else { return false }
        return warning != HotkeyAdvice.warning(for: hotkey, fnUsage: .doNothing)
    }

    public convenience init() {
        self.init(environment: .system())
    }

    public init(environment: AppEnvironment) {
        defaults = environment.defaults
        #if arch(arm64) && RAMBLE_THREE_MIC_TRIAL
        testMicrophones = environment.testMicrophones
        #endif
        diagnostics = DictationLogFile(
            directory: environment.paths.diagnosticEvents,
            enabled: environment.defaults.object(forKey: Keys.detailedLogging) as? Bool
                ?? SettingsDefaults.detailedLogging
        )
        focusedFieldReader = environment.focusedFieldReader
        editWatcher = EditLearningWatcher(reader: environment.focusedFieldReader)
        // No key = disabled: `bool(forKey:)` returns false. This
        // reads someone else's window and therefore requires an explicit opt-in.
        historyLimit = DictationHistoryStore.storedLimit(in: environment.defaults)
        if let data = environment.defaults.data(forKey: Self.screenRecordingOptionsKey),
           let stored = try? JSONDecoder().decode(ScreenRecordingOptions.self, from: data) {
            screenRecordingOptions = stored
        } else {
            screenRecordingOptions = ScreenRecordingOptions()
        }
        learnFromEdits = environment.defaults.bool(forKey: Self.learnFromEditsKey)
        writingHabits = environment.defaults.data(forKey: Self.writingHabitsKey)
            .flatMap { try? JSONDecoder().decode(WritingHabits.self, from: $0) } ?? WritingHabits()
        if let supportDir = try? environment.paths.support() {
            // Before anything is read that should be gone.
            let pendingStore = PendingDeletionStore(
                fileURL: supportDir.appending(path: PendingDeletionStore.fileName, directoryHint: .notDirectory)
            )
            pendingDeletionStore = pendingStore
            let problems = DeletionProblem.of(PendingDeletionRunner.finish(store: pendingStore))
            deletionProblems = problems
            let offerStore = VoiceOfferStateStore(
                fileURL: supportDir.appending(path: VoiceOfferStateStore.fileName, directoryHint: .notDirectory),
                defaults: environment.defaults
            )
            voiceOfferStateStore = offerStore
            let usualStore = UsualVoiceStore(
                fileURL: supportDir.appending(path: UsualVoiceStore.fileName, directoryHint: .notDirectory),
                defaults: environment.defaults
            )
            usualVoicesStore = usualStore
            // What should be gone is not used, even if it is still there.
            let isForgotten = problems[.forgetMyVoice] == .stuck
            voiceOfferState = isForgotten ? VoiceOfferState() : offerStore.load()
            usualVoices = isForgotten ? [:] : usualStore.load()
            let directionURL = supportDir.appending(
                path: ThreeMicSettings.directionPriorFileName,
                directoryHint: .notDirectory
            )
            let directionStore = OreThreeMicDirectionStore(fileURL: directionURL)
            if isForgotten || problems[.deleteAllHistory] == .stuck {
                directionStore.invalidateInMemory(blockReload: true)
            } else {
                directionStore.hardenIfPresent()
            }
            threeMicDirectionStore = directionStore
            let placeURL = supportDir.appending(
                path: ThreeMicSettings.whisperOwnerPlaceFileName,
                directoryHint: .notDirectory
            )
            let placeStore = OreWhisperOwnerPlaceStore(fileURL: placeURL)
            if isForgotten || problems[.deleteAllHistory] == .stuck {
                placeStore.invalidateInMemory(blockReload: true)
            } else {
                placeStore.hardenIfPresent()
            }
            whisperOwnerPlaceStore = placeStore
        } else {
            voiceOfferState = VoiceOfferState()
        }
        useFieldContext = environment.defaults.bool(forKey: Self.useFieldContextKey)
        launchAtLogin = SMAppService.mainApp.status == .enabled
        paths = environment.paths
        dictationPriority = Result { try DictationPriority(url: environment.paths.dictationPriorityLock()) }
        permissions = environment.permissions
        accessibilityManager = environment.accessibilityManager
        hotkeyMonitor = environment.hotkeyMonitor
        lastTakeShortcutMonitor = environment.lastTakeShortcutMonitor
        recordingShortcutMonitor = environment.recordingShortcutMonitor
        screenRecordingShortcutMonitor = environment.screenRecordingShortcutMonitor
        editSelectionShortcutMonitor = environment.editSelectionShortcutMonitor
        momentFlagShortcutMonitor = environment.momentFlagShortcutMonitor
        spacebarPauseInterceptor = environment.spacebarPauseInterceptor
        protectedInputDevice = environment.protectedInputDevice
        hardwareTriggers = HardwareTriggerController(defaults: environment.defaults)
        let storedAutoPause = environment.defaults.object(forKey: RoadmapKeys.autoPauseMedia) as? Bool
            ?? SettingsDefaults.autoPauseMedia
        autoPauseMedia = storedAutoPause
        mediaPlaybackController = MediaPlaybackController(
            driver: environment.mediaTransportDriver,
            isEnabled: storedAutoPause
        )
        early = EarlyAccess.atLaunch(in: environment.defaults, atRest: environment.atRest)
        quieterSound = environment.defaults.object(forKey: RoadmapKeys.quieterSound) as? Bool
            ?? SettingsDefaults.quieterSound
        checksWordsTwice = environment.defaults.object(forKey: RoadmapKeys.checksWordsTwice) as? Bool
            ?? SettingsDefaults.checksWordsTwice
        Self.switchOffLipsLeftOn(in: environment)
        let initialCameraSwitchOn = environment.lipReadingBuildEnabled
            && environment.defaults.bool(forKey: Self.lipReadingEnabledKey)
        readsMyLips = initialCameraSwitchOn
        knowsYourMouth = environment.defaults.bool(forKey: Self.knowsYourMouthKey)
        learnsYourLipsEnabled = LearnLipsPolicy.effectiveSwitchValue(
            cameraSwitchOn: initialCameraSwitchOn,
            userPreference: environment.defaults.object(forKey: Self.learnsYourLipsKey) as? Bool
        )
        microphoneLevelDriver = environment.microphoneLevelDriver
        let quieterSoundController = QuieterSoundController(
            driver: environment.soundVolumeDriver,
            note: try? environment.paths.volumeNote()
        )
        quieterSoundController.appLaunched()
        self.quieterSoundController = quieterSoundController
        translateTargetLanguage = environment.defaults.string(forKey: RoadmapKeys.translateTargetLanguage)
            ?? SettingsDefaults.translateTargetLanguage
        sendItPolicy = SendItTargetPolicy.saved(in: environment.defaults)
        whisperNotePolicy = WhisperNotePolicy.saved(in: environment.defaults)
        if environment.defaults.object(forKey: RoadmapKeys.momentFlagShortcut) == nil {
            momentFlagShortcut = SettingsDefaults.momentFlagShortcut
        } else {
            momentFlagShortcut = environment.defaults.string(forKey: RoadmapKeys.momentFlagShortcut)
                .flatMap(KeyCombination.init(rawValue:))
        }
        intelligence = environment.intelligence
        inserter = environment.inserter
        targetApplicationSnapshot = environment.targetApplicationSnapshot
        clipboardRestoreReporter = environment.clipboardRestoreReporter
        overlay = environment.overlay
        makeSounds = environment.makeSounds
        makeCapture = environment.makeCapture
        inputDevice = environment.inputDevice
        activeInputDeviceUID = environment.activeInputDeviceUID
        transcribe = environment.transcribe
        recoveryInsertionDeadline = environment.recoveryInsertionDeadline
        engineWarmupRetryDelayOverride = environment.engineWarmupRetryDelay
        idleUnloadDelayOverride = environment.idleUnloadDelayOverride
        recordingRecoveryCompatibilityGrace = environment.recordingRecoveryCompatibilityGrace
        recordingRecoveryMaintenanceRetryDelay = environment.recordingRecoveryMaintenanceRetryDelay
        recordingRecoveryIdleScanInterval = environment.recordingRecoveryIdleScanInterval
        permissionPollInterval = environment.permissionPollInterval
        modelDownloader = environment.modelDownloader
        requestMicrophoneAccess = environment.requestMicrophoneAccess
        openMicrophoneSettingsPane = environment.openMicrophoneSettings
        activateApplication = environment.activateApplication
        workspaceNotifications = environment.workspaceNotifications
        notifications = environment.notifications
        transcriber = environment.localTranscriber
        importRecognizer = environment.importRecognizer
        // Test environments substitute a ready-made ASR closure and do not need
        // in Core ML warmup. Production always sends a shared transcriber.
        isEngineReady = environment.localTranscriber == nil
        replacementsStore = ReplacementsStore(
            defaults: environment.defaults,
            key: Keys.replacements
        )
        snippetsStore = SnippetsStore(
            defaults: environment.defaults,
            key: Keys.snippets
        )
        cleanupLegacyAgentStaging = environment.cleanupLegacyAgentStaging
        makeMeetingCapture = environment.makeMeetingCapture
        makeScreenMeetingCapture = environment.makeScreenMeetingCapture
        makeScreenRecordingCapture = environment.makeScreenRecordingCapture
        readScreenCapturePermissionState = environment.readScreenCapturePermissionState
        listScreenDisplays = environment.listScreenDisplays
        trashItem = environment.trashItem
        typingProtection = environment.typingProtection
        typingProtectionPollInterval = environment.typingProtectionPollInterval
        copyText = environment.copyText
        waitingTapLimit = environment.waitingTapLimit
        copiedDismissDelay = environment.copiedDismissDelay
        copiedHoverResumeDelay = environment.copiedHoverResumeDelay
        keyboardLanguages = environment.keyboardLanguages
        keyboardNotifications = environment.keyboardNotifications
        lipReadingBuildEnabled = environment.lipReadingBuildEnabled
        makeLipCamera = environment.makeLipCamera
        makeLipJoiner = environment.makeLipJoiner
        makeLipVoiceMatcher = environment.makeLipVoiceMatcher
        makeLipLearner = environment.makeLipLearner
        lipLearningSyncScorer = environment.lipLearningSyncScorer
        lipLearningDateProvider = environment.lipLearningDateProvider
        lipReadingClock = environment.lipReadingClock
        lipReadingDeadline = environment.lipReadingDeadline
        lipReadingLanguageDetector = environment.lipReadingLanguageDetector
        announcer = environment.announcer
        openSystemAudioSettingsPane = environment.openSystemAudioSettings
        requestCamera = environment.requestCamera
        playSystemAudioProbe = environment.playSystemAudioProbe
        lessonSurroundings = environment.lessons

        hotkey = DictationHotkey(rawValue: environment.defaults.string(forKey: Keys.hotkey) ?? "")
            ?? SettingsDefaults.hotkey
        soundsEnabled = environment.defaults.object(forKey: Keys.sounds) as? Bool ?? SettingsDefaults.soundsEnabled
        // ⌃⌘V unless changed or cleared. Stored under the name it had as the
        // copy shortcut, so a chord someone already chose stays theirs.
        if environment.defaults.object(forKey: Keys.lastTakeShortcut) == nil {
            lastTakeShortcut = SettingsDefaults.lastTakeShortcut
        } else {
            lastTakeShortcut = (environment.defaults.string(forKey: Keys.lastTakeShortcut))
                .flatMap(KeyCombination.init(rawValue:))
        }
        if environment.defaults.object(forKey: Keys.recordingShortcut) == nil {
            recordingShortcut = SettingsDefaults.recordingShortcut
        } else {
            recordingShortcut = (environment.defaults.string(forKey: Keys.recordingShortcut))
                .flatMap(KeyCombination.init(rawValue:))
        }
        if environment.defaults.object(forKey: Keys.screenRecordingShortcut) == nil {
            screenRecordingShortcut = SettingsDefaults.screenRecordingShortcut
        } else {
            screenRecordingShortcut = (environment.defaults.string(forKey: Keys.screenRecordingShortcut))
                .flatMap(KeyCombination.init(rawValue:))
        }
        if environment.defaults.object(forKey: Keys.editSelectionShortcut) == nil {
            editSelectionShortcut = SettingsDefaults.editSelectionShortcut
        } else {
            editSelectionShortcut = (environment.defaults.string(forKey: Keys.editSelectionShortcut))
                .flatMap(KeyCombination.init(rawValue:))
        }
        appendsTrailingSpace = environment.defaults.object(forKey: Keys.trailingSpace) as? Bool
            ?? SettingsDefaults.appendsTrailingSpace
        inputDeviceUID = (environment.defaults.string(forKey: Keys.inputDevice))
            .flatMap { $0.isEmpty ? nil : $0 }
        presence = AppPresence(
            rawValue: environment.defaults.string(forKey: Keys.presence) ?? ""
        ) ?? SettingsDefaults.presence
        detailedLogging = environment.defaults.object(forKey: Keys.detailedLogging) as? Bool
            ?? SettingsDefaults.detailedLogging
        handsFreeEnd = .init(
            enabled: environment.defaults.object(forKey: Keys.stopsOnSilence) as? Bool
                ?? SettingsDefaults.stopsOnSilence,
            seconds: environment.defaults.integer(forKey: Keys.handsFreeSilenceSeconds)
        )
        overlayPlacement = DictationOverlayPlacement(
            rawValue: environment.defaults.string(forKey: Keys.overlayPlacement) ?? ""
        ) ?? SettingsDefaults.overlayPlacement
        overlaySize = DictationOverlaySize(
            rawValue: environment.defaults.string(forKey: Keys.overlaySize) ?? ""
        ) ?? SettingsDefaults.overlaySize
        showsLivePreview = environment.defaults.object(forKey: Keys.showsLivePreview) as? Bool
            ?? SettingsDefaults.showsLivePreview
        coverHistoryText = environment.defaults.object(forKey: Keys.coverHistoryText) as? Bool
            ?? SettingsDefaults.coverHistoryText
        historyRetention = HistoryRetention(
            rawValue: environment.defaults.string(forKey: Keys.historyRetention) ?? ""
        ) ?? SettingsDefaults.historyRetention
        detectCalls = environment.defaults.object(forKey: Keys.detectCalls) as? Bool
            ?? SettingsDefaults.detectCalls
        spotlightIndexingEnabled = environment.defaults.object(forKey: Keys.spotlightIndexingEnabled) as? Bool
            ?? SettingsDefaults.spotlightIndexingEnabled
        voiceLockEnabled = environment.defaults.object(forKey: Keys.voiceLockEnabled) as? Bool
            ?? SettingsDefaults.voiceLockEnabled
        usesPersonalModel = environment.defaults.object(forKey: Keys.usesPersonalModel) as? Bool
            ?? SettingsDefaults.usesPersonalModel
        voiceLessonsAllowed = environment.defaults.bool(forKey: Keys.voiceLessonsAllowed)
            && environment.defaults.bool(forKey: Keys.usesPersonalModel)
        let loaded = replacementsStore.load()
        replacements = loaded.replacements
        dictionaryProblem = loaded.problem
        let loadedSnippets = snippetsStore.load()
        snippets = loadedSnippets.snippets
        snippetsProblem = loadedSnippets.problem

        (overlay as? any OverlayPlacementConfiguring)?.placement = overlayPlacement
        (overlay as? any OverlaySizeConfiguring)?.size = overlaySize

        EngineNotes.isDetailed = detailedLogging
        diagnostics.record(.appLaunched)
        setUp()
        self.threeMicProvider = environment.threeMicProvider
        if let threeMicProvider = environment.threeMicProvider {
            threeMicProvider.setDirectionStore(threeMicDirectionStore)
            threeMicProvider.setVoiceLockMarksProvider { [weak self] samples16k, deviceUID in
                await self?.voiceLockMarksForThreeMic(samples16k: samples16k, deviceUID: deviceUID)
            }
            listenForWhispers()
            tellMicrophonesOfTheVoice()
        }
        // Observers do not run in an initializer; the loaded dictionary still
        // has to reach the recognizers.
        publishVocabulary()
        publishLanguages()
        reconcileCallDetector()

        // We inform you after the build: before it there would have been nowhere to show the message.
        if let problem = loaded.problem {
            notify(DictationNotice(kind: .warning, topic: .dictionary, message: problem.message))
        }
    }

    deinit {
        // The timer left in the run loop continues to wake up the process and
        // after the death of the owner: a weak link inside saves from falling, but
        // not from waking up.
        permissionTimer?.invalidate()
        gpuKeepAwakeTask?.cancel()
        engineWarmupTask?.cancel()
        engineWarmupRetryTask?.cancel()
        idleUnloadTask?.cancel()
        recordingRecoveryMaintenanceTask?.cancel()
        soundPackingTask?.cancel()
        engineReadinessTask?.cancel()
        cleanerOwnerTask?.cancel()
        voiceOfferTask?.cancel()
        recoveryCheckpointTask?.cancel()
        copiedDismissal?.cancel()
        cancelLipCameraOnDeinit()
        for observer in systemObservers {
            observer.center.removeObserver(observer.token)
        }
    }

    // MARK: - Assembly

    private func setUp() {
        let sounds = makeSounds { [weak self] in self?.soundsEnabled ?? true }

        do {
            // The microphone setting, as the start lane reads it at every
            // key-down: the stored UID, which `inputDeviceUID` writes as it
            // changes, resolved to the device connected under it right now.
            // `nonisolated(unsafe)` because UserDefaults is documented as
            // thread-safe but the SDK does not mark it Sendable.
            nonisolated(unsafe) let defaults = self.defaults
            let inputDevice = self.inputDevice
            let protectedInputDevice = self.protectedInputDevice
            let capture = makeCapture(
                try paths.takes(),
                { [weak self] session, error in
                    // The audio stream is no longer usable in the middle of a speech. Wait
                    // stopping is not possible: the person speaks into emptiness, and the reason
                    // must be shown exactly.
                    Task { @MainActor in
                        let (topic, message) = Self.whyTheMicrophoneStopped(error)
                        // The microphone itself went away or stopped delivering
                        // audio, or the Mac was too busy to take all of it in:
                        // what was recorded until then is kept for Retry.
                        if [.deviceDisconnected, .noAudioArriving, .soundLost].contains(error) {
                            self?.diagnostics.record(error == .soundLost ? .audioCaptureFailed : .audioConfigurationChanged)
                            self?.controller?.preserveActiveRecording(session: session, reason: message, topic: topic)
                            return
                        }
                        self?.diagnostics.record(.audioCaptureFailed, errorCode: (error as NSError).code)
                        self?.controller?.interrupt(session: session, reason: message, topic: topic)
                    }
                },
                { [weak self] samples in
                    // The peak is sufficient for the waveform; RMS would hide short
                    // consonant transients that make the live signal feel responsive.
                    let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
                    // Keep one pending meter update. The loudest frame must reach
                    // the silence timer even if speech resumed while the UI was busy.
                    guard self?.levelGate.offer(peak) == true else { return }
                    Task { @MainActor in
                        guard let self, let peak = self.levelGate.drain() else { return }
                        self.registerInputLevel(peak)
                    }
                },
                { [weak self] session in
                    // Disk spill never gates the microphone. If it remained
                    // unavailable until the bounded PCM buffer became full,
                    // finish the complete retained take normally instead of
                    // dropping history or continuing into unrecoverable audio.
                    Task { @MainActor in
                        self?.controller?.stopEarly(session: session, saying: Self.stoppedEarly(Self.soundNotSaved))
                    }
                },
                {
                    // Asked right before the microphone opens, off the main thread.
                    let explicitUID = defaults.string(forKey: Keys.inputDevice)
                        .flatMap { $0.isEmpty ? nil : $0 }
                    if let explicit = explicitUID.flatMap(inputDevice) {
                        return explicit
                    }
                    return protectedInputDevice(AudioRoutingPolicy(
                        protectBluetoothA2DP: !RetiredSwitch.protectBluetoothA2DP.isOff(in: defaults),
                        preferExternalMicOverBuiltIn: true,
                        pinnedInputDeviceID: explicitUID
                    ))
                }
            )
            let settings = UncheckedBox(defaults)
            let recordingRecovery = RecordingRecoveryStore(
                directory: try paths.audioRecovery(),
                // Whoever keeps their dictations keeps the unfinished ones
                // too. Without History they stay for a few days.
                mayForget: {
                    settings.value.string(forKey: Keys.historyRetention) == HistoryRetention.never.rawValue
                },
                compatibilityGrace: recordingRecoveryCompatibilityGrace,
                maintenanceRetryDelay: recordingRecoveryMaintenanceRetryDelay,
                idleScanInterval: recordingRecoveryIdleScanInterval
            )
            self.recordingRecovery = recordingRecovery

            let manifest = try ModelManifest.bundled()
            currentModelID = manifest.modelID
            currentModelName = manifest.displayName
            availableUpgradeName = manifest.displayName
            let layout = try ModelInstallLayout(manifest: manifest, root: try paths.models())
            let store = ModelStore(manifest: manifest, layout: layout, downloader: modelDownloader)
            self.store = store
            primaryEngineDirectory = layout.engineDirectory
            let models = try paths.models()
            // Protect unfinished versions too, before the first asynchronous model scan.
            LocalFile.hardenPrivateTree(at: models.appending(path: "Personal", directoryHint: .isDirectory))
            personalModelFolder = PersonalModelFolder(models: models, standard: manifest)
            shippedModelFile = manifest.files.first
            if let equivalentManifest = try ModelManifest.bundledEquivalentCurrent() {
                let equivalentLayout = try ModelInstallLayout(manifest: equivalentManifest, root: try paths.models())
                equivalentCurrentStore = ModelStore(
                    manifest: equivalentManifest,
                    layout: equivalentLayout,
                    downloader: modelDownloader
                )
                equivalentCurrentEngineDirectory = equivalentLayout.engineDirectory
            }
            mainModelBytes = manifest.totalByteCount
            mainModelFileCount = manifest.files.count
            modelHasMirror = manifest.mirror != nil
            if let previousManifest = try ModelManifest.bundledPrevious() {
                previousModelName = previousManifest.displayName
                let previousLayout = try ModelInstallLayout(manifest: previousManifest, root: try paths.models())
                previousStore = ModelStore(manifest: previousManifest, layout: previousLayout, downloader: modelDownloader)
                previousEngineDirectory = previousLayout.engineDirectory
            }
            let hebrewManifest = try ModelManifest.bundledHebrew()
            let hebrewLayout = try ModelInstallLayout(manifest: hebrewManifest, root: try paths.models())
            hebrewStore = ModelStore(manifest: hebrewManifest, layout: hebrewLayout, downloader: modelDownloader)
            hebrewEngineDirectory = hebrewLayout.engineDirectory
            hebrewModelMegabytes = Int(hebrewManifest.totalByteCount / 1_000_000)
            connectSecondEars()
            let modelsDirectory = try paths.models()
            ManualModelFolders.excludeExistingFromBackup(inModels: modelsDirectory)
            openSecondEars(modelsRoot: modelsDirectory)
            connectVoicePack(modelsRoot: modelsDirectory, downloader: modelDownloader)

            if let diarizationManifest = try? ModelManifest.bundledDiarization(),
               let diarizationLayout = try? ModelInstallLayout(manifest: diarizationManifest, root: try paths.models()) {
                diarizationStore = ModelStore(manifest: diarizationManifest, layout: diarizationLayout, downloader: modelDownloader)
                diarizationModelDirectory = diarizationLayout.engineDirectory
                diarizationModelBytes = diarizationManifest.totalByteCount
                diarizationModelFileCount = diarizationManifest.files.count
                diarizationModelMegabytes = max(1, Int((diarizationManifest.totalByteCount + 500_000) / 1_000_000))
            }
            let vpStore = VoiceprintStore(
                fileURL: try paths.support().appending(path: "voiceprints.json", directoryHint: .notDirectory)
            )
            voiceprintStore = vpStore
            voiceprints = vpStore.load()
            let vlStore = VoiceLockProfileStore(
                fileURL: try paths.support().appending(path: "voice-lock-profile.json", directoryHint: .notDirectory)
            )
            voiceLockStore = vlStore
            if deletionProblems[.forgetMyVoice] != .stuck {
                voiceLockProfiles = vlStore.loadAll()
                voiceLockProfile = vlStore.load()
                hasUnreadableVoiceProfile = voiceLockProfiles.isEmpty && FileManager.default.fileExists(atPath: vlStore.fileURL.path)
            }
            // Names only: with the cleaner off no folder is looked at for it.
            let cleanerOwnerURL = vlStore.fileURL.deletingLastPathComponent()
                .appending(path: "voice-cleaner-owner.json", directoryHint: .notDirectory)
            LocalFile.hardenPrivateFile(at: cleanerOwnerURL)
            voiceCleanerOwnerStore = VoiceCleanerOwnerStore(fileURL: cleanerOwnerURL)
            cleanerModelsFolder = layout.root
            // Enforce owner-only rights and backup exclusion on any existing LipSums files without creating the folder,
            // expire unused camera_offsets.orso after 90 days, and expose Forget / Delete all if any file remains.
            if let lipSumsDir = try? paths.lipSums() {
                LocalFile.hardenPrivateDirectoryContents(at: lipSumsDir)
                _ = OreCameraOffsetTracker.pruneIfExpired(in: lipSumsDir, now: lipLearningDateProvider())
            }
            // The lines of a lesson that Ramble was quit in the middle of.
            if let lips = personalLips, lips.isThere {
                LipLessonDesk.sweep(lips.root)
                LocalFile.hardenPrivateTree(at: lips.root)
            }
            refreshLipLearningSummaryFromDiskIfNeeded()

            publishRemainingDownload(main: modelState, speaker: diarizationModelState)

            let historyStore = DictationHistoryStore(
                directory: try paths.support()
                    .appending(path: "History", directoryHint: .isDirectory)
            )
            self.historyStore = historyStore
            let found = historyStore.loadAtLaunch()
            history = found.entries
            applyHistoryRetention()
            // It is mended now, so the next start would not say it again. Until somebody has read
            // it, this does.
            if found.wasDamaged, historyRetention != .never { defaults.set(true, forKey: Self.historyWasDamagedKey) }
            if historyRetention != .never, defaults.bool(forKey: Self.historyWasDamagedKey) {
                notify(DictationNotice(
                    kind: .warning,
                    topic: .historyWasDamaged,
                    message: L10n.mac("The file with your dictations was damaged. Ramble brought back what it could. Dictations without words can be recognized again.")
                ))
            }

            let crashStore = CrashRecoveryDraftStore(
                indexURL: try paths.support()
                    .appending(path: "crash-recovery-drafts.json", directoryHint: .notDirectory)
            )
            crashRecoveryDraftStore = crashStore
            if historyRetention != .never {
                do { try crashStore.removeAbandonedWrites() } catch { historyRemovalFailed = true }
            }
            reloadPendingRecoveryDrafts()

            let statsStore = RambleStatsStore(
                fileURL: try paths.support()
                    .appending(path: "ramble-stats.json", directoryHint: .notDirectory)
            )
            rambleStatsStore = statsStore
            rambleStats = statsStore.load()
            loadWhispersAndLips(from: try paths.support())

            devices = startDevices(
                fileURL: try paths.support().appending(path: "devices.json", directoryHint: .notDirectory)
            )

            if let lessonSurroundings {
                try? startLessons(in: lessonSurroundings, models: try paths.models(), downloader: modelDownloader)
                if deletionProblems[.forgetMyVoice] == .stuck { lessons?.forgetRecord() }
            }
            syncEverydayLips()?.look()
            // An older version may have left a lesson record in defaults. Even
            // a Mac without a working teacher must protect it on this launch.
            if lessons == nil, deletionProblems[.forgetMyVoice] == nil, deletionProblems[.deletePersonalModel] == nil {
                _ = LessonCenter.records(beside: models, in: defaults).load()
            }

            momentFlagsFileURL = try paths.support()
                .appending(path: "moment-flags.json", directoryHint: .notDirectory)
            loadMomentFlags()
            DeletionScope.allCases.forEach(tellOfDeletion)

            let meetingStore = MeetingStore(root: try paths.recordings(), trasher: trashItem)
            self.meetingStore = meetingStore
            // Whatever a crash left is repaired and listed before anything
            // else is shown, and disclosed once — a recording that reappears
            // without a word would read as one the person never made.
            let recovered = meetingStore.recoverIncomplete()
            reloadRecordings()
            screenRecordingHint = ScreenRecordingHint(
                saved: defaults.string(forKey: Keys.screenRecordingHint),
                hasScreenOptions: defaults.data(forKey: Self.screenRecordingOptionsKey) != nil,
                recordings: recordings
            )
            startImporter(store: meetingStore)
            takeUpInterruptedRecordings(in: meetingStore)
            refreshSystemAudioPermission()
            if !recovered.isEmpty {
                notify(DictationNotice(
                    kind: .info,
                    topic: .foundAtStart,
                    message: recovered.count == 1
                        ? L10n.tr("A recording was recovered after an interruption.")
                        : L10n.tr("%@ recordings were recovered after an interruption.", String(describing: recovered.count))
                ))
            }

            currentEngineDirectory = layout.engineDirectory
            let activeModel = ActiveModelDirectory(layout.engineDirectory)
            self.activeModel = activeModel
            let engineDirectory: @Sendable () -> URL = { activeModel.current }
            let transcribeSamples: (@Sendable ([Float]) async throws -> ASRResult)?
            let hasSpeechAfter: (@Sendable (Int, [Float]) async throws -> Bool?)?
            let scoreSpan: AcousticSpanScorer?

            let quietTake = QuietTake()
            if let transcriber {
                transcribeSamples = { [weak self, takeVoice] samples in
                    // Voice Lock knows the voice as the microphone hears it.
                    let speakerCond: SpeakerConditioning?
                    if transcriber.hasSpeakerConditioning, let self {
                        speakerCond = await self.prepareSpeakerConditioningForCurrentTake(samples: samples)
                    } else {
                        speakerCond = nil
                    }
                    takeVoice.keep(speakerCond, for: samples)
                    // This boundary timer deliberately surrounds the actor
                    // call. After subtracting engine work it still contains
                    // both actor admission and the return to this caller; it is
                    // useful as a total, but it cannot identify which side
                    // waited. DictationController records the two outer return
                    // hops separately before we choose a scheduling fix.
                    let handedOver = ContinuousClock.now
                    let result = try await transcriber.transcribeTimed(
                        samples: quietTake.raised(samples),
                        speakerConditioning: speakerCond,
                        marks: true,
                        shouldYield: { false }
                    )
                    let waited = handedOver.duration(to: .now)
                    return ASRResult(
                        text: result.text,
                        words: result.words,
                        audioDuration: result.audioDuration,
                        processingDuration: result.processingDuration,
                        engineDispatchDuration: result.engineDispatchDuration,
                        queueingDuration: max(
                            0,
                            Double(waited.components.seconds)
                                + Double(waited.components.attoseconds) / 1e18
                                - result.processingDuration
                                - result.engineDispatchDuration
                        ),
                        decodingDuration: result.decodingDuration,
                        melDuration: result.melDuration,
                        encodeDuration: result.encodeDuration,
                        decodeDuration: result.decodeDuration,
                        usedSpeakerConditioning: result.usedSpeakerConditioning,
                        strangerAlone: await self?.strangerAlone(in: result, samples: samples, voice: speakerCond) ?? false,
                        engineRun: result.engineRun
                    )
                }
                hasSpeechAfter = { cutSample, samples in
                    try await transcriber.hasSpeechAfter(cutSample: cutSample, in: samples)
                }
                scoreSpan = { text, startMs, endMs in
                    transcriber.scoreSpanSynchronously(text, startMs: startMs, endMs: endMs)
                }
            } else {
                transcribeSamples = nil
                hasSpeechAfter = nil
                scoreSpan = nil
            }
            let baseTranscribeFile = transcribe(engineDirectory)
            let transcribeFile: @Sendable (URL) async throws -> ASRResult
            if let transcriber {
                transcribeFile = { [weak self] url in
                    if transcriber.hasSpeakerConditioning,
                       let self,
                       let samples = try? await AudioFileReader().samplesOnDiskQueue(from: url),
                       let speakerCond = await self.prepareSpeakerConditioningForCurrentTake(samples: samples) {
                        let readyAt = ContinuousClock.now
                        try await transcriber.prepare(modelDirectory: engineDirectory())
                        let prepared = readyAt.duration(to: .now)
                        let result = try await transcriber.transcribe(
                            dictationURL: url,
                            speakerConditioning: speakerCond
                        )
                        return ASRResult(
                            text: result.text,
                            words: result.words,
                            audioDuration: result.audioDuration,
                            processingDuration: result.processingDuration,
                            engineDispatchDuration: result.engineDispatchDuration,
                            queueingDuration: result.queueingDuration
                                + Double(prepared.components.seconds)
                                + Double(prepared.components.attoseconds) / 1e18,
                            decodingDuration: result.decodingDuration,
                            melDuration: result.melDuration,
                            encodeDuration: result.encodeDuration,
                            decodeDuration: result.decodeDuration,
                            usedSpeakerConditioning: result.usedSpeakerConditioning,
                            strangerAlone: await self.strangerAlone(in: result, samples: samples, voice: speakerCond)
                        )
                    }
                    return try await baseTranscribeFile(url)
                }
            } else {
                transcribeFile = baseTranscribeFile
            }
            let controller = DictationController(
                capture: capture,
                transcribe: transcribeFile,
                transcribeSamples: transcribeSamples,
                readSamples: { try await AudioFileReader().samplesOnDiskQueue(from: $0) },
                inserter: inserter,
                targetApplicationSnapshot: targetApplicationSnapshot,
                overlay: overlay,
                sounds: sounds,
                recordingRecovery: recordingRecovery,
                pipeline: { [weak self] target in
                    self?.makePipeline(for: target) ?? TextPipeline()
                },
                prepareForTranscription: makePrepareForTranscription(
                    engineDirectory: engineDirectory
                ),
                insertionDeadline: TextInserter.insertionDeadline,
                hasSpeechAfter: hasSpeechAfter,
                scoreSpan: scoreSpan
            )
            controller.onLivePreviewChange = { [weak self] text in
                guard let self else { return }
                if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.recordRecoveryCheckpoint(partialTranscript: text)
                }
            }
            controller.liveWordsSource = { [weak self] in
                self?.liveWordsSource(heardBy: quietTake)
            }
            controller.onLiveWordsChange = { [weak self] text in
                guard let self else { return }
                let isPointed = (self.overlay as? any TakeShowing)?.shownTake.isPointedAt == true
                let preview = (self.showsLivePreview || isPointed) && self.livePreviewCover == nil ? text : nil
                (self.overlay as? any LivePreviewPresenting)?.setLivePreview(preview)
            }
            controller.onTakeReachesRecognizer = { quietTake.begin() }
            if let transcriber {
                controller.onLiveAudioSamples = { samples in
                    transcriber.feedLiveAudioImmediately(samples)
                }
            }
            controller.soundFollower = { [weak self] in self?.voiceAhead() }
            controller.whisperNotes = whisperNotes()
            controller.onMicrophoneAwake = { [weak self] in
                self?.microphoneHears = true
                self?.turnSoundDown()
            }
            controller.onMicrophoneStopped = { [weak self] in
                self?.microphoneHears = false
                self?.resetSilenceTimer()
                self?.quieterSoundController.dictationEnded()
            }
            controller.secondEar = { [weak self] in self?.secondEarSource() }
            controller.knowsVoice = { [weak self] in self?.isVoiceLockActive ?? true }
            controller.isForRamble = { [weak self] in self?.whatWasAsked(in: $0, of: $1) }
            beginWithTheLastLanguage(controller)
            controller.onLips = { [weak self] inTime in
                self?.lipsWereLate = !inTime
            }
            controller.onLipsReport = { [weak self] report in
                engineLog.notice("\(report.line, privacy: .public)")
                self?.lastLips = report
                self?.diagnostics.record(report)
            }
            controller.onSecondEar = { engineLog.notice("\(AppState.secondEarLine($0), privacy: .public)") }
            controller.inputLevel = { [weak self] in await AppState.inputLevel(of: self?.preferredInputDeviceID) }
            controller.ownLoudness = { [weak self] in self?.ownLoudness(on: $0, level: $1) }
            controller.onOthersOnly = { audio in
                engineLog.notice("voice lock others only audio=\(String(format: "%.2f", audio.appSeconds), privacy: .public)s")
            }
            controller.hasWhisperedVoiceMark = { [weak self] in
                guard let self else { return false }
                return self.voiceLockEnabled && self.hasWhisperedVoiceMark
            }
            controller.whisperVoice = { [weak self] samples in
                guard let self else { return nil }
                let active = await MainActor.run { self.voiceLockEnabled && self.hasWhisperedVoiceMark }
                guard active else { return nil }
                return await self.voice(in: samples)
            }
            if let transcriber {
                controller.transcribeOrdinarySamples = { [weak self] samples in
                    guard transcriber.hasSpeakerConditioning,
                          let self,
                          let speakerCond = await self.prepareSpokenSpeakerConditioningForCurrentTake(samples: samples) else {
                        return ASRResult(
                            text: "",
                            words: [],
                            audioDuration: Double(samples.count) / 16_000,
                            processingDuration: 0,
                            usedSpeakerConditioning: false
                        )
                    }
                    return try await transcriber.transcribeTimed(
                        samples: quietTake.raised(samples),
                        speakerConditioning: speakerCond,
                        marks: true,
                        shouldYield: { false }
                    )
                }
            }
            if let transcriber {
                controller.readWithoutVoiceLock = { [weak self] samples, besidePeople in
                    let own = try? await transcriber.transcribeTimed(
                        samples: quietTake.raised(samples), speakerConditioning: nil, marks: true, shouldYield: { false }
                    )
                    guard !Task.isCancelled else { return nil }
                    guard let own, EmptyTakeFallback.hasSpokenContent(own.text) else {
                        return besidePeople ? nil : await self?.readAloneWithHelper(samples)
                    }
                    return await LoudEmptyTake.whisper(
                        own.text, besidePeople: besidePeople, seconds: Double(samples.count) / 16_000,
                        isEnglish: SecondEars.isEnglish
                    ) {
                        await self?.readAloneWithHelper(samples, in: [$0], for: AppState.whisperHelperPatience)
                    }
                }
            }
            controller.lipReading = { [weak self] in self?.lipReadingSource() }
            controller.isReadFromTheScreen = { [weak self] in self?.isReadingLines == true && self?.isPractice($0) == true }
            controller.readsLipsWithoutASound = { true }
            // Looked for with every question: while this is set up the microphones aren't there yet.
            controller.signsOfOneMicrophone = { [weak self] samples in
                guard let microphones = await self?.threeMicProvider else { return nil }
                return await Task.detached(priority: .userInitiated) { microphones.signs(ofOneMicrophone: samples) }.value
            }
            controller.certainEnglish = { [weak self] samples in
                guard let certain = await self?.secondEars.sureEnglish else { return nil }
                return await certain(samples)
            }
            controller.encoderHints = { [weak self] in self?.eyesTakeSource() }
            controller.voiceCleaner = { [weak self] in self?.voiceCleanerSource() }
            controller.otherVoiceWaits = { [weak self] in self?.otherVoiceWaits == true }
            controller.draftHoldSource = { [weak self] microphone, inputLevel in
                self?.draftHoldSource(microphone: microphone, inputLevel: inputLevel)
            }
            controller.whisperOwner = { [weak self] microphone in
                self?.whisperOwnerSource(microphone: microphone)
            }
            controller.isEnglish = SecondEars.isEnglish
            controller.onVoiceCleaner = { engineLog.notice("\(AppState.voiceCleanerLine($0), privacy: .public)") }
            controller.streamsUnbrokenTakes = streamsLongTakes
            controller.streamsUnbrokenEnglishTakes = streamsLongTakes
            controller.findsLostWords = findsLostWords
            controller.voiceMarksForLostWords = { [weak self] samples in
                guard let self else { return nil }
                let active = await MainActor.run { self.findsLostWords && self.voiceLockEnabled }
                guard active else { return nil }
                return await self.voice(in: samples)
            }
            syncLipLearningRuntime()
            controller.onStateChange = { [weak self] state in
                // Capture is already launched. Nothing on its way to the
                // device depends on how long the game takes to close.
                if state == .preparing {
                    self?.cancelVoiceOfferCheck()
                    self?.interruptLipLearningForKeyDown()
                    self?.gameRunner?.interrupt()
                    if self?.pendingGamePress != nil { self?.pendingGamePress = nil }
                }
                // A take said while the one before it was written: the
                // recognizer may have heard its first pieces already.
                let followed = self?.controller?.followedAnotherTake == true
                if state == .preparing {
                    if !followed {
                        quietTake.begin()
                        self?.transcriber?.resetLiveAudioImmediately()
                    }
                    self?.prepareSecondEars()
                    self?.mediaPlaybackController.handleDictationStarted()
                }
                self?.currentDictationSession = state == .idle ? nil : self?.controller?.currentSessionID
                self?.dictationState = state
                self?.showSwitchMarks()
                self?.goWhereItWasAsked()
                self?.followAnswer()
                // A take that ended without saying anything leaves nothing
                // for the next one to say.
                if state == .preparing {
                    // A hold can interrupt a block that still needs an answer.
                    if let self, let waiting = self.waitingWords {
                        self.unseenWaitingWords.keep(
                            (waiting, self.recoveredFile, self.restoredTake ?? self.takeSaveNotice), interrupted: !followed
                        )
                    }
                    self?.waitingWords = nil
                    self?.homeOfferEndsWithTheNextTake()
                    if let requestID = self?.activeListenRequestID,
                       self?.activeListenSession != self?.controller?.currentSessionID {
                        self?.activeListenRequestID = nil
                        self?.activeListenSession = nil
                        self?.postListenOutcome(.endedWithoutEntry, for: requestID)
                    }
                    self?.isRunningTakeDeleted = self?.controller?.isRunningTakeDeleted == true
                    self?.takeSaveNotice = self?.controller?.currentSessionID.map { TakeSaveNotice(session: $0) }
                    self?.lockCouldNotCompareTake = false
                    self?.takePaging = TakePaging(diskReadBytes: ProcessDiskReads.bytesRead())
                }
                if state == .idle {
                    self?.transcriber?.resetLiveAudioImmediately()
                    self?.reloadEyesIfIdle()
                    self?.showUnseenWaitingWords()
                    self?.isEditingSelection = false
                    if let self, self.ramblePauseState.isActive {
                        self.finishRambleSessionTracking(sessionID: self.ramblePauseState.sessionID)
                    }
                    self?.stopRecoveryCheckpointTimer()
                    self?.controller?.releaseDeliveredWords()
                    self?.lastLivePreviewText = nil
                    self?.showRamblePause(false)
                    if let self {
                        self.ramblePauseState = RamblePauseState()
                        self.reloadPendingRecoveryDrafts()
                    }
                    self?.clearFieldContext()
                    self?.clearRepoContext()
                    self?.mediaPlaybackController.handleDictationEnded()
                    self?.continuingHistoryEntryID = nil
                    self?.continuingSessionID = nil
                    if let requestID = self?.activeListenRequestID {
                        self?.activeListenRequestID = nil
                        self?.activeListenSession = nil
                        self?.postListenOutcome(.endedWithoutEntry, for: requestID)
                    }
                    if self?.modelSwitchPending == true {
                        Task { await self?.refreshModelState() }
                    }
                }
                do {
                    try self?.dictationPriority.get().setActive(state != .idle)
                } catch {
                    if state == .preparing {
                        self?.notify(DictationNotice(kind: .warning, topic: .terminalNotPaused))
                    }
                }
                // A session that has started owns the engine until it ends;
                // flip the synchronous yield flag immediately so any in-flight
                // meeting decode yields before dictation reaches recognition.
                self?.engineArbiter.setDictationActiveImmediately(state != .idle)
                // The person is speaking and will be for a while: reload a
                // resting engine now, under their voice. Not at `.preparing`:
                // the first word lives in the microphone start, and a ~0.3 s
                // model load beside it can only compete (one run here: p90
                // 291 → 378 ms; a second run, no change). The load has the
                // whole take to finish.
                if state == .listening {
                    self?.beginRambleSessionTracking(
                        sessionID: self?.controller?.currentSessionID?.rawValue ?? UUID()
                    )
                    self?.noteTakeLevel()
                    // An answer goes into no field.
                    if self?.controller?.takeTarget?.takesWords == nil { self?.captureFieldContextIfEnabled() }
                    self?.refreshRepoContext(for: self?.controller?.takeTarget)
                    self?.warmEngineUnderVoice()
                }
                // The moment the person stopped speaking, before any of the
                // remaining work has run. A diagnostics build samples the
                // machine here so the closing sample has something to be
                // differenced against; a release build does nothing at all.
                if state == .transcribing, let self {
                    DictationDiagnostics.noteStop(engineWasReady: self.isEngineReady)
                }
                // Every state change re-arms or cancels the idle-unload
                // timer: activity disarms it, idleness starts the countdown.
                self?.rescheduleIdleUnload()
            }
            controller.onNotice = { [weak self] notice in
                // A delayed failure cannot republish a recovery slot we already cleared.
                if notice.recoverableText != nil, self?.controller?.pendingRecovery == nil { return }
                self?.lastNotice = notice
                if notice.recoveryAudio != nil {
                    self?.refreshRecoveredRecordingCount()
                }
                if notice.isOtherVoice,
                   self?.activeListenSession == self?.controller?.currentSessionID,
                   let requestID = self?.activeListenRequestID {
                    self?.activeListenRequestID = nil
                    self?.activeListenSession = nil
                    self?.postListenOutcome(.held(entryID: nil), for: requestID)
                }
                if let self, let instruction = self.controller?.pendingEditInstruction {
                    self.recoveredText = nil
                    self.recoveredEntryID = self.takeSaveNotice?.entryID
                    let waiting = WaitingWords(
                        words: instruction,
                        cause: .notPasted,
                        isKeptNowhereElse: notice.reason == .storage,
                        omittedFromHistory: self.historyRetention == .never,
                        editFailure: notice.message,
                        isCovered: self.coverHistoryText
                    )
                    if !self.queueIfNeeded(waiting) { self.waitingWords = waiting }
                } else if let text = notice.recoverableText {
                    self?.recoveredText = text
                    self?.recoveredEntryID = self?.takeSaveNotice?.entryID
                    self?.recoveredFile = self?.controller?.pendingRecoveryFile
                    self?.recoveredFromDeletedTake = self?.isRunningTakeDeleted == true
                    if notice.wordsDidNotLand {
                        self?.wordsWait(
                            text,
                            failure: notice.insertionFailure,
                            isAnswer: self?.controller?.takeTarget?.takesWords != nil,
                            mayBeThere: notice.topic == .mayBeThere,
                            keptNowhereElse: notice.reason == .storage,
                            // Words that could not be saved are no lesson.
                            inRamble: notice.reason != .storage && self?.isHistoryInFront() == true
                        )
                    }
                }
            }
            controller.onHandsFreeChange = { [weak self] active in
                // The monitor needs to know the mode: in it, a single press means
                // “stop”, not “start a new dictation”.
                self?.hotkeyMonitor.isHandsFreeActive = active
                if active {
                    self?.resetSilenceTimer()
                } else {
                    // The next microphone can open while the paused take is being written.
                    self?.queuedPauseState = nil
                    self?.showRamblePause(false)
                }
                self?.isHandsFreeActive = active
                self?.spacebarPauseInterceptor.setActive(active)
                // The panel shows a lock: the key is up and the microphone is
                // still live, which is otherwise indistinguishable from holding.
                guard let self else { return }
                (overlay as? any HandsFreePresenting)?.setHandsFree(
                    finishKey: active ? hotkey.titleInSentence : nil, teaches: active && !shownFinishKeys.contains(hotkey.rawValue)
                )
            }
            controller.onTranscriptionStall = { [weak self] in
                // Recognition blew its deadline: the engine is presumed wedged
                // on a dead system service. A fresh session is the cure.
                self?.diagnostics.record(.transcriptionStalled)
                self?.recycleWedgedEngine()
            }
            controller.onRecognitionFailure = { [weak self] error in
                self?.diagnostics.recordRecognitionFailure(error)
            }
            controller.onStageFailure = { [weak self] stage, elapsed, timedOut in
                self?.diagnostics.record(.dictationStageFailed,
                    milliseconds: DictationLogFile.milliseconds(elapsed.appSeconds),
                    stage: stage, timedOut: timedOut)
            }
            controller.onRecognitionFallback = { [weak self] reason, error in
                self?.diagnostics.recordFallback(reason, error: error)
            }
            controller.onTextInserted = { [weak self] text in
                guard let self, !self.isRunningTakeDeleted else { return }
                self.recordSuccessfulDictation(text)
                // An answer stands in no field that somebody could correct.
                guard self.learnFromEdits, self.controller?.unconfirmedWords == nil,
                      self.controller?.takeTarget?.takesWords == nil else { return }
                self.editWatcher.beginWatching(
                    inserted: text,
                    onTyped: { [weak self] typed in self?.writingHabits.learn(typed: typed) },
                    onEdit: { [weak self] original, edited in
                        guard let self else { return }
                        self.learn(original: original, edited: edited)
                    }
                )
            }
            controller.onEnginePreparationWait = { [weak self] waiting in
                // The panel is the only feedback channel during dictation, and
                // a wait for a model that is still loading is not the same
                // event as transcription. Presenters that cannot say so simply
                // keep their previous message.
                (self?.overlay as? any EngineWaitPresenting)?
                    .setWaitingForEngine(waiting)
            }
            controller.onSpeed = { [weak self] report in
                // Keep the measurement for diagnostics and performance tests, but do
                // not cover the destination app after text has already arrived.
                self?.lastSpeed = report
                // `notice`, not `info`: a slow take is exactly the entry that
                // must survive in the system log long enough to be read, and
                // `info` rotates within hours on a busy Mac. The stages travel
                // with it because the total alone cannot name the cause.
                // `notice`, not `info`: a slow take is exactly the entry that
                // must survive in the system log long enough to be read.
                let paging = self?.takePaging.map { start in
                    TakePaging(
                        diskReadBytes: start.diskReadBytes.flatMap { before in
                            ProcessDiskReads.bytesRead().map { $0 &- before }
                        },
                        engineIdle: start.engineIdle
                    )
                }
                engineLog.notice("\(DictationSpeedLine.text(for: report, paging: paging), privacy: .public)")
                self?.diagnostics.record(.dictationCompleted,
                    milliseconds: DictationLogFile.milliseconds(report.toRecognizedText.appSeconds),
                    recognition: DictationLogFile.Recognition(report: report, paging: paging))
                DictationDiagnostics.noteCompleted(
                    report: report,
                    characterCount: self?.lastDictation?.insertedText.count ?? 0
                )
            }
            controller.takeMicrophone = { [weak self] in
                guard let self, self.voiceLockEnabled else { return nil }
                return VoiceLockProfileStore.deviceKey(for: self.activeInputDeviceUID(self.preferredInputDeviceID))
            }
            controller.voiceSampleDate = { [weak self] key in self?.voiceSample(on: key)?.updatedAt }
            controller.onConditionedTake = { [weak self] reading in self?.noteUsualVoice(reading) }
            controller.onQuietBuiltInThreeMicTake = { [weak self] enroller in
                self?.enrollQuietThreeMicDirection(enroller)
            }
            controller.onQuietBuiltInWhisperOwnerPlace = { [weak self] raw in
                self?.enrollQuietWhisperOwnerPlace(raw)
            }
            controller.onFinishedTake = { [weak self] finished in
                guard let self else { return false }
                let text = finished.text
                let audio = finished.audio
                let target = finished.target
                let leftOutByLock = finished.leftOutByLock
                let microphone = finished.microphone
                let isLate = finished.isLate
                let lockCouldNotCompare = isLate
                    ? finished.lockCouldNotCheck
                    : (finished.lockCouldNotCheck || self.lockCouldNotCompareTake)
                defer {
                    if !isLate { self.lockCouldNotCompareTake = false }
                }
                self.finishRambleSessionTracking(sessionID: finished.session.rawValue)

                if text.isEmpty { self.emptyTake = EmptyTake(finished) }
                if self.cancelledContinuingSessions.contains(finished.session) { return true }

                if self.isPractice(finished.session) {
                    self.lipLesson?.heard(finished, isTheirs: !lockCouldNotCompare)
                    self.readingLesson?.heard(finished)
                    return true
                }

                // Nothing heard while the lock was on counts as left out too:
                // a second look may find words, and they may be somebody else's.
                let locked = leftOutByLock || (text.isEmpty && self.isVoiceLockActive)
                let voiceLockDeviceKey = locked
                    ? microphone
                        ?? VoiceLockProfileStore.deviceKey(for: self.activeInputDeviceUID(self.preferredInputDeviceID))
                    : nil

                // The recognizer can miss words and the lock its own person,
                // and with History off nothing would show it. So the sound of
                // a take without words stays until Ramble quits, and the
                // person is told, here or by the controller. When the
                // lock could not say whose take it was, the person was just
                // told so: that one stays for recovery.
                if text.isEmpty, self.historyRetention == .never, !lockCouldNotCompare {
                    if !isLate, self.continuingSessionID == finished.session {
                        self.continuingHistoryEntryID = nil
                        self.continuingSessionID = nil
                    }
                    guard self.archive(
                              session: finished.session, text: "", audio: audio,
                              appCategory: PromptModePolicy.category(for: target),
                              voiceLockDeviceKey: voiceLockDeviceKey, isVoiceRefused: finished.voiceWasRefused,
                              untilQuit: true
                          )
                    else { return false }
                    if let sound = self.history.first.flatMap(self.historyAudioURL(for:)) {
                        try? AppPaths.excludeFromBackup(sound)
                    }
                    self.countUnrecognized()
                    self.rememberTheSound(of: finished.session)
                    // The controller reports refusals with their original session, even for temporary recordings.
                    return true
                }

                // Said before everything was deleted, so it is not kept after,
                // here, behind Copy Last or as a recording. Words that did not
                // land still wait on the block.
                if !isLate, !text.isEmpty, self.isRunningTakeDeleted {
                    self.continuingHistoryEntryID = nil
                    self.continuingSessionID = nil
                    self.lastDictation = nil
                    return true
                }
                let wholeAudio: URL? = finished.hasWholeAudio ? audio : nil
                let unconfirmed = isLate ? nil : self.controller?.unconfirmedWords
                // Rolling Ramble: append onto the armed recent History take instead of creating a new one.
                if !isLate, unconfirmed == nil, !finished.isOtherVoice, let wholeAudio,
                   self.continuingSessionID == finished.session,
                   let continueID = self.continuingHistoryEntryID,
                   let existing = self.history.first(where: { $0.id == continueID && $0.unconfirmedWords == nil }),
                   !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let duration = max(
                        DictationHistoryStore.wavDurationSeconds(at: wholeAudio) ?? 0,
                        finished.words.last?.end ?? 0
                    )
                    let joined = self.appendSegmentToHistoryEntry(
                        existing,
                        transcript: text,
                        duration: duration,
                        audio: wholeAudio,
                        words: finished.words,
                        voiceLockDeviceKey: leftOutByLock ? microphone : nil
                    )
                    if joined {
                        self.filed(finished.session, in: continueID)
                        self.countDictation(text: text, audioSeconds: duration)
                        return true
                    }
                    // It could not be joined, so it is kept as a take of its own.
                }
                if !isLate, self.continuingSessionID == finished.session {
                    self.continuingHistoryEntryID = nil
                    self.continuingSessionID = nil
                }

                guard self.archive(
                          session: finished.session, text: text,
                          audio: wholeAudio,
                          appCategory: PromptModePolicy.category(for: target),
                          appName: target?.localizedName,
                          language: WrittenLanguage.code(of: text, keyboards: self.keyboardLanguages()),
                          voiceLockDeviceKey: voiceLockDeviceKey,
                          isVoiceRefused: finished.voiceWasRefused,
                          words: finished.words,
                          isOtherVoice: finished.isOtherVoice,
                          holdReason: finished.holdReason,
                          unconfirmedWords: unconfirmed
                      )
                else { return false }

                if unconfirmed == nil, let newest = self.history.first {
                    self.everydayLips?.filed(finished, as: newest.id, isTheirs: !lockCouldNotCompare && self.isVoiceLockActive)
                    let duration = max(
                        newest.durationSeconds ?? 0,
                        wholeAudio.flatMap(DictationHistoryStore.wavDurationSeconds(at:)) ?? 0,
                        finished.words.last?.end ?? 0
                    )
                    self.countDictation(text: text, audioSeconds: duration)
                }
                // Counted, never described: a take kept with no words, once
                // History really holds it.
                if text.isEmpty {
                    self.countUnrecognized()
                    self.rememberTheSound(of: finished.session)
                }
                if self.history.first?.audioFileName == nil {
                    if self.controller?.pendingEditInstruction != nil {
                        self.takeSaveNotice?.record(.dictation, for: finished.session)
                        return false
                    }
                    // Keep a complete file if History could not copy it. When only
                    // text arrived, the saved row already accounts for this take.
                    if !finished.isOtherVoice {
                        return wholeAudio == nil && !text.isEmpty
                    }
                }
                return true
            }
            controller.onTakeSigns = { [weak self] signs in
                guard let self else { return }
                // The camera is done with a take before its signs come.
                if isPadAsking { padSigns = PadSigns(signs, lastLips) }
                guard !isPractice(signs.session) else { return }
                countSigns(signs, id: takeSaveNotice?.entryID(for: signs.session))
            }
            controller.onTakeLeftForRecovery = { [weak self] session, file in
                guard let self, let entryID = self.takeSaveNotice?.entryID(for: session),
                      self.history.contains(where: { $0.id == entryID }) else { return }
                self.recoveryFilesByEntryID[entryID] = file
            }
            controller.historyEndsWithApp = { [weak self] in self?.historyRetention == .never }
            controller.amendTakeNotice = { [weak self] notice in
                self?.takeEndingNotice(notice) ?? notice
            }
            controller.isOnlyTried = { [weak self] in self?.isPractice($0) == true }
            controller.onUnsureWordsWritten = { [weak self, weak controller] in
                self?.offerToTakeBack($0, from: $1, pastedAt: controller?.lastWordsWentInAt ?? .now)
            }
            controller.isAskedForEnglish = { [weak self] in self?.askedForEnglish == $0 }
            controller.explainSilence = { [weak self] usual, unheard in
                self?.explainSilence(usual, unheard)
            }
            // Resolved again as the take ends, by the rule its key-down used.
            controller.microphoneName = { [weak self] in
                AudioInputDevices.recordingName(of: self?.preferredInputDeviceID)
            }
            controller.onDictationCompleted = { [weak self] provenance in
                guard let self, !self.isRunningTakeDeleted else { return }
                let session = self.controller?.currentSessionID
                if !self.isPractice(session) {
                    self.rememberAsEarlierTake(
                        self.isPractice(self.lastDictation?.session) ? self.practice.before : self.lastDictation
                    )
                }
                self.lastDictation = LastDictation(
                    insertedText: provenance.finalText,
                    provenance: provenance,
                    session: session,
                    targetProcessIdentifier: self.currentDictationTargetPID
                )
            }
            controller.onTakeFinishedAudio = { [weak self] session, samples, notice in
                self?.evaluateVoiceOfferAfterTake(samples: samples, notice: notice, of: session)
            }
            controller.isUntaughtWhisper = { [weak self] in await self?.isUntaughtWhisper($0, on: $1, level: $2) == true }
            controller.offerWhisperLesson = { [weak self] in self?.offerWhisperLesson(for: $0) }
            controller.filterVoiceLockWords = { [weak self] words, samplesProvider in
                guard let self else { return .passThrough(.profileNotReady) }
                let decision = await self.evaluateVoiceLockWordsForCurrentTake(
                    words: words,
                    samplesProvider: samplesProvider
                )
                guard !Task.isCancelled else { return .unavailable }
                guard self.isVoiceLockActive, case .passThrough(let reason) = decision else { return decision }
                switch reason {
                case .speakerMatched: return decision
                case .similarityUnavailable:
                    self.lockCouldNotCompareTake = true
                    return .unavailable
                default: return .suppressAll(score: 0)
                }
            }
            // The paste landed, but the person's own clipboard could not be put
            // back. The insertion still counts as one; losing what they had
            // copied is said here, on the side, rather than swallowed.
            clipboardRestoreReporter.onFailure { [weak self] in
                Task { @MainActor [weak self] in self?.tellThatTheClipboardIsLost() }
            }
            self.controller = controller
        } catch {
            notify(
                DictationNotice(
                    kind: .failure,
                    topic: .foundAtStart,
                    message: L10n.tr("Couldn’t create the folders Ramble needs: %@", String(describing: error.localizedDescription)),
                    reason: .storage
                )
            )
        }

        wireHotkey()
        observeSystemEvents()
        refreshPermissions()
        scheduleLegacyCleanup()
        Task {
            await startEngineReadinessMonitoring()
            await startRecordingRecoveryMaintenance()
            await importAbandonedRecordings()
            startPackingSounds()
            // No explicit warm-up here: reading the disk publishes the model
            // state, and readiness itself starts preparation. Launch is not a
            // special case, and having it be one is how the rule came to hold
            // at launch and nowhere else.
            await refreshModelState()
        }
    }

    /// The worker process is the authority on readiness. In particular, an
    /// idle child can disappear after AppState previously published Ready; a
    /// local sticky Bool must not hide that death until the next key release.
    private func startEngineReadinessMonitoring() async {
        guard engineReadinessTask == nil, let transcriber else { return }
        let changes = await transcriber.readinessChanges()
        engineReadinessTask = Task { @MainActor [weak self] in
            for await ready in changes {
                guard !Task.isCancelled, let self else { return }
                self.isEngineReady = ready
            }
        }
    }

    /// A residency-managed engine may be cold at stop time; the reload has
    /// been running since the keypress and gets its own budget in the
    /// controller so a two-second utterance's recognition deadline never has
    /// to cover a sixteen-second load. The single-flight transcriber
    /// coalesces this with the reload already in flight. Test environments
    /// (transcriber == nil) keep the old shape: no separate prepare phase.
    private func makePrepareForTranscription(
        engineDirectory: @escaping @Sendable () -> URL
    ) -> (@Sendable () async throws -> Void)? {
        guard let transcriber else { return nil }
        return { [weak self] in
            // The controller owns only the foreground wait. Model loading and
            // Core ML specialization belong to the persistent worker and must
            // survive a short utterance exhausting that wait; otherwise the
            // deadline kills a healthy almost-ready generation and guarantees
            // another cold start on the next dictation.
            try await awaitOwnedEnginePreparation { [weak self] in
                let folder = engineDirectory()
                do {
                    try await transcriber.prepare(modelDirectory: folder)
                } catch {
                    // The take that finds out about a broken personal version
                    // still gets its words.
                    guard await self?.standardModelReplaces(folder, after: error) == true else { throw error }
                    try await transcriber.prepare(modelDirectory: engineDirectory())
                }
            }
        }
    }

    /// Old builds wrote unrecognized text to disk in `Recovered/`.
    /// Now such text lives only in memory, and the promise of “recognized text
    /// is not written to disk” must also cover traces of previous versions.
    /// Upgrade cleanup is filesystem work, not a launch prerequisite. Run one
    /// bounded lifetime job away from MainActor so a stalled directory scan or
    /// unlink cannot freeze hotkeys, permission UI, or engine preparation.
    private func scheduleLegacyCleanup() {
        let paths = paths
        let cleanupAgentStaging = cleanupLegacyAgentStaging
        Task.detached(priority: .utility) { [weak self] in
            let notices = Self.performLegacyCleanup(
                paths: paths,
                cleanupAgentStaging: cleanupAgentStaging
            )
            guard !notices.isEmpty else { return }
            await self?.publishLegacyCleanupNotices(notices)
        }
    }

    nonisolated private static func performLegacyCleanup(
        paths: AppPaths,
        cleanupAgentStaging: @Sendable () throws -> Void
    ) -> [DictationNotice] {
        var notices: [DictationNotice] = []
        if let support = try? paths.support() {
            let legacy = support.appending(path: "Recovered", directoryHint: .isDirectory)
            if FileManager.default.fileExists(atPath: legacy.path) {
                do {
                    try FileManager.default.removeItem(at: legacy)
                } catch {
                    notices.append(
                        DictationNotice(
                            kind: .warning,
                            topic: .foundAtStart,
                            message: L10n.tr("Couldn't delete the old version's recovery texts. ")
                                + L10n.tr("Delete them manually: ~/Library/Application Support/OpenRamble/Recovered")
                        )
                    )
                }
            }
        }

        do {
            try cleanupAgentStaging()
        } catch {
            notices.append(
                DictationNotice(
                    kind: .warning,
                    topic: .foundAtStart,
                    message: L10n.tr("Couldn’t delete some old audio files. Restart Ramble to try again.")
                )
            )
        }
        return notices
    }

    private func publishLegacyCleanupNotices(_ notices: [DictationNotice]) {
        for notice in notices { notify(notice) }
    }

    /// What the person can do something about has its own words. Which error it was, the journal knows.
    static func whyTheMicrophoneStopped(_ error: AudioCaptureError) -> (topic: NoticeTopic, message: String) {
        switch error {
        case .microphonePermissionDenied: (.microphoneIsOff, L10n.tr("The microphone is off for Ramble."))
        case .diskFull: (.diskIsFull, L10n.tr("Couldn't record audio: no free disk space."))
        case .writeFailed: (.microphoneStopped, soundNotSaved)
        case .deviceDisconnected: (.microphoneStopped, L10n.mac("The microphone was disconnected."))
        case .noAudioArriving: (.microphoneStopped, L10n.mac("No audio is arriving from the microphone."))
        case .unsupportedAudioFormat, .engineUnavailable, .notRecording, .soundLost:
            (.microphoneStopped, L10n.tr("The microphone stopped."))
        }
    }

    /// Most often the disk is full, and only the person can clear it.
    private static var soundNotSaved: String {
        L10n.mac("Recording stopped because audio couldn’t be saved to disk.")
    }

    /// What the person had copied is gone, wherever their words are now. Said once nothing else
    /// stands in the small window: a card with the words, or the next dictation.
    private func tellThatTheClipboardIsLost(_ reason: DictationFailureReason? = nil) {
        var notice = DictationNotice(
            kind: .warning, topic: .clipboardIsLost, message: L10n.mac("What you had copied before is gone."),
            wordsDidNotLand: false, reason: reason
        )
        notice.isOfEarlierTake = dictationState != .idle
        notify(notice)
    }

    /// Tidy up recordings left behind by a kill or power loss.
    ///
    /// The import repairs interrupted WAV headers, discards fragments too
    /// short to hold speech, and prunes the folder by age, count and size.
    /// A newly imported take is disclosed once and every retained take remains
    /// discoverable from the menu. Existing takes do not produce a launch
    /// notification on every run; their count is still visible.
    private func importAbandonedRecordings() async {
        guard let recordingRecovery else { return }
        do {
            let result = try await recordingRecovery.importAbandoned(from: paths.takes())
            applyRecordingRecoveryResult(result)
        } catch {
            notify(
                DictationNotice(
                    kind: .failure,
                    topic: .foundAtStart,
                    message: L10n.tr("Couldn’t bring back unfinished dictations: %@", String(describing: error.localizedDescription)),
                    reason: .storage
                )
            )
        }
    }

    /// Subscribe before the first import so a fresh crash artifact that is
    /// deliberately skipped during the cross-instance grace window is picked
    /// up in this same process. The store owns one bounded maintenance loop;
    /// this task only reflects its results into product state.
    private func startRecordingRecoveryMaintenance() async {
        guard recordingRecoveryMaintenanceTask == nil,
              let recordingRecovery
        else { return }
        let results = await recordingRecovery.maintenanceResults()
        recordingRecoveryMaintenanceTask = Task { @MainActor [weak self] in
            for await result in results {
                guard !Task.isCancelled, let self else { return }
                self.applyRecordingRecoveryResult(result)
            }
        }
    }

    private func applyRecordingRecoveryResult(
        _ result: AbandonedRecordingImportResult
    ) {
        guard controller?.isDeletingRecovery != true else { return }
        showRecoveredRecordings(result.recordings)
        if result.storageFaulted {
            let isNewFault = !recordingRecoveryStorageFaulted
            recordingRecoveryStorageFaulted = true
            if isNewFault {
                notify(
                    DictationNotice(
                        kind: .failure,
                        topic: .standsInRamble,
                        message: L10n.tr("Ramble couldn’t read its saved audio, so it stopped bringing back unfinished dictations. Nothing was deleted. To see the files, choose “Recovery is off: show files…” in the menu."),
                        reason: .storage
                    )
                )
            }
            return
        }

        guard result.newlyImportedCount > 0, result.recordings.contains(where: { !isWaitingForPaste($0) }) else { return }
        if recoveredRecordingCount == 0, historyRetention != .never {
            notify(
                DictationNotice(
                    kind: .info,
                    topic: .foundAtStart,
                    message: result.newlyImportedCount == 1
                        ? L10n.mac("An unfinished dictation is back in Ramble, with its sound.")
                        : L10n.mac(
                            "Unfinished dictations are back in Ramble, with their sound: %@",
                            String(describing: result.newlyImportedCount)
                        )
                )
            )
            return
        }
        notify(
            DictationNotice(
                kind: .warning,
                topic: .standsInRamble,
                message: L10n.tr(
                    "Unfinished dictations are safe. For seven days you’ll find them in the menu under Recovered Recordings."
                )
            )
        )
    }

    /// Puts dictations that were cut off, or that could not be written down,
    /// into the list with all the others, and returns the ones it could not.
    ///
    /// Outside the list nobody looks for them, and nothing said there how long
    /// they stay. With History off there is no list to put them in.
    private func takeUp(_ recordings: [URL]) -> [URL] {
        guard historyRetention != .never, let historyStore else { return recordings }
        return recordings.filter { recording in
            // Its file may take a moment to go. Meanwhile the person can have
            // deleted the dictation, and it must not come back.
            if takenUp.contains(recording.lastPathComponent) { return false }
            guard let updated = try? historyStore.takeUp(recording, limit: historyLimit) else { return true }
            takenUp.insert(recording.lastPathComponent)
            history = updated
            RecordingFileDisposer.shared.submit(recording)
            return false
        }
    }

    // A failed insertion already has a retry. Offer its recording as
    // unfinished only once its words no longer wait here, and never while a
    // row still owns it or a deleted entry can still come back.
    private func isWaitingForPaste(_ recording: URL) -> Bool {
        controller?.isProcessingRecording(recording) == true || recoveredFile?.owns(recording) == true
            || unseenWaitingWords.takes.contains { $0.file?.owns(recording) == true }
            || recoveryFilesByEntryID.values.contains { $0.owns(recording) }
            || justDeleted?.recoveryFiles.values.contains { $0.owns(recording) } == true
    }

    /// The look for unfinished recordings comes every minute and almost always
    /// finds the same ones, and each write draws whatever shows them again.
    private func showRecoveredRecordings(_ found: [URL]) {
        guard controller?.isDeletingRecovery != true else { return }
        let recordings = takeUp(found.filter { !isWaitingForPaste($0) })
        if recordings.count != recoveredRecordingCount { recoveredRecordingCount = recordings.count }
        let newest = recordings.compactMap { recording in
            try? recording.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        }.max()
        if newest != newestRecoveredRecording { newestRecoveredRecording = newest }
    }

    private func refreshRecoveredRecordingCount() {
        guard let recordingRecovery else { return }
        Task { [weak self, generation = recoveryGeneration] in
            guard let self else { return }
            do {
                let found = try await recordingRecovery.recordings()
                guard generation == self.recoveryGeneration else { return }
                self.showRecoveredRecordings(found)
            } catch {
                engineLog.error(
                    "couldn't refresh recovered recording count: \(error.localizedDescription, privacy: .public)"
                )
            }
        }
    }

    /// Open the exact retention directory. Finder supplies explicit Preview,
    /// Move and Delete actions without the app reading or transcribing audio in
    /// the background.
    public func revealRecoveredRecordings() {
        do {
            let directory = recordingRecoveryStorageFaulted
                ? try paths.support()
                : try paths.audioRecovery()
            NSWorkspace.shared.activateFileViewerSelecting([directory])
        } catch {
            notify(
                DictationNotice(
                    kind: .failure,
                    message: L10n.tr("Couldn’t show the recovered recordings: %@", String(describing: error.localizedDescription)),
                    reason: .fileOperation
                )
            )
        }
    }

    // MARK: - Less space for the same sound

    /// Every dictation stays, so from the day after it was spoken its sound is
    /// stored in less than half the space, sample for sample the same. A new
    /// one waits: it is the one that is heard, continued or deleted again.
    ///
    /// 0.68 reads packed sounds and never makes one, so whoever goes back a
    /// version still has all of their dictations.
    private func startPackingSounds() {
        guard soundPackingTask == nil else { return }
        soundPackingTask = Task { [weak self] in
            while !Task.isCancelled {
                // Not while the person waits for the window or the model.
                try? await Task.sleep(for: .seconds(120))
                if !ProcessInfo.processInfo.isLowPowerModeEnabled { await self?.packSounds() }
                try? await Task.sleep(for: .seconds(3_600))
            }
        }
    }

    func packSounds(now: Date = Date()) async {
        guard let historyStore, historyRetention != .never else { return }
        let known = history
        let leftovers = await Task.detached(priority: .utility) { historyStore.packingLeftovers(in: known) }.value
        while isRetranscribing { try? await Task.sleep(for: .seconds(1)) }
        // Switched off meanwhile: a list that could not be deleted stays closed.
        guard historyRetention != .never, let settled = try? historyStore.settle(leftovers) else { return }
        if settled != history { history = settled }
        var waiting = DictationHistoryStore.unpacked(in: history, before: now.addingTimeInterval(-86_400))
            .filter { !soundsLeftAlone.contains($0) }[...]
        while !waiting.isEmpty, !Task.isCancelled {
            guard dictationState == .idle, liveRecording == nil, !isRetranscribing else { return }
            // The list is written once for each lot.
            let lot = Array(waiting.prefix(32))
            waiting = waiting.dropFirst(lot.count)
            let packed = await Task.detached(priority: .utility) { historyStore.pack(lot) }.value
            soundsLeftAlone.formUnion(lot.filter { !packed.contains($0) })
            guard !packed.isEmpty else { continue }
            // It may be about to open one of these files.
            while isRetranscribing { try? await Task.sleep(for: .seconds(1)) }
            guard historyRetention != .never, let updated = try? historyStore.adopt(packed: packed) else { return }
            history = updated
        }
    }

    // MARK: - Verbatim text of the last dictation

    /// Keep the list closed until the old index is gone.
    private func eraseOnOptOut(_ store: DictationHistoryStore) {
        do {
            try store.deleteAll()
            historyErasePending = false
        } catch {
            historyErasePending = true
            // Said without adding a journal entry while off.
            say(DictationNotice(
                kind: .failure, topic: .setting, message: L10n.tr("Couldn’t delete your dictations."), reason: .storage
            ), on: pageInSight())
        }
    }

    private func applyHistoryRetention() {
        lastHistorySweep = Date()
        reloadPendingRecoveryDrafts()
        guard let historyStore else { return }
        if historyRetention == .never {
            // Opt-out follows Delete all: open takes keep going, stopped ones still deliver once.
            continuingHistoryEntryID = nil
            continuingSessionID = nil
            forgetPasteHistory()
            eraseOnOptOut(historyStore)
            forgetDeleted()
            history = []
            forgetRunningTake()
            if spotlightIndexingEnabled {
                SpotlightIndexer.removeAll()
                reindexAllInSpotlight()
            }
            return
        }
        if let maxAge = historyRetention.maxAgeSeconds {
            history = (try? historyStore.prune(olderThan: maxAge)) ?? history
        }
    }

    /// Keep a finished take: its text, and a copy of its audio. Returns
    /// whether History took it.
    ///
    /// Failures here are reported rather than swallowed. A history that
    /// silently stops recording looks exactly like a history of someone who
    /// stopped dictating.
    private func archive(
        session: DictationSessionID,
        text: String,
        audio: URL?,
        appCategory: ApplicationCategory,
        appName: String? = nil,
        language: String? = nil,
        voiceLockDeviceKey: String? = nil,
        isVoiceRefused: Bool = false,
        words: [WordTimestamp]? = nil,
        untilQuit: Bool = false,
        isOtherVoice: Bool = false,
        holdReason: DraftHoldReason? = nil,
        unconfirmedWords: UnconfirmedWords? = nil
    ) -> Bool {
        guard untilQuit || historyRetention != .never else { return false }
        guard let historyStore else { return false }
        if historyErasePending {
            eraseOnOptOut(historyStore)
            guard !historyErasePending else { return false }
        }
        do {
            var audioFailed = audio == nil
            history = try historyStore.record(
                text: text,
                audio: audio,
                limit: historyLimit,
                appCategory: appCategory,
                language: language,
                appName: appName,
                voiceLockDeviceKey: voiceLockDeviceKey,
                isVoiceRefused: isVoiceRefused,
                words: (words?.isEmpty == false) ? words : nil,
                isOtherVoice: isOtherVoice,
                holdReason: holdReason,
                unconfirmedWords: unconfirmedWords,
                onAudioFailure: { audioFailed = true }
            )
            filed(session, in: history.first?.id)
            if audioFailed {
                engineLog.error("history audio not written")
                takeSaveNotice?.record(.audio, for: session)
            }
            if !untilQuit, let maxAge = historyRetention.maxAgeSeconds {
                let isSweeping = Date().timeIntervalSince(lastHistorySweep) > 3_600
                if isSweeping { lastHistorySweep = Date() }
                history = (try? historyStore.prune(olderThan: maxAge, sweeping: isSweeping)) ?? history
            }
            if let newest = history.first {
                indexDictationInSpotlight(newest)
                if activeListenSession == session, let requestID = activeListenRequestID {
                    activeListenRequestID = nil
                    activeListenSession = nil
                    postListenOutcome(
                        isOtherVoice ? .held(entryID: newest.id) : .completed(entryID: newest.id),
                        for: requestID
                    )
                }
                if !isOtherVoice, let distributed = keyboardNotifications as? DistributedNotificationCenter {
                    distributed.postNotificationName(
                        .said(LocalNotice.dictationCompleted),
                        object: newest.id.uuidString,
                        userInfo: nil,
                        deliverImmediately: true
                    )
                }
            }
            return true
        } catch {
            engineLog.error("history entry not written")
            takeSaveNotice?.record(.dictation, for: session)
            return false
        }
    }

    /// What the take ends by saying. One notice per take: when History could
    /// not keep it, History's sentence joins the take's own notice, or the
    /// reason this app stopped the take, instead of hiding it or being hidden
    /// by it. Words that are there without their sound need no message.
    private func takeEndingNotice(_ said: DictationNotice?) -> DictationNotice? {
        guard let problem = takeSaveNotice?.takeProblem() else { return said }
        guard problem == .dictation else {
            diagnostics.record(.dictationWarning, failureReason: .storage)
            return said
        }
        // It says already that the list has no place for it, and that its recording is safe.
        if let said, said.isOtherVoice, said.reason == .storage { return said }
        let notKept = L10n.mac("This dictation couldn’t be saved.")
        guard let said else {
            return DictationNotice(
                kind: .warning, topic: .notSaved, message: notKept, wordsDidNotLand: false, reason: .storage
            )
        }
        return DictationNotice(
            // Words History could not keep are no longer mere info.
            kind: said.kind == .info ? .warning : said.kind,
            topic: said.topic,
            message: said.message + " " + notKept,
            recoverableText: said.recoverableText,
            recoveryAudio: said.recoveryAudio,
            wordsDidNotLand: said.wordsDidNotLand,
            // A paste's own reason gives way: the whole dictation is kept nowhere else.
            reason: said.insertionFailure != nil || said.isOtherVoice ? .storage : (said.reason ?? .storage),
            insertionFailure: said.insertionFailure,
            isOtherVoice: said.isOtherVoice,
            holdReason: said.holdReason
        )
    }

    /// With History off, what was kept for this run of the app goes with it.
    /// A run that ends otherwise leaves it to the next launch.
    func forgetWhatStaysUntilQuit() {
        forgetDeleted()
        guard historyRetention == .never else { return }
        forgetPasteHistory()
        guard !history.isEmpty else { return }
        if spotlightIndexingEnabled {
            SpotlightIndexer.remove(identifiers: history.map { SpotlightIndexer.dictationIdentifier(for: $0.id) })
        }
        try? historyStore?.deleteAll()
    }

    /// The take's audio, if it is still on disk.
    public func historyAudioURL(for entry: HistoryEntry) -> URL? {
        historyStore?.audioURL(for: entry)
    }

    /// When each word of the take was said, if that was kept.
    func historyWords(for entry: HistoryEntry) -> [WordTimestamp]? {
        historyStore?.words(for: entry)
    }

    /// Open the folder holding the audio kept alongside history.
    ///
    /// Points at a recording rather than the bare folder when there is one, so
    /// Finder opens with something selected instead of leaving the person to
    /// work out which of these files is theirs.
    ///
    /// The recording of `entry` where one is meant, or of the newest dictation.
    public func revealHistoryAudio(of entry: HistoryEntry? = nil) {
        let entries = entry.map { [$0] } ?? history
        guard let target = entries.lazy.compactMap(historyAudioURL(for:)).first else {
            notify(DictationNotice(kind: .info, message: L10n.tr("No recordings kept yet.")))
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([target])
    }

    /// The sound of a take without words, for the whisper lesson.
    private func rememberTheSound(of session: DictationSessionID) {
        guard let newest = history.first, newest.audioFileName != nil else { return }
        if wordlessEntriesBySession.count >= 8 { wordlessEntriesBySession.removeAll() }
        wordlessEntriesBySession[session] = newest.id
    }

    /// Whether the take of `session`, which has no words, can be read again now.
    func canReadAgain(session: DictationSessionID) -> Bool {
        guard dictationState == .idle, !isRetranscribing,
              let entryID = wordlessEntriesBySession[session],
              let entry = history.first(where: { $0.id == entryID }),
              historyAudioURL(for: entry) != nil,
              transcriber != nil, isEngineReady else { return false }
        return true
    }

    /// True when the whisper lesson was opened from an empty whisper take whose
    /// recording is still in History and ready to be read again.
    var canReadAgainAfterWhisperLesson: Bool {
        guard voiceLockEnabled, hasWhisperedVoiceMark,
              let session = pendingWhisperReadAgainSession else { return false }
        return canReadAgain(session: session)
    }

    /// Reads the kept empty whisper take again in History after teaching the whisper, with Voice Lock.
    func readAgainAfterWhisperLesson() {
        guard canReadAgainAfterWhisperLesson, let session = pendingWhisperReadAgainSession,
              let entryID = wordlessEntriesBySession.removeValue(forKey: session),
              let entry = history.first(where: { $0.id == entryID }) else { return }
        pendingWhisperReadAgainSession = nil
        requestedPlace = .page(.said([entry.id]))
        retranscribeHistoryEntry(entry, asTaughtWhisper: true)
    }

    // A change of speaker, a forgotten whisper or even a quick switch off and on
    // invalidates the old request. It can never become an ordinary History retry.
    private func stillKnowsWhisper(_ profile: VoiceLockProfile?, since generation: UInt64) -> Bool {
        voiceLockEnabled && generation == voiceLockResetGeneration && profile?.hasWhisperedMark == true
            && activeVoiceLockProfile == profile
    }

    /// The kept sound as a dictation is read, with Voice Lock, which knows the whisper
    /// now: nothing of whoever talks beside it is written.
    private func readTaughtWhisper(
        _ audio: URL, for profile: VoiceLockProfile, since generation: UInt64,
        by transcriber: any DictationRecognizing, within limit: Duration
    ) async throws -> (text: String, words: [ASRResult.Word]) {
        guard let samples = try? await AudioFileReader().samplesOnDiskQueue(from: audio), !samples.isEmpty else {
            return ("", [])
        }
        guard stillKnowsWhisper(profile, since: generation) else { return ("", []) }
        secondEars.prepare()
        // What was found before the lesson knows nothing of the whisper.
        takeVoice.keep(nil, for: [])
        let patience = helperRetryDeadline ?? LoudEmptyTake.helperRetryDeadline(forSamples: samples.count)
        if let source = secondEarSource(),
           let text = await DictationController.taughtWhisper(in: samples, by: source, patience: patience) {
            return (text, [])
        }
        guard transcriber.hasSpeakerConditioning, stillKnowsWhisper(profile, since: generation),
              let person = await prepareSpeakerConditioningForCurrentTake(samples: samples),
              stillKnowsWhisper(profile, since: generation) else { return ("", []) }
        let result = try await withTranscriptionDeadline(limit) {
            try await transcriber.transcribe(dictationURL: audio, speakerConditioning: person)
        }
        return (result.text, result.words)
    }

    private func cancelRetranscription() {
        retranscriptionAttempt &+= 1
        retranscriptionTask?.cancel()
        retranscriptionTask = nil
        retranscribingID = nil
    }

    /// Recognise a kept recording again.
    ///
    /// Worth having after editing the dictionary: the words the model heard do
    /// not change, but what they become does, and re-running is the only way to
    /// see that without dictating the sentence a second time.
    ///
    /// The new text replaces the entry's text and nothing else. The audio stays
    /// where it is, so this can be done repeatedly, and a run that fails leaves
    /// the previous text intact rather than blanking a record of something the
    /// person actually said.
    ///
    /// The text is shaped for the kind of app the take went to, exactly as the
    /// take was: paragraphs (spoken and at pauses) where it went to prose,
    /// "Send it." left off where it went to a terminal. Only the text is kept;
    /// nothing is pressed or inserted.
    ///
    /// A take Voice Lock left words out of stays held to the same voice unless
    /// the person explicitly invokes `withoutVoiceLock: true` from History to
    /// write a locked wordless take down without the Lock.
    public func retranscribeHistoryEntry(
        _ entry: HistoryEntry, withoutVoiceLock: Bool = false, asTaughtWhisper: Bool = false
    ) {
        guard !isRetranscribing, history.contains(where: { $0.id == entry.id }) else { return }
        guard let audio = historyAudioURL(for: entry) else {
            notify(DictationNotice(kind: .info, message: L10n.tr("That dictation's audio is gone.")))
            return
        }
        guard let transcriber, isEngineReady else {
            notify(DictationNotice(kind: .info, message: L10n.tr("The speech model isn't ready yet.")))
            return
        }
        retranscribingID = entry.id
        retranscriptionAttempt &+= 1
        let attempt = retranscriptionAttempt
        let generation = recoveryGeneration
        let lessonVoice = asTaughtWhisper && voiceLockEnabled ? activeVoiceLockProfile : nil
        let lessonGeneration = voiceLockResetGeneration
        let firstDeadline = firstReaderRetryDeadline
            ?? LoudEmptyTake.firstReaderRetryDeadline(
                forDuration: entry.durationSeconds ?? DictationHistoryStore.wavDurationSeconds(at: audio)
            )
        retranscriptionTask = Task { [weak self] in
            defer {
                if let self, self.retranscriptionAttempt == attempt {
                    self.retranscribingID = nil
                    self.retranscriptionTask = nil
                }
            }
            guard !Task.isCancelled, self?.retranscriptionAttempt == attempt,
                  self?.recoveryGeneration == generation else { return }
            do {
                let own: (text: String, words: [ASRResult.Word])
                if asTaughtWhisper {
                    guard !withoutVoiceLock, let lessonVoice, let self,
                          self.stillKnowsWhisper(lessonVoice, since: lessonGeneration) else { return }
                    own = try await self.readTaughtWhisper(
                        audio, for: lessonVoice, since: lessonGeneration, by: transcriber, within: firstDeadline
                    )
                } else {
                    let result = try await withTranscriptionDeadline(firstDeadline) {
                        try await transcriber.transcribe(dictationURL: audio, speakerConditioning: nil)
                    }
                    guard !Task.isCancelled, self?.retranscriptionAttempt == attempt,
                          self?.recoveryGeneration == generation else { return }
                    if withoutVoiceLock {
                        if EmptyTakeFallback.hasSpokenContent(result.text) {
                            own = (result.text, result.words)
                        } else if let helperText = await self?.readAgainWithHelper(
                            audio: audio, entry: entry, withoutVoiceLock: withoutVoiceLock
                        ) {
                            own = (helperText, [])
                        } else {
                            own = ("", [])
                        }
                    } else {
                        guard let filtered = await self?.wordsAllowed(in: result, of: entry, audio: audio) else { return }
                        own = filtered
                    }
                }
                guard !Task.isCancelled, self?.retranscriptionAttempt == attempt,
                      self?.recoveryGeneration == generation else { return }
                let text = self?.makePipeline(for: entry.appCategory ?? .unknown)
                    .run(ParagraphBreaks.mark(own.text, words: own.words))
                    .output.text ?? own.text
                await MainActor.run {
                    guard let self, !Task.isCancelled,
                          self.retranscriptionAttempt == attempt,
                          generation == self.recoveryGeneration,
                          !asTaughtWhisper || self.stillKnowsWhisper(lessonVoice, since: lessonGeneration),
                          let store = self.historyStore else { return }
                    // A take that never had words says so again, rather than
                    // claiming to have kept text it does not have.
                    if text.isEmpty, entry.text.isEmpty {
                        if entry.isUnfinished == true { self.changeHistory { try store.replaceText("", for: entry) } }
                        self.notify(DictationNotice(kind: .info, message: L10n.tr("Still nothing recognized.")))
                        return
                    }

                    // An empty run keeps the words already there rather than
                    // blanking a record of something the person said.
                    guard !text.isEmpty else {
                        let heard = !own.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        self.notify(DictationNotice(
                            kind: .info,
                            message: heard
                                ? L10n.tr("There were no words left, so the old text was kept.")
                                : L10n.tr("Nothing new was recognized, so the text was kept.")
                        ))
                        return
                    }
                    // The person put a word right meanwhile, or deleted the
                    // take. What they did last holds.
                    guard let now = self.history.first(where: { $0.id == entry.id }) else { return }
                    guard now.text == entry.text else {
                        self.notify(DictationNotice(kind: .info, message: L10n.mac("Your correction was kept.")))
                        return
                    }
                    let language = WrittenLanguage.code(of: text, keyboards: self.keyboardLanguages())
                    self.changeHistory {
                        try store.replaceText(text, for: entry, language: .some(language), clearVoiceLock: withoutVoiceLock)
                    }
                }
            } catch {
                await MainActor.run {
                    guard !Task.isCancelled, self?.retranscriptionAttempt == attempt,
                          self?.recoveryGeneration == generation else { return }
                    self?.notify(
                        DictationNotice(
                            kind: .failure,
                            message: L10n.tr("Couldn't recognize that recording again."),
                            reason: .retranscription
                        )
                    )
                }
            }
        }
    }

    /// Reads `audio` with an installed second-ear helper without Voice Lock when
    /// Voice 5.1 had no word on an explicit "Transcribe anyway" retry.
    private func readAgainWithHelper(
        audio: URL, entry: HistoryEntry, withoutVoiceLock: Bool
    ) async -> String? {
        let installed = secondEars.readyLanguages
        let order = LoudEmptyTake.helperOrder(
            entryLanguage: entry.language,
            lastConfirmed: secondEars.last,
            installed: installed
        )
        guard !order.isEmpty else { return nil }
        guard let samples = try? await AudioFileReader().samplesOnDiskQueue(from: audio),
              !samples.isEmpty else { return nil }
        let refused = LoudEmptyTake.refusedForHistoryRetry(
            sampleCount: samples.count,
            withoutVoiceLock: withoutVoiceLock,
            hasVoiceLockKey: entry.voiceLockDeviceKey != nil,
            entryIsEmpty: entry.text.isEmpty,
            isVoiceLockActive: isVoiceLockActive
        )
        let leavesYoOut = writingHabits.leavesYoOut
        let deadline = helperRetryDeadline ?? LoudEmptyTake.helperRetryDeadline(forSamples: samples.count)
        let secondEars = self.secondEars
        return await LoudEmptyTake.readWithHelpers(
            order: order,
            leavesYoOut: leavesYoOut,
            deadline: deadline,
            refused: refused,
            sound: samples.indices
        ) { language in
            await secondEars.readWithoutLock(samples, language: language)
        }
    }

    /// How long the words of a waiting whisper may take with the helper. Voice 5.1 has some
    /// already, and they have to be there in time (`DictationController.whisperPatience`).
    static let whisperHelperPatience: Duration = .milliseconds(1_500)

    /// The same for a take that has just ended: a whisper that Voice Lock left blank.
    private func readAloneWithHelper(
        _ samples: [Float], in languages: Set<SecondEar.Language> = Set(SecondEar.Language.allCases),
        for patience: Duration? = nil
    ) async -> String? {
        let secondEars = self.secondEars
        return await LoudEmptyTake.readWithHelpers(
            order: LoudEmptyTake.helperOrder(
                entryLanguage: nil, lastConfirmed: secondEars.last,
                installed: secondEars.readyLanguages.intersection(languages)
            ),
            leavesYoOut: writingHabits.leavesYoOut,
            deadline: patience ?? helperRetryDeadline ?? LoudEmptyTake.helperRetryDeadline(forSamples: samples.count),
            sound: samples.indices
        ) { language in
            await secondEars.readWithoutLock(samples, language: language)
        }
    }

    /// Star an entry so retention leaves it alone, or unstar it.
    public func setHistoryEntryKept(_ isKept: Bool, for entry: HistoryEntry) {
        guard let historyStore else { return }
        changeHistory { try historyStore.setKept(isKept, for: entry) }
    }

    /// Changes History on disk and then here, or says that it could not.
    ///
    /// What was made of the words before (a shape, a translation) goes with
    /// them when they change: it no longer speaks for this take.
    @discardableResult
    private func changeHistory(
        failing message: String = L10n.tr("Couldn’t save the change."), _ change: () throws -> [HistoryEntry]
    ) -> Bool {
        do {
            let changed = try change()
            let words = Dictionary(changed.map { ($0.id, $0.text) }, uniquingKeysWith: { first, _ in first })
            for old in history where words[old.id] != old.text { forgetWhatWasMade(of: old.id) }
            history = changed
            return true
        } catch {
            notify(DictationNotice(kind: .failure, message: message, reason: .storage))
            return false
        }
    }

    func forgetWhatWasMade(of id: HistoryEntry.ID) {
        shapedRambles[id] = nil
        translations[id] = nil
        if shapeProblem?.entryID == id { shapeProblem = nil }
    }

    /// The languages the person dictates in, as far as their keyboards say.
    var dictationLanguages: [String] {
        let keyboards = keyboardLanguages()
        return keyboards.enabled + [keyboards.current].compactMap { $0 }
    }

    /// Puts a word right in one take. With `always`, the pair also goes into
    /// the dictionary (immediately updating decoder vocabulary bias), and every
    /// later dictation follows it.
    func fixWordInHistory(entry: HistoryEntry, _ correction: WordCorrection) {
        let cleanSpoken = correction.spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanWritten = correction.written.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanWritten.isEmpty, let historyStore else { return }
        // The take may have other words by now than when this one was clicked.
        guard WordFix.stands(cleanSpoken, at: correction.wordIndex, in: entry.text) else {
            notify(DictationNotice(kind: .warning, message: L10n.tr("Couldn’t save the change.")))
            return
        }
        let updatedText = correction.replaceAll
            ? WordFix.rewriteAll(in: entry.text, spoken: cleanSpoken.isEmpty ? cleanWritten : cleanSpoken, to: cleanWritten)
            : WordFix.rewrite(in: entry.text, wordIndex: correction.wordIndex, to: cleanWritten)
        guard updatedText != entry.text else { return }
        let saved = changeHistory { try historyStore.replaceText(updatedText, for: entry, requiringUnchangedText: true) }
        if saved && correction.always { rememberCorrection(spoken: cleanSpoken, written: cleanWritten) }
    }

    /// Puts the targeted word (or every matching whole word) right inside a
    /// saved recording, and teaches the dictionary the pair with `always`.
    func fixWordInRecording(recordingID: UUID, utteranceID: UUID, _ correction: WordCorrection) {
        let cleanSpoken = correction.spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanWritten = correction.written.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanWritten.isEmpty else { return }
        // Check the saved line even for “everywhere”. A new transcription
        // may have replaced the one on screen, or added another speaker.
        guard !areWordsComing(for: recordingID), let store = meetingStore,
              var transcript = store.transcript(for: recordingID),
              let line = transcript.utterances.first(where: { $0.id == utteranceID && !$0.isFailed }),
              WordFix.stands(cleanSpoken, at: correction.wordIndex, in: line.text) else {
            notify(DictationNotice(kind: .warning, message: L10n.tr("Couldn’t save the change.")))
            return
        }
        var utterances = transcript.utterances
        var changed = false
        let needle = cleanSpoken.isEmpty ? cleanWritten : cleanSpoken
        for index in utterances.indices where !utterances[index].isFailed {
            let current = utterances[index].text
            let next: String
            if correction.replaceAll {
                next = WordFix.rewriteAll(in: current, spoken: needle, to: cleanWritten)
            } else if utterances[index].id == utteranceID {
                next = WordFix.rewrite(in: current, wordIndex: correction.wordIndex, to: cleanWritten)
            } else {
                continue
            }
            if next != current {
                utterances[index].text = next
                changed = true
            }
        }
        guard changed else { return }
        do {
            transcript.utterances = utterances
            try store.write(transcript, for: recordingID)
        } catch {
            notify(DictationNotice(kind: .failure, message: L10n.tr("Couldn’t save the change."), reason: .storage))
            return
        }
        loadedTranscripts[recordingID] = utterances
        indexRecordingInSpotlight(recordingID)
        if correction.always { rememberCorrection(spoken: cleanSpoken, written: cleanWritten) }
    }

    /// A rejected dictionary write must not quietly change the spelling of
    /// unrelated words in future dictations.
    private func rememberCorrection(spoken: String, written: String) {
        addDictionaryWord(written: written, heardAs: spoken)
        guard replacements.contains(where: { $0.spoken == spoken && $0.written == written }) else { return }
        writingHabits.learn(original: spoken, edited: written)
    }

    private func filed(_ session: DictationSessionID, in entryID: HistoryEntry.ID?) {
        takeSaveNotice?.filed(in: entryID, for: session)
        if lastDictation?.session == session { lastDictation?.historyEntryID = entryID }
    }

    public func deleteHistoryEntry(_ entry: HistoryEntry) {
        deleteHistoryEntries([entry.id])
    }

    /// Deletes several dictations as one change: the file is written once and
    /// the list is drawn once, however many go. Other ids are left alone.
    ///
    /// For a moment they can come back (`putBackDeleted`). What is deleted in
    /// that moment joins them, because ⌫ is easily pressed once too often.
    public func deleteHistoryEntries(_ ids: Set<HistoryEntry.ID>) {
        guard let historyStore else { return }
        let gone = history.filter { ids.contains($0.id) }
        guard !gone.isEmpty else { return }
        let dispositions = gone.compactMap { recoveryFilesByEntryID[$0.id] }
        var staged: [DictationHistoryStore.LaidAsideFile] = []
        isDeletingHistoryWithUndo = true
        changeHistory(failing: L10n.tr("Couldn’t delete the dictation.")) {
            let result = try historyStore.delete(gone, canComeBack: true) {
                try self.ownedRecoveryFiles(for: dispositions)
            }
            staged = result.laidAside
            return result.entries
        }
        isDeletingHistoryWithUndo = false
        // All of them went, or none did.
        guard !history.contains(where: { ids.contains($0.id) }) else { return }
        var deleted = justDeleted ?? JustDeleted()
        deleted.laidAsideFiles.append(contentsOf: staged)
        for entry in gone {
            deleted.entries.append(entry)
            deleted.flags[entry.id] = momentFlagsByItemID[entry.id]
            deleted.chains[entry.id] = rollingChainsByHistoryID[entry.id]
            rollingChainsByHistoryID[entry.id] = nil
            if let file = recoveryFilesByEntryID.removeValue(forKey: entry.id) {
                deleted.recoveryFiles[entry.id] = file
            }
        }
        forgetMomentFlags(of: gone.map(\.id))
        wordlessEntriesBySession = wordlessEntriesBySession.filter { !ids.contains($0.value) }
        lessons?.wereDeleted(Set(gone.map(\.id)))
        justDeleted = deleted
        endOfUndo?.cancel()
        endOfUndo = Task { [weak self] in
            try? await Task.sleep(for: JustDeleted.lasts)
            if !Task.isCancelled { self?.forgetDeleted() }
        }
    }

    private func cancelContinuingTake() {
        continuingHistoryEntryID = nil
        guard let session = continuingSessionID else { return }
        continuingSessionID = nil
        if cancelledContinuingSessions.count >= 8 { cancelledContinuingSessions.removeAll() }
        cancelledContinuingSessions.insert(session)
        controller?.cancel(session: session)
    }

    private func ownedRecoveryFiles(for dispositions: [RecordingDisposition]) throws -> [URL] {
        guard !dispositions.isEmpty else { return [] }
        let support = try paths.support()
        let folders = [
            support.appending(path: "Takes", directoryHint: .isDirectory),
            support.appending(path: "RecoveredAudio", directoryHint: .isDirectory),
        ]
        var seen: Set<String> = []
        var found: [URL] = []
        for folder in folders {
            let urls: [URL]
            do {
                urls = try FileManager.default.contentsOfDirectory(
                    at: folder, includingPropertiesForKeys: nil
                )
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                continue
            }
            for url in urls where dispositions.contains(where: { $0.owns(url) }) {
                if seen.insert(url.standardizedFileURL.path).inserted { found.append(url) }
            }
        }
        return found
    }

    /// Undo: everything that was deleted a moment ago stands in the list again.
    /// Returns what came back.
    @discardableResult
    func putBackDeleted() -> [HistoryEntry.ID] {
        guard let historyStore, let deleted = justDeleted else { return [] }
        let ids = deleted.entries.map(\.id)
        changeHistory { try historyStore.putBack(deleted.entries, extraFiles: deleted.laidAsideFiles) }
        // Undo can be pressed again when the disk refused.
        guard Set(ids).isSubset(of: history.map(\.id)) else { return [] }
        endOfUndo?.cancel()
        justDeleted = nil
        if !deleted.flags.isEmpty {
            momentFlagsByItemID.merge(deleted.flags) { now, _ in now }
            persistMomentFlags()
        }
        rollingChainsByHistoryID.merge(deleted.chains) { now, _ in now }
        recoveryFilesByEntryID.merge(deleted.recoveryFiles) { now, _ in now }
        for entry in deleted.entries { indexDictationInSpotlight(entry) }
        // Whatever else lies there came with it and has no entry.
        historyStore.forgetDeleted()
        return ids
    }

    /// The moment is over: their sound goes as well.
    func forgetDeleted() {
        guard let deleted = justDeleted else { return }
        endOfUndo?.cancel()
        justDeleted = nil
        historyStore?.forgetDeleted()
        if !deleted.recoveryFiles.isEmpty {
            deleted.recoveryFiles.values.forEach(retireRecoveryFile)
            refreshRecoveredRecordingCount()
        }
    }

    private func retireRecoveryFile(_ file: RecordingDisposition) {
        if recoveredFile === file { recoveredFile = nil }
        for index in unseenWaitingWords.takes.indices where unseenWaitingWords.takes[index].file === file {
            unseenWaitingWords.takes[index].file = nil
        }
        controller?.retryLanded(file)
        if file.state != .deleteRequested { file.requestDelete() }
    }

    private func retireRemovedRecoveryFiles() {
        guard !recoveryFilesByEntryID.isEmpty else { return }
        let current = Set(history.map(\.id))
        let removed = recoveryFilesByEntryID.keys.filter { !current.contains($0) }
        guard !removed.isEmpty else { return }
        for id in removed {
            if let file = recoveryFilesByEntryID.removeValue(forKey: id) {
                retireRecoveryFile(file)
            }
        }
        refreshRecoveredRecordingCount()
    }

    private(set) var isClearingHistory = false
    private var recoveryErasePending = false
    private var historyRemovalFailed = false
    var historyClearFailed: Bool {
        historyRemovalFailed || recoveryErasePending || historyErasePending || deletionProblems[.deleteAllHistory] != nil
    }

    /// Whether "Delete all" has anything to delete. The list can be empty
    /// while words wait in a copy of a damaged one, or in a take cut short.
    public var canClearHistory: Bool {
        historyClearFailed || !history.isEmpty || !pendingRecoveryDrafts.isEmpty
            || lastTakeText != nil || !unseenWaitingWords.takes.isEmpty || waitingWords != nil
            || !wordsKeptOnlyHere.isEmpty
            || justDeleted != nil || isRecoveryOperationActive
            || recoveredRecordingCount > 0 || controller?.hasStoppedTakes == true
            || historyStore?.holdsMoreThanItsList == true
            || learnsYourLipsSummary.hasAnyStoredSums || knowsYourMouth
            || voiceOfferState != VoiceOfferState()
            || threeMicDirectionStore?.hasStoredPrior == true
            || whisperOwnerPlaceStore?.hasStoredPlace == true
            || defaults.object(forKey: GameRunner.nextStoryPreferenceKey) != nil
            || defaults.object(forKey: Self.lastLanguageKey) != nil
    }

    public func clearHistory() {
        whisperOfferReadAgainSession = nil
        pendingWhisperReadAgainSession = nil
        cancelRetranscription()
        cancelVoiceOfferCheck()
        homeOffer = nil
        // Delete all leaves an open mic running and lets a stopped take deliver once.
        continuingHistoryEntryID = nil
        continuingSessionID = nil
        forgetPasteHistory()
        threeMicDirectionStore?.invalidateInMemory()
        whisperOwnerPlaceStore?.invalidateInMemory()
        threeMicProvider?.discardActiveRawAudio()
        forgetLastWhisper()
        controller?.discardWhisperOwnerAudio()
        let forgotLips = forgetLearnedLips(notifyOnFailure: false)
        defer { forgetRunningTake() }
        // Words of takes that were cancelled or cut off wait here for a rescue.
        // "Delete all" means them too, but not the take that is being said now.
        let drafts = historyRetention == .never ? nil : crashRecoveryDraftStore
        let open = controller?.takeBeingSaid?.rawValue
        let isDone = delete(
            files: (historyStore?.everyFile() ?? [])
                + [
                    voiceOfferStateStore?.fileURL,
                    threeMicDirectionStore?.fileURL,
                    whisperOwnerPlaceStore?.fileURL,
                    open == nil ? drafts?.indexURL : nil,
                ].compactMap(\.self),
            keys: [
                VoiceOfferStateStore.olderKey, GameRunner.nextStoryPreferenceKey, Self.lastLanguageKey,
                Self.historyWasDamagedKey,
            ],
            for: .deleteAllHistory
        ) {
            let list = Result { try historyStore?.deleteAll() }
            try drafts?.removeAll(except: open)
            try list.get()
        }
        if isDone {
            historyErasePending = false
            if deletionProblems[.forgetMyVoice] != .stuck {
                threeMicDirectionStore?.allowReloadAfterDeletionCleared()
                whisperOwnerPlaceStore?.allowReloadAfterDeletionCleared()
            }
        } else {
            threeMicDirectionStore?.invalidateInMemory(blockReload: true)
            whisperOwnerPlaceStore?.invalidateInMemory(blockReload: true)
        }
        voiceOfferState = VoiceOfferState()
        historyRemovalFailed = historyStore == nil || !isDone || !forgotLips
        let remaining = historyRemovalFailed && historyRetention != .never ? historyStore?.load() ?? [] : []
        let gone = DictationHistoryStore.gone(from: history, to: remaining)
        forgetMomentFlags(of: gone)
        forgetDeleted()
        if !recoveryFilesByEntryID.isEmpty {
            let retained = Array(recoveryFilesByEntryID.values)
            recoveryFilesByEntryID = [:]
            retained.forEach(retireRecoveryFile)
        }
        lessons?.wereDeleted(Set(gone))
        history = remaining
        if let controller { beginWithTheLastLanguage(controller) }
        if historyRemovalFailed {
            notify(DictationNotice(
                kind: .failure, topic: .setting, message: L10n.tr("Couldn’t delete your dictations."), reason: .storage
            ))
        }
        reloadPendingRecoveryDrafts()
        rollingChainsByHistoryID = [:]
        wordlessEntriesBySession = [:]
        shapedRambles = [:]
        translations = [:]
        shapeProblem = nil
    }

    // MARK: - Deleting what the person wants gone

    enum DeletionProblem: Equatable {
        /// Something is still there. The next start tries again.
        case stuck
        /// What lies there now is not what was meant, so all of it stayed.
        case unclear

        static func of(_ outcome: PendingDeletionRunner.Outcome) -> [DeletionScope: DeletionProblem] {
            Dictionary(uniqueKeysWithValues: outcome.stuck.subtracting(outcome.unclear).map { ($0, .stuck) }
                + outcome.unclear.map { ($0, .unclear) })
        }
    }

    /// Deletes for a button. What can't go now is noted for the next start.
    /// - Parameter also: what has a way of its own to be deleted.
    /// - Returns: whether all of it is gone.
    func delete(
        files: [URL], folders: [URL] = [], keys: [String] = [], for scope: DeletionScope, also: () throws -> Void
    ) -> Bool {
        keys.forEach(defaults.removeObject)
        let isDone = pendingDeletionStore.map {
            PendingDeletionRunner.execute(scope, files: files, folders: folders, store: $0, also: also)
        } ?? false
        deletionProblems[scope] = isDone ? nil : .stuck
        return isDone
    }

    func delete(files: [URL], folders: [URL], keys: [String], for scope: DeletionScope) -> Bool {
        delete(files: files, folders: folders, keys: keys, for: scope) {}
    }

    /// Tries once more to delete what `scope` has left, before anything new is
    /// learned there. Whether all of it is gone now.
    func finishDeletion(for scope: DeletionScope) -> Bool {
        guard let problem = deletionProblems[scope] else { return true }
        guard problem == .stuck, let pendingDeletionStore else { return false }
        deletionProblems[scope] = DeletionProblem.of(PendingDeletionRunner.finish([scope], store: pendingDeletionStore))[scope]
        let cleared = deletionProblems[scope] == nil
        if cleared,
           (scope == .forgetMyVoice || scope == .deleteAllHistory),
           deletionProblems[.forgetMyVoice] != .stuck,
           deletionProblems[.deleteAllHistory] != .stuck {
            threeMicDirectionStore?.allowReloadAfterDeletionCleared()
            whisperOwnerPlaceStore?.allowReloadAfterDeletionCleared()
        }
        return cleared
    }

    func tellOfDeletion(_ scope: DeletionScope) {
        guard let message = problem(of: scope) else { return }
        notify(DictationNotice(kind: .failure, topic: .setting, message: message, reason: .storage))
    }

    /// What the page says while something that should be gone is still there.
    func problem(of scope: DeletionScope) -> String? {
        guard let problem = deletionProblems[scope] else { return nil }
        if problem == .unclear {
            return L10n.mac("Something changed after you asked Ramble to delete it, so nothing was deleted. Please delete it again.")
        }
        return switch scope {
        case .forgetMyVoice:
            L10n.mac("Couldn’t delete your voice completely. Ramble will try again next time it starts.")
        case .forgetLips:
            L10n.mac("Couldn’t delete what Ramble learned about your lips. Ramble will try again next time it starts.")
        case .deleteAllHistory:
            L10n.tr("Couldn’t delete your dictations.")
        case .deletePersonalModel:
            L10n.mac("Couldn’t delete everything Ramble learned. Ramble will try again next time it starts.")
        }
    }

    func removeRecoveryDrafts(except open: UUID? = nil) {
        do { try crashRecoveryDraftStore?.removeAll(except: open) } catch { historyRemovalFailed = true }
    }

    private func invalidatePendingPaste() {
        recoveryGeneration &+= 1
        guard let pasteTask else {
            pressDuringRecovery = nil
            return
        }
        pasteTask.cancel()
        finishPaste(landed: false)
    }

    private func finishPaste(landed: Bool) {
        let press = pressDuringRecovery
        pressDuringRecovery = nil
        pasteTask = nil
        pastingEntryID = nil
        dictationState = .idle
        showUnseenWaitingWords()
        // Without the menu's icon the shortcut is the only way to the other words put off.
        if landed, !presence.showsMenuBarIcon, waitingWords == nil, let kept = wordsKeptOnlyHere.first {
            recoveredText = kept.words
            recoveredFromDeletedTake = kept.fromDeletedTake
        }
        // Every other ending says what happened, and the press goes
        // with it, as it does after a dictation.
        if landed, let press, hotkeyMonitor.isKeyDown {
            beginKeyTake { press.target }
            if let released = press.released { controller?.stop(releasedAt: released) }
        }
    }

    private func forgetPasteHistory() {
        editWatcher.cancel()
        unseenWaitingWords = UnseenWaitingWords()
        invalidatePendingPaste()
        controller?.releaseDeliveredWords()
        lastDictation = nil
        recoveredText = nil
        wordsKeptOnlyHere = []
        earlierTakes = []
    }

    /// A take that is said and not filed yet was said before the deletion, and
    /// so was one that only left its sound. One that is still being said goes
    /// on after it.
    private func forgetRunningTake() {
        guard let controller else { return }
        isClearingHistory = true
        controller.deleteTakesLeftForRecovery { [weak self] empty in
            guard let self else { return }
            isClearingHistory = false
            recoveryErasePending = !empty
            if empty { refreshRecoveredRecordingCount() }
        }
        isRunningTakeDeleted = controller.isRunningTakeDeleted
    }

    /// Put a stored transcript back on the clipboard: the words the page shows,
    /// shaped where the person had them shaped. Says whether it did.
    ///
    /// Host-only and concealed, exactly like every other copy this app makes: a
    /// transcript must not travel to another Mac through Universal Clipboard
    /// just because it came from a list rather than from a live dictation.
    @discardableResult
    public func copyHistoryEntry(_ entry: HistoryEntry) -> Bool {
        guard let current = history.first(where: { $0.id == entry.id }) else { return false }
        return copyWords(shownText(for: current))
    }

    @discardableResult
    func copyWords(_ words: String) -> Bool {
        do {
            try copyText(words)
            return true
        } catch {
            notify(DictationNotice(
                kind: .failure, topic: .notCopied, message: L10n.tr("Couldn't copy the dictation."), reason: .clipboard
            ))
            return false
        }
    }

    private func recordSuccessfulDictation(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        recoveredText = nil
    }

    // MARK: - The last take

    /// An earlier card can reappear when the following take lands.
    private var newerTakeLanded: Bool {
        restoredTake?.wasFollowed(by: lastDictation?.session) == true
    }

    public var lastTakeText: String? {
        guard let text = (newerTakeLanded ? nil : recoveredText) ?? lastDictation?.insertedText,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return text
    }

    /// The last take of this run. After a restart it is the newest one History
    /// has words for: an update must not empty the menu's Copy. What another
    /// voice said is not the person's last dictation.
    var lastWordsToCopy: String? {
        if let lastTakeText { return lastTakeText }
        return history.lazy.filter { $0.isOtherVoice != true }.map { self.activeText(for: $0) }.first {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// Put the last take on the clipboard.
    ///
    /// The text as it was inserted, not the raw words: this is the "I need that
    /// again" action, and what the person saw appear is what they mean.
    public func copyLastDictation() {
        guard let text = lastWordsToCopy else {
            notify(DictationNotice(kind: .info, topic: .nothingDictated, message: L10n.tr("Nothing dictated yet.")))
            return
        }
        copyMenuTake(text)
    }

    private func copyMenuTake(_ text: String) {
        if let waiting = waitingWords, !waiting.hasHistoryCopy,
           waiting.action != .retry, waiting.words == text {
            copyWaitingWords()
            return
        }
        do {
            try copyText(text)
            wordsKeptOnlyHere.removeAll { $0.words == text }
            if recoveredFromDeletedTake, text == recoveredText { recoveredText = nil }
            notify(DictationNotice(kind: .info, message: L10n.tr("Copied to this Mac only.")))
        } catch {
            notify(DictationNotice(
                kind: .failure, topic: .notCopied, message: L10n.tr("Couldn't copy the dictation."), reason: .clipboard
            ))
        }
    }

    // MARK: - The menu's takes

    /// The newest takes this run inserted, newest first: the menu's first
    /// rows. The first is the last take, the one the chord pastes.
    var menuTakes: [String] {
        var takes: [String] = []
        func add(_ text: String?) {
            guard let text, takes.count < MenuSections.retainedTakeLimit else { return }
            let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !words.isEmpty,
                  !takes.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines) == words })
            else { return }
            takes.append(text)
        }
        add(lastTakeText)
        // While words wait, the take before them is still in the last slot, or the
        // one after them, and then the shortcut doesn't paste the ones that wait.
        if recoveredText != nil { add(newerTakeLanded ? recoveredText : lastDictation?.insertedText) }
        wordsKeptOnlyHere.forEach { add($0.words) }
        earlierTakes.forEach { add($0.insertedText) }
        return takes
    }

    /// Which of `menuTakes` has the menu's row: the words that wait, or those that are nowhere else.
    var menuTake: Int? {
        let takes = menuTakes.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        return [waitingWords?.words, wordsKeptOnlyHere.first?.words].lazy.compactMap { words in
            words.flatMap { takes.firstIndex(of: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }.first
    }

    /// Paste one of the menu's takes into the app in front.
    func pasteTake(at index: Int) {
        guard index > 0 else {
            pasteLastTake()
            return
        }
        let takes = menuTakes
        guard takes.indices.contains(index), dictationState == .idle, !isRecoveryOperationActive else { return }
        // Words that never landed settle their card and their recording, as its own button does.
        paste(takes[index], isLastTake: takes[index] == recoveredText)
    }

    /// Put one of the menu's takes on the clipboard: Option-click.
    func copyTake(at index: Int) {
        let takes = menuTakes
        guard takes.indices.contains(index) else { return }
        copyMenuTake(takes[index])
    }

    /// A take that stops being the last one stays on the menu, while History
    /// keeps its entry. One History never took is not kept: nothing would
    /// ever remove it.
    private func rememberAsEarlierTake(_ take: LastDictation?) {
        guard let take, take.historyEntryID != nil,
              !take.insertedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return }
        earlierTakes.removeAll { $0.historyEntryID == take.historyEntryID }
        earlierTakes.insert(take, at: 0)
        earlierTakes = Array(earlierTakes.prefix(MenuSections.retainedTakeLimit - 1))
    }

    /// Paste the last take from the shortcut or the menu's first row.
    ///
    /// Protected typing does not change this. A paste lands while it is on,
    /// so it is always tried; only one that nobody read turns into a copy,
    /// and that is the block's business, not this function's.
    public func pasteLastTake() {
        guard dictationState == .idle, !isRecoveryOperationActive else { return }
        guard let words = lastTakeText else {
            notify(DictationNotice(kind: .info, topic: .nothingDictated, message: L10n.tr("Nothing dictated yet.")))
            return
        }
        paste(words, isLastTake: !newerTakeLanded)
    }

    /// The copy of the block and of Home's card: put the words they show on this Mac's
    /// clipboard and fade the block away calmly once the person has had a moment to see it.
    func copyWaitingWords() {
        guard let waiting = waitingWords else { return }
        do {
            try copyText(waiting.words)
        } catch {
            notify(DictationNotice(
                kind: .failure, topic: .notCopied, message: L10n.tr("Couldn't copy the dictation."), reason: .clipboard
            ))
            return
        }
        wordsKeptOnlyHere.removeAll { $0.words == waiting.words }
        if unseenWaitingWords.hasUnsaved {
            waitingWords = nil
            showUnseenWaitingWords()
            return
        }
        var copied = waiting
        copied.isCopied = true
        copied.copiedByUser = true
        if waiting.fromDeletedTake {
            // Taken once: leave no second copy behind Paste Last or the menu.
            recoveredText = nil
        }
        waitingWords = copied
        scheduleCopiedDismissal(after: copiedDismissDelay)
    }

    /// A single failed paste can go straight to this Mac's clipboard.
    /// When several unsaved takes wait, let the person take each in turn.
    private func wordsWait(
        _ words: String,
        failure: TextInsertionError?,
        isAnswer: Bool = false,
        mayBeThere: Bool = false,
        keptNowhereElse: Bool? = nil,
        inRamble: Bool = false
    ) {
        let cause = mayBeThere ? .mayBeThere : WaitingWords.Cause(
            failure, protectedBy: typingProtection().holder, inRamble: inRamble, takes: rambleStats.totalTakes
        )
        let fromDeletedTake = keptNowhereElse == nil
            ? (waitingWords?.fromDeletedTake
                ?? (recoveredText == words
                    ? recoveredFromDeletedTake
                    : wordsKeptOnlyHere.contains { $0.words == words && $0.fromDeletedTake }))
            : isRunningTakeDeleted
        if recoveredText != words || (keptNowhereElse == nil && pastingEntryID != recoveredEntryID) {
            recoveredText = words
            recoveredEntryID = pastingEntryID
        }
        recoveredFromDeletedTake = fromDeletedTake
        // A retry after dismissal can outlive this take's deletion flag.
        // A fresh failure still knows whether we skipped the archive.
        let omitted = keptNowhereElse == nil
            ? waitingWords?.omittedFromHistory ?? (recoveredEntryID == nil)
            : fromDeletedTake || historyRetention == .never
        isWaitingHovered = false
        var waiting = WaitingWords(
            words: words,
            cause: isAnswer ? .notPasted : cause,
            isAnswer: isAnswer,
            // A paste tried again changes the reason, not where the words are.
            isKeptNowhereElse: keptNowhereElse ?? waitingWords?.isKeptNowhereElse ?? false,
            omittedFromHistory: omitted,
            fromDeletedTake: fromDeletedTake,
            isCovered: coverHistoryText
        )
        if keptNowhereElse != nil, queueIfNeeded(waiting) { return }
        // A failed retry must not replace the words the person just copied.
        if !isAnswer, failure != .clipboardWriteFailed, !fromDeletedTake,
           waiting.hasHistoryCopy || restoredTake == nil {
            do {
                try copyText(words)
                waiting.isCopied = true
                wordsKeptOnlyHere.removeAll { $0.words == words }
            } catch {
                // The block still offers the words.
            }
        }
        showWaiting(waiting)
    }

    private func queueIfNeeded(_ waiting: WaitingWords) -> Bool {
        guard unseenWaitingWords.hasUnsaved || (isTakeWaiting && !waiting.hasHistoryCopy) else { return false }
        unseenWaitingWords.keep((waiting, recoveredFile, takeSaveNotice))
        return true
    }

    private func showWaiting(_ waiting: WaitingWords) {
        waitingWords = waiting
        if waiting.leavesByItself { scheduleCopiedDismissal(after: copiedDismissDelay) }
    }

    /// Once the microphone is free, offer the oldest words that have no other home, or say once
    /// that a paste failed while the next dictation ran.
    private func showUnseenWaitingWords() {
        guard dictationState == .idle, !isTakeWaiting else { return }
        guard let unseen = unseenWaitingWords.next(blockIsFree: waitingWords == nil) else { return }
        recoveredText = unseen.waiting.action == .retry ? nil : unseen.waiting.words
        restoredTake = unseen.take
        recoveredEntryID = unseen.take?.entryID
        recoveredFile = unseen.file
        recoveredFromDeletedTake = unseen.waiting.fromDeletedTake
        showWaiting(unseen.waiting)
    }

    private func scheduleCopiedDismissal(after delay: Duration) {
        copiedDismissal?.cancel()
        guard waitingWords?.leavesByItself == true, !isWaitingHovered else {
            copiedDismissal = nil
            return
        }
        copiedDismissal = Task { [weak self, generation = recoveryGeneration] in
            try? await Task.sleep(for: delay)
            guard let self, generation == self.recoveryGeneration, !Task.isCancelled, !self.isWaitingHovered,
                  self.waitingWords?.leavesByItself == true
            else { return }
            self.waitingWords = nil
            self.showUnseenWaitingWords()
        }
    }

    /// Pause auto-dismiss while the pointer rests on the copied card, and
    /// resume with a gentle tail when it leaves.
    public func setWaitingHovered(_ hovered: Bool) {
        guard isWaitingHovered != hovered else { return }
        isWaitingHovered = hovered
        guard waitingWords?.leavesByItself == true else { return }
        if hovered {
            copiedDismissal?.cancel()
            copiedDismissal = nil
        } else {
            scheduleCopiedDismissal(after: copiedHoverResumeDelay)
        }
    }

    /// A tap of the dictation key, or a click on the block's first button.
    public func performWaitingAction() {
        guard let waiting = waitingWords, !waiting.isCopied else { return }
        switch waiting.action {
        case .copy: copyWaitingWords()
        case .paste:
            guard dictationState == .idle, !isRecoveryOperationActive else { return }
            paste(waiting.words)
        case .retry: retryRecoveredText()
        }
    }

    /// Delete All can leave a failed paste waiting without a History entry.
    public func keepWaitingWordsForLater() {
        guard let waiting = waitingWords else { return }
        defer { showUnseenWaitingWords() }
        copiedDismissal?.cancel()
        copiedDismissal = nil
        isWaitingHovered = false
        waitingWords = nil
        if waiting.action == .retry { return }
        guard !waiting.isCopied else { return }
        let saved = waiting.hasHistoryCopy
        if !saved {
            wordsKeptOnlyHere.removeAll { $0.words == waiting.words }
            wordsKeptOnlyHere.insert((waiting.words, waiting.fromDeletedTake), at: 0)
            guard !unseenWaitingWords.hasUnsaved else { return }
            // Without the menu's icon only the shortcut is left. It pastes them then, not the newer take.
            if !presence.showsMenuBarIcon, recoveredText == waiting.words { restoredTake = nil }
        }
        // The shortcut pastes the newest take, and that can be another one.
        let chord = newerTakeLanded ? nil : lastTakeShortcut?.displayString
        if !saved, chord == nil, !presence.showsMenuBarIcon {
            notify(DictationNotice(kind: .warning, topic: .notSaved, message: L10n.mac("This dictation couldn’t be saved.")))
            return
        }
        waitingPresenter?.showOutcome(.kept(inHistory: saved, chord: chord))
    }

    /// While protected words wait, notice the moment typing works again: the
    /// key's job changes from copy to paste, and the block says so.
    private func watchTypingProtection() {
        typingProtectionWatch?.cancel()
        typingProtectionWatch = nil
        guard let waiting = waitingWords, !waiting.isCopied,
              case .typingProtected = waiting.cause
        else { return }
        let interval = typingProtectionPollInterval
        typingProtectionWatch = Task { [weak self, generation = recoveryGeneration] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard let self, generation == self.recoveryGeneration, !Task.isCancelled else { return }
                guard !self.typingProtection().isOn else { continue }
                self.waitingWords?.cause = .typingWorksAgain
                return
            }
        }
    }

    // MARK: Key presses over waiting words

    private func keyWentDownOverWaitingWords() {
        // Nothing left to press here: the key dictates again.
        guard waitingWords?.keyActs != false else {
            beginKeyTake()
            return
        }
        waitingKeyHold?.cancel()
        waitingPresenter?.setKeyDown(true)
        let limit = waitingTapLimit
        let target = targetApplicationSnapshot()
        waitingKeyHold = Task { [weak self, generation = recoveryGeneration] in
            try? await Task.sleep(for: limit)
            guard let self, generation == self.recoveryGeneration, !Task.isCancelled else { return }
            self.waitingPresenter?.setKeyDown(false)
            // A physical release may still be on its way to the tap action.
            guard self.hotkeyMonitor.isKeyDown else { return }
            self.waitingKeyHold = nil
            // Preparing the new take puts aside any words that still need the block.
            self.beginKeyTake { target }
        }
    }

    /// The key came up, or was tapped twice, before a hold began: a tap.
    private func keyCameUpOverWaitingWords() {
        endWaitingKeyHold()
        guard waitingWords?.keyActs == true else { return }
        performWaitingAction()
    }

    private func endWaitingKeyHold() {
        waitingKeyHold?.cancel()
        waitingKeyHold = nil
        waitingPresenter?.setKeyDown(false)
    }

    // MARK: - Recovering a failed insertion

    /// Insert Last Dictation, as it was called: the same paste.
    public func retryRecoveredText() {
        if let waiting = waitingWords, waiting.action == .retry {
            guard dictationState == .idle, !isRecoveryOperationActive else { return }
            guard let selected = focusedFieldReader.selectedText(), !selected.isEmpty else {
                notify(DictationNotice(kind: .info, topic: .nothingSelected, message: L10n.tr("Nothing to process.")))
                return
            }
            paste(waiting.words, editing: selected)
            return
        }
        guard let recoveredText, dictationState == .idle, !isRecoveryOperationActive else { return }
        paste(recoveredText, isLastTake: true)
    }

    /// A menu replay or a newer insertion leaves the other take's card alone.
    private func paste(_ original: String, isLastTake: Bool = true, editing selection: String? = nil) {
        guard sessionIsAvailable else { return }
        // The destination is maintained ahead of the click. Querying
        // NSWorkspace synchronously here can wedge MainActor and permanently
        // lock both the paste and the dictation hotkey.
        let target = targetApplicationSnapshot()
        let wereWaiting = isLastTake && waitingWords != nil
        let neverLanded = isLastTake && (recoveredText != nil || selection != nil)
        let waitingFile = neverLanded ? recoveredFile : nil
        let fromDeletedTake = (isLastTake && (waitingWords?.fromDeletedTake == true || recoveredFromDeletedTake))
            || wordsKeptOnlyHere.contains { $0.words == original && $0.fromDeletedTake }
        pastingEntryID = neverLanded ? recoveredEntryID
            : ([lastDictation].compactMap { $0 } + earlierTakes).first { $0.insertedText == original }?.historyEntryID
        dictationState = .inserting
        pasteTask = Task { [weak self, generation = recoveryGeneration] in
            guard let self else { return }
            var landed = false
            defer {
                // Deletion already ended this operation. A new one may own the UI.
                if generation == self.recoveryGeneration { self.finishPaste(landed: landed) }
            }
            guard generation == recoveryGeneration, !Task.isCancelled else { return }
            let words: String
            if let selection {
                guard let revision = try? await intelligence.rewrite(text: selection, instruction: original),
                      generation == recoveryGeneration, waitingWords?.action == .retry,
                      DictationController.isRevision(revision, of: original),
                      targetApplicationSnapshot() == target, focusedFieldReader.selectedText() == selection else { return }
                words = revision
                recoveredText = revision
                recoveredEntryID = pastingEntryID
            } else {
                words = original
            }
            let text = ParagraphBreaks.fit(words, to: PromptModePolicy().mode(for: target))
            @MainActor func waitAgain(_ failure: TextInsertionError?, mayBeThere: Bool = false) {
                if !isLastTake, self.waitingWords?.hasHistoryCopy == false { return }
                self.wordsWait(words, failure: failure, mayBeThere: mayBeThere)
            }
            do {
                let inserter = inserter
                let deadline = recoveryInsertionDeadline + inserter.extraTime(for: text, into: target)
                try await withTranscriptionDeadline(deadline) { [weak self] in
                    guard await self?.recoveryGeneration == generation else { throw CancellationError() }
                    try Task.checkCancellation()
                    try await inserter.insert(text, into: target)
                }
                guard generation == recoveryGeneration else { return }
                landed = true
                wordsKeptOnlyHere.removeAll { $0.words == original }
                if let waitingFile {
                    self.controller?.retryLanded(waitingFile)
                    if self.recoveredFile === waitingFile { self.recoveredFile = nil }
                    self.recoveryFilesByEntryID = self.recoveryFilesByEntryID.filter { $0.value !== waitingFile }
                }
                if neverLanded {
                    if self.newerTakeLanded || fromDeletedTake {
                        self.recoveredText = nil
                    } else {
                        // Keep the previous take in the menu, out of correction learning.
                        self.rememberAsEarlierTake(self.lastDictation)
                        self.lastDictation = nil
                    }
                }
                if isLastTake { self.waitingWords = nil }
                if wereWaiting {
                    self.waitingPresenter?.showOutcome(.pasted(into: target?.localizedName))
                }
            } catch is TranscriptionTimeout {
                guard generation == recoveryGeneration else { return }
                lastNotice = DictationNotice(
                    kind: .warning, topic: .mayBeThere, recoverableText: words, reason: .pasteFailed
                )
                waitAgain(nil, mayBeThere: true)
            } catch TextInsertionError.clipboardRestoreFailed {
                guard generation == recoveryGeneration else { return }
                // Nothing was pasted and what the person had copied is gone:
                // both are theirs to know, and the block cannot say the second.
                tellThatTheClipboardIsLost(.pasteClipboardFailed)
                waitAgain(.clipboardRestoreFailed)
            } catch {
                guard generation == recoveryGeneration else { return }
                lastNotice = DictationNotice(
                    kind: .warning,
                    topic: .notPasted,
                    recoverableText: words,
                    reason: (error as? TextInsertionError)?.failureReason ?? .pasteFailed,
                    insertionFailure: error as? TextInsertionError
                )
                waitAgain(error as? TextInsertionError)
            }
        }
    }


    /// Subscribe to what is happening to the computer outside of us.
    private func observeSystemEvents() {
        // Invalidate gestures inside the notification. A queued task could
        // otherwise wake behind the hold timer or a successful paste.
        func onMain(
            _ center: NotificationCenter, _ name: Notification.Name,
            _ handle: @escaping @MainActor @Sendable (AppState) -> Void
        ) {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { handle(self) } }
            }
            systemObservers.append((center, token))
        }
        onMain(workspaceNotifications, NSWorkspace.willSleepNotification) { $0.handleSleep() }
        onMain(workspaceNotifications, NSWorkspace.didWakeNotification) { $0.handleWake() }
        // Hands-free dictation can continue with just the displays asleep, but without a camera
        // (`cameraMayOpen`). Before the next press is heard, like everything here.
        onMain(workspaceNotifications, NSWorkspace.screensDidSleepNotification) {
            $0.audience.displaysAreAsleep = true
            $0.stopScreenPreview?()
            $0.cancelLipCameraCapture()
        }
        onMain(workspaceNotifications, NSWorkspace.screensDidWakeNotification) {
            $0.audience.displaysAreAsleep = false
        }
        onMain(workspaceNotifications, NSWorkspace.sessionDidResignActiveNotification) {
            $0.audience.anotherPersonIsLoggedIn = true
            $0.handleSessionLock()
        }
        onMain(workspaceNotifications, NSWorkspace.sessionDidBecomeActiveNotification) {
            $0.audience.anotherPersonIsLoggedIn = false
            $0.audience.displaysAreAsleep = false
            $0.applyDictationKeys()
        }
        onMain(keyboardNotifications, Notification.Name("com.apple.screenIsLocked")) {
            $0.screenIsLocked = true
            $0.handleSessionLock()
        }
        onMain(keyboardNotifications, Notification.Name("com.apple.screenIsUnlocked")) {
            $0.screenIsLocked = false
            // Whoever unlocks it sees it, whether or not the displays said so.
            $0.audience.displaysAreAsleep = false
            $0.applyDictationKeys()
        }
        observe(notifications, NSApplication.didBecomeActiveNotification) {
            $0.handleApplicationBecameActive()
        }
        // Closing Ramble's own window halts any running game and forgets its sound.
        let closeToken = notifications.addObserver(
            forName: NSWindow.willCloseNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            // Read out here, so nothing of the notification crosses over.
            let closing = notification.object as? NSWindow
            MainActor.assumeIsolated {
                let windowID = closing?.identifier?.rawValue
                guard WindowRaiser.matches(windowIdentifier: windowID, sceneID: RambleWindow.windowID) else {
                    return
                }
                self?.gameRunner?.leave()
            }
        }
        systemObservers.append((notifications, closeToken))
        // A take is in the language of the keyboard, so a switch of keyboards
        // is a switch of models; see `HebrewModelRule`.
        for name in KeyboardLanguages.changes {
            observe(keyboardNotifications, name) { state in
                state.publishLanguages()
                Task { await state.refreshModelState() }
            }
        }
        // When `openramble dictionary` updates UserDefaults from a terminal or
        // AI plugin, reload immediately so live dictation picks up new terms.
        observe(keyboardNotifications, .said(LocalNotice.dictionaryChanged)) { state in
            state.reloadDictionaryFromStore()
        }
        let questionToken = keyboardNotifications.addObserver(
            forName: .said(LocalNotice.question), object: nil, queue: nil
        ) { [weak self] notification in
            let id = notification.object as? String
            Task { @MainActor in self?.hearQuestion(id) }
        }
        systemObservers.append((keyboardNotifications, questionToken))
        beginHearingQuestions()
        // Local `openramble listen` starts a hands-free take over Darwin
        // DistributedNotificationCenter (zero sockets).
        let listenToken = keyboardNotifications.addObserver(
            forName: .said(LocalNotice.listenRequest),
            object: nil,
            queue: nil
        ) { [weak self] notification in
            let requestID = notification.object as? String
            Task { @MainActor in
                self?.handleRemoteListenRequest(requestID: requestID)
            }
        }
        systemObservers.append((keyboardNotifications, listenToken))
    }

    private func postListenOutcome(_ outcome: LocalNotice.ListenOutcome, for requestID: String) {
        let name = Notification.Name.said(LocalNotice.listenCompleted)
        let payload = LocalNotice.encodeListenOutcome(outcome, for: requestID)
        if let distributed = keyboardNotifications as? DistributedNotificationCenter {
            distributed.postNotificationName(name, object: payload, userInfo: nil, deliverImmediately: true)
        } else {
            keyboardNotifications.post(name: name, object: payload, userInfo: nil)
        }
    }

    private func handleRemoteListenRequest(requestID: String? = nil) {
        guard dictationState == .idle,
              !isRecoveryOperationActive,
              waitingWords == nil,
              explainIfNotReady()
        else {
            if let requestID, !requestID.isEmpty { postListenOutcome(.refused, for: requestID) }
            return
        }
        syncStreamLongTakes()
        controller?.begin(
            handsFree: true,
            isEnabled: isDictationReady,
            isModelReady: modelState.isReady
        )
        if let requestID, !requestID.isEmpty {
            if let session = controller?.currentSessionID, dictationState != .idle {
                activeListenRequestID = requestID
                activeListenSession = session
            } else {
                postListenOutcome(.refused, for: requestID)
            }
        }
    }

    private func handleApplicationBecameActive() {
        let wasWaitingForSettings = accessibilityState == .waitingForSettings
        refreshPermissions()
        // Back without the grant. Nothing to relaunch: the grant is read live
        // and the window comes back by itself once it is on. A relaunch here
        // used to throw away the model download in progress. What is left is
        // the rare stale system entry, so "Already on? Repair" appears now.
        if wasWaitingForSettings, !accessibilityGranted, !accessibilityReturnedWithoutGrant {
            accessibilityReturnedWithoutGrant = true
        }
        if isScreenRecordingSetupPresented {
            // Returning from Privacy & Security is the only reliable signal
            // that the person may have changed a capture grant. Re-read the
            // live states once, then let the panel's retry keep the flow
            // explicit instead of starting a recording behind their back.
            retryScreenRecordingSetup()
        } else if lipReadingBuildEnabled && has(.lips) {
            refreshScreenRecordingPermissions()
        }
        // Coming back to the app is a cheap hint that dictation is near.
        rewarmEngineIfCold(trigger: .appActivation)
    }

    private func observe(
        _ center: NotificationCenter,
        _ name: Notification.Name,
        handler: @escaping @MainActor (AppState) -> Void
    ) {
        let token = center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
            // Changing the audio device comes from the audio engine thread, sleep -
            // from main. A general transition to the main thread is cheaper than parsing,
            // where exactly we were called from.
            Task { @MainActor in
                guard let self else { return }
                handler(self)
            }
        }
        systemObservers.append((center, token))
    }

    private var macIsAsleep = false
    private var screenIsLocked = false
    private static var screenIsLockedNow: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    var sessionIsAvailable: Bool {
        !macIsAsleep && !screenIsLocked && !audience.anotherPersonIsLoggedIn
    }

    /// Nobody sits in front of a Mac that shows nothing, and a press that waited in line may begin
    /// a take there all the same.
    var cameraMayOpen: Bool { sessionIsAvailable && !audience.displaysAreAsleep }

    /// The setup picture has a separate session. Do not wait for SwiftUI to
    /// redraw a sleeping display before stopping it.
    @ObservationIgnored var stopScreenPreview: (@MainActor () -> Void)?
    private var screenPreviewFailed = false
    var screenPreviewIsLive: Bool {
        !screenPreviewFailed && isScreenRecordingSetupPresented && meetingState == .idle && screenRecordingOptions.cameraEnabled
            && screenCameraPermission == .granted && cameraMayOpen
    }

    func screenPreviewUnavailable() {
        guard screenPreviewIsLive else { return }
        screenPreviewFailed = true
        notify(DictationNotice(kind: .warning, topic: .recordingTrouble, message: L10n.tr("Camera preview unavailable")))
    }

    private func handleSessionLock() {
        stopScreenPreview?()
        controller?.stopForSessionLock()
        if pasteTask != nil { invalidatePendingPaste() }
        forgetKeyGestures()
        gameRunner?.interrupt()
        stopVoiceLockTeaching()
        cancelLipCameraCapture()
        MicrophoneCapture.letThreeMicrophonesGo()
    }

    private func forgetKeyGestures() {
        leaveQuestionUnderKey()
        endWaitingKeyHold()
        pressDuringRecovery = nil
        firstTapDestination = nil
        pendingGamePress = nil
        hotkeyMonitor.stop()
        hotkeyMonitor.isHandsFreeActive = false
        spacebarPauseInterceptor.setActive(false)
        hardwareTriggers.stopMonitoring()
    }

    /// The computer goes to sleep.
    ///
    /// The release of a key that happened in a dream will not reach us: the system does not
    /// sends events to a sleeping machine. Without stopping, the session would remain in
    /// “listening” forever - with the microphone on and the indicator on
    /// records, and the only way out of this would be through Escape.
    private func handleSleep() {
        macIsAsleep = true
        stopScreenPreview?()
        forgetKeyGestures()
        gameRunner?.interrupt()
        stopVoiceLockTeaching()
        cancelLipCameraCapture()
        MicrophoneCapture.letThreeMicrophonesGo()
        diagnostics.record(.systemSleeping)
        switch dictationState {
        case .listening:
            stopRecordingForSleep()
        case .preparing:
            // The microphone may have heard words before it said that it is
            // open, so this is a stop and no cancel. A lock may have released
            // the key already: that stop collects them.
            if controller?.takeBeingSaid != nil || controller?.isNextTakeOpen == true { stopRecordingForSleep() }
        case .transcribing, .inserting:
            // The next take may be open already, with nobody left to end it.
            if controller?.isNextTakeOpen == true { stopRecordingForSleep() }
        case .idle:
            break
        }
    }

    /// The Mac went to sleep, or its disk took nothing more: what was said until then is written.
    private static func stoppedEarly(_ message: String) -> DictationNotice {
        DictationNotice(kind: .warning, topic: .stoppedEarly, message: message)
    }

    /// What was said before bed has already been written down. Let's recognize it and not throw it away.
    private func stopRecordingForSleep() {
        controller?.stopEarly(saying: Self.stoppedEarly(L10n.mac("Recording stopped early. Check the text.")))
    }

    /// The computer woke up.
    ///
    /// The key was released during sleep, but there was no event about it:
    /// the monitor still considers it clamped and will swallow the next press.
    /// Restarting tracking is the only thing that erases the memory of the started gesture.
    private func handleWake() {
        forgetKeyGestures()
        // A wake without a matching sleep still reset the monitor. There
        // can be no future release for a gesture it no longer knows about.
        if !macIsAsleep, dictationState == .listening || dictationState == .preparing || controller?.isNextTakeOpen == true {
            stopRecordingForSleep()
        }
        macIsAsleep = false
        diagnostics.record(.systemWoke)
        quieterSoundController.macWoke()
        lastTakeShortcutMonitor?.stop()
        recordingShortcutMonitor?.stop()
        screenRecordingShortcutMonitor?.stop()
        editSelectionShortcutMonitor?.stop()
        momentFlagShortcutMonitor?.stop()
        // Whoever woke the Mac is there, whether or not the displays said so.
        audience.displaysAreAsleep = false
        refreshPermissions()
        revalidateEngineAfterWake()
        // A network that went away closed the door to the other devices.
        devices?.tell(.start)
    }

    /// Whether an engine recycle is already underway — one wedge, one cure.
    @ObservationIgnored private var isRecyclingEngine = false

    /// Run one second of silence through the engine to pull its weights back
    /// onto the Neural Engine. The measured stakes: 0.13 s warm, 16.06 s
    /// after eviction. A hung ping means the engine is wedged on a dead
    /// system service — recycle it.
    private func pingEngine(deadline: Duration) {
        guard let transcriber else { return }
        Task { [weak self] in
            do {
                _ = try await withTranscriptionDeadline(deadline) {
                    try await transcriber.warmUpInference()
                }
            } catch {
                await MainActor.run { [weak self] in self?.recycleWedgedEngine() }
            }
        }
    }

    /// The take in progress: the disk counter at key-down, and how long the
    /// engine had rested. Read back when the take reports its speed.
    @ObservationIgnored private var takePaging: TakePaging?

    /// Internal, not private: the residency pin drives the exact press hook.
    func warmEngineUnderVoice() {
        guard let transcriber, !isRecyclingEngine else { return }
        // Residency gave the memory back: the listening take starts the FULL
        // reload — weights — in parallel with the recording. The
        // single-flight transcriber coalesces this with the transcription
        // path's own prepare, and the preparation UI narrates honestly if
        // the reload outlasts the speech.
        guard isEngineReady else {
            rewarmEngineIfCold(trigger: .listening)
            return
        }
        // A ready engine needs nothing further. There used to be a "ping" here
        // — a full inference over a second of silence, on every key press,
        // which the real dictation then waited for. That made every dictation
        // two inferences where Handy does one, and its cost was invisible: the
        // ping's own duration was discarded, and the waiting sat inside the
        // reported `recognition` but outside the reported `engine`. It is also
        // why the engine number never passed ~1.07 s while the gap reached
        // 13.74 s — the sacrificial first run paid whatever the second would
        // have.
        //
        // Its stated reason was Core ML weights not materialising every
        // prediction path. There is no Core ML in this app; that engine was
        // removed. The comment outlived the runtime it described.
        //
        // One exception, and it is not about compute. After three idle
        // minutes the Metal runtime stops holding the weights resident, and on
        // a Mac short of memory they go to swap. The take's own run then reads
        // them back after key-up — 365–819 MB and 1.4–7.1 s on 23 October,
        // against 0.24 s resident. Started here instead, the same read happens
        // while the person is still speaking, and the take waits behind it
        // only for whatever is left. Its cost is logged, because the last
        // warm-up here hid its cost.
        Task.detached(priority: .utility) { [weak self, transcriber] in
            let idle = await transcriber.idleDuration
            await MainActor.run { self?.takePaging?.engineIdle = idle }
            guard LocalTranscriber.shouldWarmUnderVoice(afterIdle: idle), let idle else {
                // 14 s after the last take a Mac short of memory had dropped the file again.
                return transcriber.readAheadImmediately()
            }
            let started = ContinuousClock.now
            do {
                try await transcriber.warmUpInference()
                engineLog.notice(
                    "engine idle warm-up idle=\(Int(idle.components.seconds))s took=\(started.duration(to: .now).appSeconds, format: .fixed(precision: 2))s"
                )
            } catch {
                // The take's own run and deadline own any failure from here.
                engineLog.notice("engine idle warm-up abandoned idle=\(Int(idle.components.seconds))s")
            }
        }
    }

    /// Release the engine before the process exits.
    ///
    /// The inference runtime destroys its Metal device from a static
    /// destructor at `exit()`. If the model is still loaded when that runs, the
    /// device is torn down with live buffers under it and the runtime aborts —
    /// so a quit that should be silent produces a crash report instead, every
    /// time, on a Mac that was working perfectly.
    ///
    /// Unloading here is also simply correct: nearly a gigabyte goes back to
    /// the system at the moment the person asked the app to go away. The wait
    /// is bounded because quitting must not hang on a wedged engine; a killed
    /// process at least fails the same way it does today rather than aborting.
    public func releaseEngineBeforeTermination(timeout: Duration = .seconds(3)) {
        gameRunner?.leave()
        // An import under way stays marked as unfinished and is taken up at
        // the next launch. Its engine holds a model too, and ggml aborts at
        // exit over a model still loaded.
        importer?.stop()
        guard transcriber != nil || importRecognizer != nil else { return }
        let done = DispatchSemaphore(value: 0)
        Task.detached { [transcriber, importRecognizer] in
            await transcriber?.unload()
            await importRecognizer?.unload()
            done.signal()
        }
        _ = done.wait(timeout: .now() + .milliseconds(Int(timeout.components.seconds * 1000)))
    }

    /// Show the support folder in Finder.
    ///
    /// Kept recordings, downloaded models — everything the app writes lives
    /// here. The failure notice points at this button, so a preserved take
    /// is never a file the person can't find without a terminal.
    func revealSupportFolder() {
        do {
            let support = try paths.support()
            NSWorkspace.shared.activateFileViewerSelecting([support])
        } catch {
            // Application Support failing to materialize is a disk-level
            // event; the click must still not pass silently.
            NSSound.beep()
        }
    }

    // MARK: - Engine residency (automatic, zero settings)

    /// True while an engine that was deliberately given back should stay cold.
    ///
    /// A residency eviction or an idle unload is a decision, not a failure: the
    /// comeback belongs to the next key press. The standing preparation rule
    /// must respect that, or the app would immediately reload what it just
    /// released. Setup never sets this, because during setup the person is
    /// waiting for the engine rather than resting from it.
    @ObservationIgnored private var shouldStayUnloadedUntilUse = false

    /// How long the engine stays loaded after the last dictation: an hour,
    /// for everyone, with no setting.
    ///
    /// It holds about 1 GB for that hour, which an 8 GB Mac carries too, and
    /// nothing gives it back earlier: there is no memory-pressure eviction.
    /// Five minutes made a third of a week's key presses cold (106 of 303);
    /// the gaps in that same week project about one in ten for an hour. A
    /// cold take still keeps its words: the reload starts once it is
    /// listening and runs under the voice.
    static let engineIdleUnloadDelay: Duration = .seconds(60 * 60)

    /// One pending idle-unload timer at most; any dictation activity replaces
    /// it through the state-change hook.
    @ObservationIgnored private var idleUnloadTask: Task<Void, Never>?

    /// Stop the countdown as soon as work is requested. Starting a recording
    /// does a small amount of filesystem setup before it can publish
    /// `meetingState = .starting`; that setup must not leave a short test (or a
    /// real wake-up) window in which the engine can be reclaimed underneath it.
    private func cancelIdleUnload() {
        idleUnloadTask?.cancel()
        idleUnloadTask = nil
    }

    private func rescheduleIdleUnload() {
        cancelIdleUnload()
        guard dictationState == .idle,
              // A recording is not idleness either, and neither is a queue
              // still decoding one that just ended: unloading here would
              // reload 0.3 s later for the next segment, forever.
              meetingState == .idle,
              transcriptions.isEmpty,
              isEngineReady,
              // Setup is not idleness: the person is granting permissions, not
              // resting from dictation, and the try-out is a minute away. The
              // engine stays so that first dictation is instant. Nothing
              // depends on this any more — the setup screen no longer waits
              // for a loaded engine, and a resting one is woken by the same
              // key press as everywhere else — so it is a courtesy, not a
              // guard.
              hasCompletedOnboarding
        else { return }
        // The override shortens the countdown for tests.
        let delay = idleUnloadDelayOverride ?? Self.engineIdleUnloadDelay
        idleUnloadTask = Task { [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            guard !Task.isCancelled else { return }
            await self?.performIdleUnload()
        }
    }

    private func performIdleUnload() async {
        idleUnloadTask = nil
        guard dictationState == .idle,
              meetingState == .idle,
              transcriptions.isEmpty,
              !isRecoveryOperationActive,
              !isRecyclingEngine,
              !isPreparingEngine,
              isEngineReady,
              let transcriber
        else { return }
        engineLog.notice("engine idle unload")
        guard await transcriber.unloadIfIdle() else { return }
        secondEars.rest()
        restLipJoiner()
        voiceCleaners?.rest()
        isEngineReady = false
        // Unloading crosses an actor boundary. Record may have been pressed
        // while it was in flight, when beginTranscription still saw a warm
        // engine. Recheck the work now so that request cannot be stranded.
        let workBeganWhileUnloading = dictationState != .idle
            || meetingState != .idle
            || !transcriptions.isEmpty
        shouldStayUnloadedUntilUse = !workBeganWhileUnloading
        enginePreparation = .make(phase: .idle, elapsed: 0)
        if workBeganWhileUnloading {
            Task { [weak self] in _ = await self?.warmUpEngine() }
        } else {
            prepareEngineIfIdleAndCold()
        }
    }

    /// Test-only idle-unload countdown override (see AppEnvironment).
    private let idleUnloadDelayOverride: Duration?

    /// Versioned What's New home card state for updating users.
    @ObservationIgnored var checkedWhatsNew = false
    var pendingTries: [ReleaseTry] = []
    var visibleTry: ReleaseTry?
    @ObservationIgnored var hasCameraForTips: () -> Bool = { AVCaptureDevice.default(for: .video) != nil }

    /// Whether the person has finished setting the app up. The Welcome page
    /// says so.
    var hasCompletedOnboarding: Bool {
        defaults.bool(forKey: Self.onboardingCompletedKey)
    }

    func finishOnboarding() {
        defaults.removeObject(forKey: Self.onboardingSavedStepKey)
        defaults.set(true, forKey: Self.onboardingCompletedKey)
    }

    nonisolated static let onboardingCompletedKey = "onboardingCompleted"
    /// The list of dictations was found damaged, and nobody has read that yet.
    nonisolated static let historyWasDamagedKey = "historyWasDamaged"
    /// How far the first run had come, saved by earlier versions. Welcome is one
    /// page and removes it.
    nonisolated static let onboardingSavedStepKey = "onboardingSavedStep"

    /// Does the app currently want a ready engine?
    ///
    /// The files are usable, the recognizer is not loaded, and nobody gave the
    /// memory back on purpose. This is the "desired state" half of the rule
    /// that keeps setup from stalling; it is deliberately not about events.
    private var wantsEngineReady: Bool {
        modelState.isReady && !isEngineReady && !shouldStayUnloadedUntilUse
    }

    /// Leave the "downloaded but cold" state without waiting for an event.
    ///
    /// Preparation used to be started only by events: launch, a finished
    /// install, a key press, an app activation. Any missed event left the model
    /// ready on disk, the engine cold, nothing running, and a setup screen
    /// claiming to prepare. This is the standing rule instead of those events:
    /// if the files are ready and the engine is not, and no attempt is alive,
    /// start one. Safe to call from anywhere — `warmUpEngine` single-flights.
    func prepareEngineIfIdleAndCold() {
        guard transcriber != nil,
              modelState.isReady,
              !isEngineReady,
              !isPreparingEngine,
              engineWarmupTask == nil,
              engineWarmupRetryTask == nil,
              !isRecyclingEngine,
              !isInstalling,
              // A deliberate residency or idle unload owns its own comeback:
              // that engine is meant to stay cold until the next key press.
              !shouldStayUnloadedUntilUse
        else { return }
        EngineNotes.note("engine preparation resumed: ready model, cold engine, nothing running")
        Task { [weak self] in await self?.warmUpEngine() }
    }

    /// What woke the engine back up.
    enum RewarmTrigger: String {
        /// A take found the engine resting, once its microphone was open.
        case listening
        case appActivation
    }

    /// The reload triggers. Single-flight through `warmUpEngine`'s shared
    /// task; calling on every take is safe and free when warm.
    ///
    /// There used to be a memory-pressure tier in this condition, deciding
    /// whether waking was polite right now. It is gone with the rest of the
    /// pressure machinery: reloading costs 0.29 s and 740 MB, which is not a
    /// decision worth negotiating with the OS about.
    func rewarmEngineIfCold(trigger: RewarmTrigger) {
        guard transcriber != nil,
              !isRecyclingEngine,
              !isEngineReady,
              hasEngineBeenReady,
              !isPreparingEngine,
              modelState.isReady
        else { return }
        engineLog.info(
            "engine rewarm trigger=\(trigger.rawValue, privacy: .public)"
        )
        shouldStayUnloadedUntilUse = false
        Task { [weak self] in await self?.warmUpEngine() }
    }

    /// Reload the recognition engine after a wedged transcription.
    ///
    /// The stall means a CoreML session stuck on a system service that died
    /// under it (observed after sleep and after coreaudiod restarts). The
    /// files on disk are fine; only the loaded session is poisoned. Unload
    /// and warm up again: the next dictation runs on a fresh session instead
    /// of the same stuck one, and the existing preparation UI narrates the
    /// warm-up honestly.
    private func recycleWedgedEngine() {
        guard !isRecyclingEngine, let transcriber else { return }
        engineLog.warning("engine recycle: wedged (deadline or ping failure)")
        isRecyclingEngine = true
        isEngineReady = false
        Task { [weak self] in
            // In-process now, so nothing else is going to reclaim this engine:
            // the unload here is the recovery. It used to be conditional
            // because a worker process fenced and replaced its own generation.
            await transcriber.unload()
            guard let self else { return }
            await self.warmUpEngine()
            self.isRecyclingEngine = false
        }
    }

    /// First inference after wake, taken out of the person's way.
    ///
    /// Sleep is where the engine's system services die (observed: coreaudiod
    /// restarts, an XPC connection interrupted mid-prediction). Without this,
    /// the first dictation of the morning pays the reconnect — the two dead
    /// sessions in the field log both sat right after an idle gap. The ping
    /// forces the reconnect now, while nobody is waiting; if even that hangs,
    /// the engine is wedged and gets recycled here rather than during
    /// someone's sentence. The engine's own input minimum is 300 ms — the
    /// one-second buffer is deliberately above it.
    private func revalidateEngineAfterWake() {
        guard transcriber != nil, isEngineReady, dictationState == .idle,
              !isRecyclingEngine
        else { return }
        pingEngine(deadline: .seconds(10))
    }

    /// Finish the running recording as a human would finish it.
    ///
    /// In non-holding mode, releasing the key does not mean anything, and the normal
    /// the stop would be ignored - the recording would continue to nowhere.
    func stopCurrentRecording() {
        if isHandsFreeActive {
            controller?.stopHandsFree()
        } else {
            controller?.stop()
        }
    }

    /// A take is being said while the one before it is written, and its key will
    /// not be heard any more. It ends as if the key came up.
    private func endNextTakeWithoutItsKey() {
        if controller?.isNextTakeOpen == true { stopCurrentRecording() }
    }

    /// Visible button in the menu bar: the user is not required to remember the gesture.
    public func finishCurrentDictation() {
        guard !isRecoveryOperationActive,
              dictationState == .preparing || dictationState == .listening || controller?.isNextTakeOpen == true
        else { return }
        stopCurrentRecording()
    }

    /// General safe cancel for Escape and menu bar.
    ///
    /// The message is given only for a cancellation that has actually taken place. From
    /// `.inserting` there is nothing to cancel - ⌘V has already gone into someone else's
    /// window - and the kernel ignores such a request. A message saying the recording was
    /// queued for deletion would then say the exact opposite of what a person sees a moment later in
    /// his document, and would also erase the real warning about the insertion from the
    /// screen. Escape at this moment does nothing, and it is right that it says nothing:
    /// the text is already in place, and there is nothing to report about it.
    public func cancelCurrentDictation() {
        guard !isRecoveryOperationActive,
              DictationStopPolicy.canCancel(state: dictationState) || isTakeWaiting
        else { return }
        // The take that is taken back is the one said last, and what is kept of
        // the running one stays while it goes on.
        if !isTakeWaiting {
            recordCanceledRambleDraftIfNeeded()
        } else if mayWriteHistory, let draft = controller?.waitingTakeDraft {
            try? crashRecoveryDraftStore?.saveCheckpoint(draft)
            reloadPendingRecoveryDrafts()
        }
        controller?.cancel()
        notify(
            DictationNotice(
                kind: .info,
                topic: .cancelled,
                message: L10n.tr("Dictation cancelled.")
            )
        )
    }

    /// The button under a message in the small window.
    private func carryOut(_ notice: DictationNotice) {
        switch notice.button {
        case .openRamble where notice.topic == .voiceNotChecked: requestedPlace = .page(.teachVoice)
        case .openRamble: requestedPlace = .page(.home)
        case .turnItUp:
            Task {
                await turnUpMicrophone()
                if let louderMicrophone { waitingPresenter?.showOutcome(.louderMicrophone(louderMicrophone)) }
            }
        case .undo, nil: break
        }
    }

    private func wireHotkey() {
        hotkeyMonitor.setHotkey(hotkey)
        // The panel draws the key, so it learns which one now. It used to
        // learn only when words waited, and until then drew the default
        // Right ⌘ whatever key was set.
        waitingPresenter?.setWaiting(waitingWords, key: hotkey)
        // The microphone can fail or the take can end before the first listening frame.
        (overlay as? any TakeShowing)?.shownTake.onFinishKeyShown = { [weak self] key in
            guard let self, !shownFinishKeys.contains(key.rawValue) else { return }
            defaults.set(shownFinishKeys + [key.rawValue], forKey: Keys.shownFinishKey)
        }
        lastTakeShortcutMonitor?.onPress = { [weak self] in
            self?.pasteLastTake()
        }
        waitingPresenter?.onWaitingAction = { [weak self] in
            self?.performWaitingAction()
        }
        waitingPresenter?.onWaitingLater = { [weak self] in
            self?.keepWaitingWordsForLater()
        }
        waitingPresenter?.onWaitingHoverChange = { [weak self] hovered in
            self?.setWaitingHovered(hovered)
        }
        noticeActionPresenter?.onNoticeAction = { [weak self] in self?.carryOut($0) }
        (overlay as? any SwitchMarksPresenting)?.onSwitchMark = { [weak self] in self?.turnFromTheWindow($0) }
        (overlay as? any TakeShowing)?.shownTake.onPointedChange = { [weak self] pointed in
            self?.controller?.setLiveWordsPointed(pointed)
        }
        syncLiveWordsPresentation()
        screenRecordingShortcutMonitor?.onPress = { [weak self] in
            self?.handleScreenRecordingShortcut()
        }
        recordingShortcutMonitor?.onPress = { [weak self] in
            self?.handleRecordingShortcut()
        }
        editSelectionShortcutMonitor?.onPress = { [weak self] in
            self?.handleEditSelectionShortcut()
        }
        momentFlagShortcutMonitor?.onPress = { [weak self] in
            self?.flagFromShortcut()
        }
        spacebarPauseInterceptor.onSpacebar = { [weak self] in
            self?.handleHandsFreeSpacebar() ?? false
        }
        hardwareTriggers.isRecordingProvider = { [weak self] in
            guard let self else { return false }
            // A release or second click can come while the previous take is
            // being written or before the game gets microphone access.
            return self.dictationState == .listening || self.dictationState == .preparing
                || self.controller?.isNextTakeOpen == true
                || self.pendingGamePress?.hardware == true
        }
        hardwareTriggers.onCommand = { [weak self] command in
            guard let self, self.sessionIsAvailable else { return }
            if case let .start(handsFree) = command {
                guard !self.macIsAsleep, !self.isRecoveryOperationActive else { return }
                self.beginKeyTake(handsFree: handsFree, hardware: true)
            } else {
                if command == .stop, self.pendingGamePress?.hardware == true { self.pendingGamePress = nil }
                self.handleHardwareTriggerCommand(command)
            }
        }
        hotkeyMonitor.onPress = { [weak self] in
            guard let self, self.sessionIsAvailable else { return }
            self.firstTapDestination = nil
            self.keyTake = nil
            // Nothing before `begin`: the microphone start is where the first
            // word lives. A cold engine reloads once the take is listening.
            guard !self.isRecoveryOperationActive else {
                self.gameRunner?.interrupt()
                // A paste of the last take may be waiting to be
                // read: nothing appeared, so end the wait and say so now. Or
                // the text has landed and only the restore floor is left:
                // then the press starts its take once that is over.
                self.inserter.endTheReadWait()
                self.pressDuringRecovery = (self.targetApplicationSnapshot(), nil)
                return
            }
            // Over waiting words the key does what the block says. Which of
            // tap and hold this is, its release decides.
            guard self.waitingWords == nil else {
                self.gameRunner?.interrupt()
                self.keyWentDownOverWaitingWords()
                return
            }
            self.beginKeyTakeOverAQuestion()
        }
        hotkeyMonitor.onRelease = { [weak self] in
            guard let self else { return }
            if let press = self.pendingGamePress, !press.hardware, !press.handsFree { self.pendingGamePress = nil }
            guard self.pressDuringRecovery == nil else {
                // Replayed with its press, so a tap stays a tap and no key
                // that is up keeps the microphone on.
                self.pressDuringRecovery?.released = self.hotkeyMonitor.releasedAt ?? .now
                return
            }
            guard self.waitingKeyHold == nil else {
                self.keyCameUpOverWaitingWords()
                return
            }
            guard self.keyBeganLastTake, !self.keyCameUpOverAQuestion() else { return }
            self.controller?.stop(
                releasedAt: self.hotkeyMonitor.releasedAt ?? .now, pressedAt: self.hotkeyMonitor.pressedAt
            )
        }
        hotkeyMonitor.onDoubleTap = { [weak self] in
            guard let self, self.sessionIsAvailable else { return }
            self.leaveQuestionUnderKey()
            // Hands-free never starts while words wait. The monitor swallowed
            // the first tap's release, so this second tap stands in for it: a
            // hold left running here would open the microphone with the key up.
            guard self.waitingKeyHold == nil else {
                self.keyCameUpOverWaitingWords()
                return
            }
            guard self.waitingWords?.keyActs != true else { return }

            switch self.dictationState {
            case .preparing, .listening:
                // The session is already running - the first click launched it. We translate it into
                // no hold mode instead of starting a new one: new
                //wouldn't have started anyway, because this one hasn't finished yet.
                self.controller?.promoteToHandsFree()
            case .idle:
                self.beginKeyTake(handsFree: true, destination: self.firstTapDestination)
            case .transcribing, .inserting:
                // The first click may have begun the next take already.
                self.controller?.promoteToHandsFree()
            }
        }
        hotkeyMonitor.onSingleTapWhileHandsFree = { [weak self] in
            self?.pendingGamePress = nil
            self?.controller?.stopHandsFree()
        }
        hotkeyMonitor.onAbortShortcut = { [weak self] in
            self?.pendingGamePress = nil
            // Hold turned out to be a shortcut (Ctrl+C over the selected key):
            // the recording ends quietly - without insertion, without messages and without sound
            // errors. The person pressed the shortcut, rather than dictated.
            guard let self else { return }
            self.pressDuringRecovery = nil
            self.leaveQuestionUnderKey()
            self.endWaitingKeyHold()
            // What is being written now is the take before this press. "Send"
            // pressed right after a dictation must not delete it, only the
            // take that the press itself began.
            guard self.keyBeganLastTake else { return }
            switch self.controller?.state {
            case .transcribing, .inserting: self.controller?.dropNextTake()
            default: self.controller?.cancel()
            }
        }
        hotkeyMonitor.onEscape = { [weak self] in
            self?.pendingGamePress = nil
            // Escape cancels only the dictation in progress. The rest of the time it's
            // a regular key, and cannot be intercepted. Over waiting words it
            // is Later, where it can be heard at all: not while typing is
            // protected, which is why Later is also a button.
            guard self?.waitingWords == nil else {
                self?.keepWaitingWordsForLater()
                return
            }
            self?.cancelCurrentDictation()
        }
    }

    /// Every dictation key can take the game's pending permission request.
    /// Otherwise launch capture first. The preparing callback cuts the game.
    func beginKeyTake(
        handsFree: Bool = false, hardware: Bool = false, destination: (() -> TargetApplication?)? = nil
    ) {
        if !microphoneGranted, gamePermissionTask != nil, accessibilityGranted, dictationState == .idle {
            // Only a keyboard double tap promotes a pending hold. Keep its destination.
            if let press = pendingGamePress {
                if !press.hardware, !hardware, handsFree { pendingGamePress?.handsFree = true }
                return
            }
            pendingGamePress = (handsFree, hardware, (destination ?? targetApplicationSnapshot)())
            if !hardware, let press = pendingGamePress { firstTapDestination = { press.target } }
            gameRunner?.interrupt()
            return
        }
        guard explainIfNotReady() else {
            gameRunner?.interrupt()
            return
        }
        syncStreamLongTakes()
        let takeBefore = controller?.lastAdmission
        controller?.begin(
            handsFree: handsFree,
            isEnabled: isDictationReady,
            isModelReady: modelState.isReady,
            destination: destination
        )
        if controller?.lastAdmission != takeBefore {
            if !hardware { keyTake = controller?.lastAdmission }
            // The new recording owns the panel even while its predecessor is still being written.
            if controller?.isNextTakeOpen == true, answered != nil { answered = nil }
        }
    }

    /// Is it possible to start dictation; if not, say why.
    ///
    /// The kernel rejects the start silently, and rightly so: it has neither a screen nor
    /// words. But outside, the silence in response to pressing is indistinguishable from a broken
    /// applications - especially in the warm-up window after installation, where everything is displayed,
    /// everything is downloaded, but the key still doesn’t work for tens of seconds.
    ///
    /// Asked only at rest. Pressing in the middle of a running dictation core too
    /// rejects, but there silence is appropriate: a person sees the panel and knows that
    /// happens, and an explanation for each extra click would be nitpicking.
    ///
    /// Returns `true` if there are no obstacles.
    func explainIfNotReady() -> Bool {
        guard dictationState == .idle else { return true }
        guard let reason = DictationReadiness.reason(
            accessibilityGranted: accessibilityGranted,
            microphoneGranted: microphoneGranted,
            modelState: modelState,
            isEngineReady: isEngineReady,
            engineWasReadyBefore: hasEngineBeenReady
        ) else { return true }

        // Precisely warning: for VoiceOver this is an urgent announcement, and the person
        // just pressed a key and is waiting for a response now, not after
        // the synthesizer finishes reading someone else's phrase.
        notify(DictationNotice(kind: .warning, topic: reason.topic, message: reason.message))
        return false
    }

    /// Says it where its topic belongs. The small window shows it or only reads it out, and Ramble's
    /// own window shows what is about Ramble.
    ///
    /// `page` is for a click elsewhere that has just opened the window, which is not in front yet.
    func notify(_ notice: DictationNotice, on page: WindowPage? = nil) {
        var notice = notice
        if notice.topic == .other { notice.topic = .answer }
        lastNotice = notice
        say(notice, on: page ?? pageInSight())
    }

    private func say(_ notice: DictationNotice, on page: WindowPage?) {
        windowNotices.take(notice, on: page)
        Task { await overlay.presentNotice(notice) }
    }

    /// Its moment is over, or somebody has read it.
    func putAway(_ item: WindowNotices.Item) {
        windowNotices.end(item)
        if item.notice.topic == .historyWasDamaged { defaults.removeObject(forKey: Self.historyWasDamagedKey) }
    }

    func windowDidClose() { windowNotices.windowClosed() }

    /// A recording is asked for from every app, and whoever is not told believes that it runs. Over
    /// Record the answer stands beside the click.
    private var recordingDidNotStart: NoticeTopic {
        pageInSight()?.hasRecordButton == true ? .answer : .recordingTrouble
    }

    // MARK: - Recordings

    /// The global recording shortcut: start if idle, stop if running.
    /// Pause stays an explicit control — a shortcut that paused would need a
    /// third press to finish, and nobody would remember which state they were in.
    private func handleRecordingShortcut() {
        switch meetingState {
        case .idle:
            startRecording()
        case .starting, .recording, .paused:
            stopRecording()
        case .stopping:
            break
        }
    }

    /// The screen chord: the choices open with the last ones in place and
    /// Return starts, because screen and camera are decided in sight at the
    /// moment of recording. While anything is being recorded it stops it, as
    /// the Record chord does, so either one ends a recording.
    private func handleScreenRecordingShortcut() {
        switch meetingState {
        case .idle:
            prepareScreenRecording()
        case .starting, .recording, .paused:
            stopRecording()
        case .stopping:
            break
        }
    }

    // MARK: - Screen recording

    /// Open the per-take screen recorder panel and refresh the display list.
    /// The panel is intentionally not a Settings page: screen and camera are
    /// privacy choices that should be visible at the moment Record is pressed.
    public func prepareScreenRecording() {
        guard meetingState == .idle else { return }
        screenRecordingHint = .done
        tried(.screen)
        screenSetupIssue = nil
        screenRecordingRestartRequired = false
        screenRecordingSettingsOpened = false
        refreshScreenRecordingPermissions()
        isScreenRecordingSetupPresented = true
        if screenRecordingOptions.cameraEnabled {
            cancelLipCameraCapture()
        }
        chooseInitialScreenSound()
        Task { await refreshScreenDisplays() }
    }

    var screenVideoQuality: ScreenVideoQuality {
        get { screenRecordingOptions.videoQuality }
        set {
            // Settings can be the first place that saves screen options.
            chooseInitialScreenSound()
            screenRecordingOptions.videoQuality = newValue
        }
    }

    private func chooseInitialScreenSound() {
        if defaults.data(forKey: Self.screenRecordingOptionsKey) == nil {
            // The screen flow follows the current meeting-audio choice on its
            // first presentation. Once the person changes it, preserve that
            // choice instead of silently turning Mac audio back on.
            screenRecordingOptions.systemAudioEnabled = systemAudioMode == .enabled
        }
    }

    /// Only a click on Cancel can abandon a start. The page also disappears on success.
    func cancelScreenRecordingSetup() {
        if screenRecordingCapture != nil, meetingState == .starting { stopRecording() }
        dismissScreenRecordingSetup()
    }

    public func dismissScreenRecordingSetup() {
        // An audio recording can take the window away from the preview, too.
        isScreenRecordingSetupPresented = false
    }

    /// A private reader may use an already consented capture only. Do not
    /// publish changes to the setup panel or request either permission here.
    var hasWhisperCameraPermissions: Bool {
        let status = readScreenCapturePermissionState()
        return status.camera.isGranted && status.microphone.isGranted
    }

    /// Live camera permission state without publishing changes to the setup panel or prompting.
    var isCameraAuthorized: Bool {
        readScreenCapturePermissionState().camera.isGranted
    }

    /// Re-read TCC state after returning from System Settings. This is kept
    /// separate from the regular dictation permission poll because the screen
    /// flow is only alive while its panel is open.
    @discardableResult
    public func refreshScreenRecordingPermissions() -> Permissions.CaptureState {
        let status = readScreenCapturePermissionState()
        let camera = status.camera
        if screenCameraPermission != camera { screenCameraPermission = camera }
        if screenMicrophonePermission != status.microphone {
            screenMicrophonePermission = status.microphone
        }
        return camera
    }

    /// Retry the complete preflight in the same process. A grant made in
    /// System Settings should update the panel and enable Record without a
    /// quit/relaunch dance.
    public func retryScreenRecordingSetup() {
        screenSetupIssue = nil
        refreshScreenRecordingPermissions()
        Task { await refreshScreenDisplays() }
    }

    public func refreshScreenDisplays() async {
        guard !isLoadingScreenDisplays else { return }
        isLoadingScreenDisplays = true
        screenSetupIssue = nil
        refreshScreenRecordingPermissions()
        do {
            let displays = try await listScreenDisplays()
            screenDisplays = displays
            screenRecordingRestartRequired = false
            screenRecordingSettingsOpened = false
            if displays.isEmpty {
                screenSetupIssue = .noDisplay
            }
            if screenRecordingOptions.displayID == nil || !displays.contains(where: { $0.id == screenRecordingOptions.displayID }) {
                screenRecordingOptions.displayID = displays.first?.id
            }
        } catch {
            screenDisplays = []
            let issue = ScreenRecordingSetupIssue.from(error)
            screenSetupIssue = issue
            if issue == .screenPermission,
               screenRecordingSettingsOpened {
                screenRecordingRestartRequired = true
            }
        }
        isLoadingScreenDisplays = false
    }

    /// Start a complete screen take. ScreenCaptureKit is prepared first so
    /// its AAC sink exists before the existing meeting capture is started;
    /// then both writers share the same aligned audio timeline.
    public func startScreenRecording() {
        cancelLipCameraCapture()
        guard !terminationPending, meetingState == .idle, let meetingStore else { return }
        gameRunner?.interrupt()
        guard !screenDisplays.isEmpty, let displayID = screenRecordingOptions.displayID else {
            screenSetupIssue = .noDisplay
            return
        }
        let cameraPermission = refreshScreenRecordingPermissions()
        if screenRecordingOptions.cameraEnabled && cameraPermission.needsSettings {
            screenSetupIssue = cameraPermission == .restricted ? .cameraRestricted : .cameraPermission
            return
        }
        if screenRecordingOptions.microphoneEnabled && screenMicrophonePermission != .granted {
            screenSetupIssue = .microphonePermission
            let message = screenMicrophonePermission == .notDetermined
                ? L10n.tr("Ramble needs microphone access for your voice.")
                : ScreenRecordingSetupIssue.microphonePermission.message
            notify(DictationNotice(kind: .warning, topic: .standsInRamble, message: message))
            requestMicrophone()
            return
        }

        cancelIdleUnload()
        var options = screenRecordingOptions
        options.displayID = displayID
        let metadata = MeetingRecordingMetadata(
            startedAt: Date(),
            systemAudio: SystemAudioSummary(wasRequested: options.systemAudioEnabled),
            transcriptionState: .live,
            captureKind: .screen,
            videoFileName: MeetingStore.videoFileName,
            screenOptions: options,
            displayName: screenDisplays.first(where: { $0.id == displayID })?.name
        )
        let directory = meetingStore.incompleteDirectory(for: metadata.id)
        do {
            try meetingStore.write(metadata, incomplete: true)
        } catch {
            rescheduleIdleUnload()
            notify(DictationNotice(
                kind: .failure, topic: recordingDidNotStart,
                message: L10n.tr("Couldn't start screen recording: %@", String(describing: error.localizedDescription)), reason: .recordingStart
            ))
            return
        }

        let screen = makeScreenRecordingCapture(
            directory,
            options,
            { [weak self] message in
                Task { @MainActor [weak self] in self?.screenRecordingFailed(message, in: directory) }
            },
            { [weak self] updated in
                guard let self, self.screenRecordingDirectory == directory else { return }
                let lostCamera = self.screenRecordingOptions.cameraEnabled && !updated.cameraEnabled && !self.isCameraChanging
                // The bubble belongs to this recording. A quality change in
                // Settings while it runs belongs to the next one.
                var next = updated
                next.videoQuality = self.screenVideoQuality
                self.screenRecordingOptions = next
                self.liveRecording?.screenOptions = updated
                if lostCamera {
                    self.notify(DictationNotice(
                        kind: .warning, topic: .recordingTrouble, message: L10n.tr("Camera is unavailable")
                    ))
                }
            }
        )
        screenRecordingCapture = screen
        screenRecordingDirectory = directory
        meetingState = .starting
        isScreenRecordingSetupPresented = false
        systemAudioStartFailure = nil
        microphoneStartFailure = nil
        lastAnnouncedHealth = nil
        lastAnnouncedMicrophoneHealth = nil
        lastProbeAt = .now
        silentSystemProbeAt = nil
        liveCaptureHealth = options.systemAudioEnabled ? .verifying : .notRequested
        liveMicrophoneHealth = options.microphoneEnabled ? .verifying : .idle
        beginTranscription(for: metadata.id, directory: directory)

        Task { [weak self] in
            do {
                guard let self, self.pendingRelease != .stopping else { throw CancellationError() }
                try await screen.prepare()
                guard self.pendingRelease != .stopping else { throw CancellationError() }
                let capture = self.makeScreenMeetingCapture(
                    directory,
                    options.microphoneEnabled ? self.preferredInputDeviceID : nil,
                    options.microphoneEnabled,
                    options.systemAudioEnabled,
                    screen.audioSink,
                    { [weak self] levels in Task { @MainActor in self?.liveLevels = levels } },
                    { [weak self] segment in Task { @MainActor in self?.segmentReady(segment, for: metadata.id) } },
                    { [weak self] failure in Task { @MainActor in self?.recordingFailed(failure) } }
                )
                self.meetingCapture = capture
                try await screen.start()
                guard self.pendingRelease != .stopping else { throw CancellationError() }
                try await capture.start()
                await MainActor.run {
                    self.liveRecording = metadata
                    self.liveRecording?.screenOptions = self.screenRecordingOptions
                    self.liveRecording?.screenOptions?.videoQuality = options.videoQuality
                    self.liveRecording?.displayName = screen.displayName
                    self.liveDuration = 0
                    self.liveRecordingStartedAt = .now
                    self.meetingState = .recording
                    guard self.meetingState == .recording else { return }
                    let hud = self.screenRecordingHUD ?? ScreenRecordingHUD()
                    self.screenRecordingHUD = hud
                    hud.show(state: self, displayID: options.displayID)
                    self.startLiveDurationTimer()
                }
            } catch {
                // The screen stream may already be live when the aligned
                // audio source fails to start. Close it before dropping the
                // reference, otherwise the camera panel and writer can outlive
                // the failed attempt until the next launch.
                try? await screen.stop()
                await MainActor.run {
                    guard let self else { return }
                    self.meetingCapture = nil
                    self.screenRecordingCapture = nil
                    self.screenRecordingDirectory = nil
                    self.screenRecordingHUD?.close()
                    self.screenRecordingHUD = nil
                    let stopped = self.pendingRelease == .stopping
                    self.meetingState = .idle
                    self.liveCaptureHealth = .notRequested
                    self.liveMicrophoneHealth = .idle
                    self.removeTranscription(for: metadata.id)
                    try? FileManager.default.removeItem(at: directory)
                    if stopped { return }
                    if let permissionMessage = self.screenPermissionMessage(for: error) {
                        let issue = ScreenRecordingSetupIssue.from(error)
                        self.screenSetupIssue = issue
                        if issue == .screenPermission,
                           self.screenRecordingSettingsOpened {
                            self.screenRecordingRestartRequired = true
                        }
                        self.isScreenRecordingSetupPresented = true
                        self.refreshScreenRecordingPermissions()
                        self.notify(DictationNotice(kind: .warning, topic: .standsInRamble, message: permissionMessage))
                    } else {
                        self.notify(DictationNotice(
                            kind: .failure, topic: self.recordingDidNotStart,
                            message: L10n.tr("Couldn't start screen recording: %@", String(describing: error.localizedDescription)), reason: .recordingStart
                        ))
                    }
                }
            }
        }
    }

    public func setRecordingCameraEnabled(_ enabled: Bool) {
        guard meetingState == .recording || meetingState == .paused, let screen = screenRecordingCapture else { return }
        guard !isCameraChanging, screenRecordingOptions.cameraEnabled != enabled else { return }
        if enabled {
            cancelLipCameraCapture()
        }
        let id = liveRecording?.id
        isCameraChanging = true
        diagnostics.record(.cameraChanging)
        Task { [weak self] in
            guard let self, self.canChangeCamera(for: id) else { return }
            do {
                try await screen.updateCameraEnabled(enabled)
            } catch {
                guard self.canChangeCamera(for: id) else { return }
                self.isCameraChanging = false
                if error is CancellationError { return }
                self.notify(DictationNotice(kind: .warning, topic: .recordingTrouble, message: L10n.tr("Couldn't change the camera during this recording.")))
                self.diagnostics.record(.cameraFailed, errorCode: (error as NSError).code)
                return
            }
            guard self.canChangeCamera(for: id) else { return }
            self.screenRecordingOptions.cameraEnabled = enabled
            self.isCameraChanging = false
            self.diagnostics.record(.cameraChanged)
        }
    }

    private func canChangeCamera(for id: UUID?) -> Bool {
        liveRecording?.id == id && (meetingState == .recording || meetingState == .paused)
    }

    public func setRecordingBubblePosition(_ position: NormalizedPoint) {
        screenRecordingOptions.bubblePosition = position
        screenRecordingCapture?.updateBubblePosition(position)
    }

    /// The setup preview is the natural moment to ask for camera access: the
    /// person has just turned on the camera switch and expects to see themself.
    /// The actual recording still performs its own preflight after the sheet
    /// closes, so a preview can never grant access by accident and then leave
    /// the recorder with stale permission state.
    public func requestScreenCameraAccessForPreview() {
        guard screenCameraPermission == .notDetermined, !isAskingForCamera else { return }
        // The switch and the engine that has just got ready can both want to know.
        isAskingForCamera = true
        Task { @MainActor [weak self] in
            _ = await self?.requestCamera()
            self?.isAskingForCamera = false
            self?.refreshScreenRecordingPermissions()
        }
    }

    @ObservationIgnored private var isAskingForCamera = false

    public func openScreenRecordingSettings() {
        screenRecordingSettingsOpened = true
        Permissions.openScreenRecordingSettings()
    }

    public func openCameraSettings() {
        Permissions.openCameraSettings()
    }

    public func openMicrophoneSettings() {
        awaitsMicrophoneFromSettings = !microphoneGranted
        openMicrophoneSettingsPane()
    }

    /// Relaunch only after Screen Recording has been granted and the next
    /// preflight confirms that this process still has a stale TCC session.
    /// Camera and microphone grants use the live retry path and never need
    /// this escape hatch.
    public func relaunchForScreenRecording() {
        guard meetingState == .idle, screenRecordingRestartRequired else { return }
        screenRecordingRestartRequired = false
        Task {
            do {
                try await accessibilityManager.relaunchApplication()
            } catch {
                notify(
                    DictationNotice(
                        kind: .failure,
                        topic: recordingDidNotStart,
                        message: L10n.tr("Couldn’t relaunch Ramble: %@", String(describing: error.localizedDescription)),
                        reason: .relaunch
                    )
                )
            }
        }
    }

    private func screenPermissionMessage(for error: Error) -> String? {
        let issue = ScreenRecordingSetupIssue.from(error)
        switch issue {
        case .screenPermission, .cameraPermission, .cameraRestricted, .microphonePermission, .noDisplay:
            return issue.message
        case .captureFailed:
            return nil
        }
    }

    private func screenRecordingFailed(_ message: String, in directory: URL) {
        // The stream is already running while audio starts. Its delegate can also
        // answer after a later recording has taken over the window.
        guard screenRecordingDirectory == directory, pendingRelease != .stopping,
              meetingState == .starting || meetingState == .recording || meetingState == .paused else { return }
        diagnostics.record(.recordingFailed)
        notify(DictationNotice(kind: .warning, topic: .recordingCutShort, message: L10n.tr("Screen recording stopped: %@", String(describing: message))))
        stopRecording()
    }

    /// The record button. One button and no mode: it records the microphone
    /// and, where this Mac can and the person has not said otherwise, what
    /// the Mac plays. The first time that would happen, it explains itself
    /// once instead of raising a system prompt out of nowhere.
    public func startRecording() {
        switch systemAudioMode {
        case .enabled:
            guard defaults.bool(forKey: Self.systemAudioIntroShownKey) else {
                // The keys may be pressed while the game's window draws nothing.
                gameRunner?.interrupt()
                isSystemAudioIntroPresented = true
                return
            }
            startRecording(includingSystemAudio: true)
        case .declined, .unsupported:
            startRecording(includingSystemAudio: false)
        }
    }

    /// The sheet's answer.
    public func confirmSystemAudioIntro(includeSystemAudio: Bool) {
        defaults.set(true, forKey: Self.systemAudioIntroShownKey)
        if !includeSystemAudio { defaults.set(true, forKey: Self.systemAudioDeclinedKey) }
        isSystemAudioIntroPresented = false
        refreshSystemAudioPermission()
        startRecording(includingSystemAudio: includeSystemAudio)
    }

    public func dismissSystemAudioIntro() {
        isSystemAudioIntroPresented = false
    }

    /// The remembered choice behind the button. Choosing is the explanation,
    /// so the sheet does not come after it.
    public func setSystemAudioDeclined(_ declined: Bool) {
        defaults.set(declined, forKey: Self.systemAudioDeclinedKey)
        defaults.set(true, forKey: Self.systemAudioIntroShownKey)
        refreshSystemAudioPermission()
    }

    public func openSystemAudioSettings() {
        openSystemAudioSettingsPane()
    }

    /// The Settings row's one action, by what it found.
    public func performSystemAudioAction() {
        switch systemAudioPermission {
        case .declined: setSystemAudioDeclined(false)
        case .unheard: openSystemAudioSettings()
        case .unsupported, .notChecked, .working: break
        }
    }

    func refreshSystemAudioPermission() {
        switch systemAudioMode {
        case .unsupported: systemAudioPermission = .unsupported
        case .declined: systemAudioPermission = .declined
        case .enabled:
            switch defaults.string(forKey: Self.systemAudioLastResultKey) {
            case "working": systemAudioPermission = .working
            case "unheard": systemAudioPermission = .unheard
            default: systemAudioPermission = .notChecked
            }
        }
    }

    /// Start recording. Refuses nothing silently: a missing microphone
    /// permission asks for it and says so; a full disk says so; a microphone
    /// that will not start on a voice note says why; a microphone that will
    /// not start on a meeting costs that channel and says so, never the
    /// recording; a tap that will not start costs the other side and says so,
    /// never the recording.
    // Keep ownership across permission and device startup. An early lift
    // belongs only to the capture that the corresponding press started.
    @ObservationIgnored private var recordContact: ContinuousClock.Instant?
    @ObservationIgnored private var pendingRelease: MeetingState?
    @ObservationIgnored private var resumePending = false

    func pressRecorder(at now: ContinuousClock.Instant = .now) {
        guard recordContact == nil else { return }
        switch meetingState {
        case .idle:
            startRecording(includingSystemAudio: false, solo: true)
            if meetingState == .starting { recordContact = now }
        case .paused:
            guard !resumePending else { return }
            recordContact = now
            resumePending = true
            resumeRecording()
        case .starting, .recording: stopRecording()
        case .stopping: break
        }
    }

    func releaseRecorder(at now: ContinuousClock.Instant = .now, cancelled: Bool = false) {
        guard let start = recordContact else { return }
        recordContact = nil
        guard cancelled || start.duration(to: now) >= .milliseconds(400) else { return }
        if meetingState == .recording { pauseRecording() }
        else if meetingState == .starting || resumePending { pendingRelease = .paused }
    }

    public func startRecording(includingSystemAudio: Bool, solo: Bool = false) {
        cancelLipCameraCapture()
        guard !terminationPending, meetingState == .idle, let meetingStore else { return }
        gameRunner?.interrupt()
        guard microphoneGranted else {
            notify(DictationNotice(kind: .warning, topic: recordingDidNotStart, message: L10n.tr("Allow the microphone to record.")))
            requestMicrophone()
            return
        }
        // Writing the initial metadata and creating the capture can take long
        // enough to cross the test or wake-up idle deadline. Cancel before any
        // of that synchronous setup, not only after the meeting enters
        // `.starting`.
        cancelIdleUnload()
        let metadata = MeetingRecordingMetadata(
            startedAt: Date(),
            systemAudio: SystemAudioSummary(wasRequested: includingSystemAudio),
            transcriptionState: .live
        )
        let directory = meetingStore.incompleteDirectory(for: metadata.id)
        do {
            try meetingStore.write(metadata, incomplete: true)
        } catch {
            rescheduleIdleUnload()
            notify(DictationNotice(
                kind: .failure, topic: recordingDidNotStart,
                message: L10n.tr("Couldn't start recording: %@", String(describing: error.localizedDescription)), reason: .recordingStart
            ))
            return
        }
        let capture = makeMeetingCapture(
            directory,
            preferredInputDeviceID,
            includingSystemAudio,
            { [weak self] levels in
                Task { @MainActor in
                    guard let self else { return }
                    self.liveLevels = levels
                    self.longRecordingPeak = max(self.longRecordingPeak, levels.microphone, levels.system)
                }
            },
            { [weak self] segment in
                Task { @MainActor in self?.segmentReady(segment, for: metadata.id) }
            },
            { [weak self] failure in
                Task { @MainActor in self?.recordingFailed(failure) }
            }
        )
        meetingCapture = capture
        meetingState = .starting
        showStillRecording(nil)
        systemAudioStartFailure = nil
        microphoneStartFailure = nil
        lastAnnouncedHealth = nil
        lastAnnouncedMicrophoneHealth = nil
        lastProbeAt = .now
        silentSystemProbeAt = nil
        liveCaptureHealth = includingSystemAudio ? .verifying : .notRequested
        liveMicrophoneHealth = .verifying
        beginTranscription(for: metadata.id, directory: directory, solo: solo)
        Task { [weak self] in
            do {
                guard self?.pendingRelease != .stopping else { throw CancellationError() }
                try await capture.start()
                await MainActor.run {
                    guard let self else { return }
                    self.liveRecording = metadata
                    self.liveDuration = 0
                    self.liveRecordingStartedAt = .now
                    self.meetingState = .recording
                    guard self.meetingState == .recording else { return }
                    self.longRecordingWatch = LongRecordingWatch()
                    self.longRecordingPeak = 0
                    self.longRecordingLooks = 0
                    self.otherAppUsesMicrophone = false
                    self.watchedRecordingOptions = (includingSystemAudio, solo)
                    self.startLiveDurationTimer()
                }
            } catch {
                await MainActor.run {
                    guard let self else { return }
                    self.meetingCapture = nil
                    let stopped = self.pendingRelease == .stopping
                    self.meetingState = .idle
                    self.liveCaptureHealth = .notRequested
                    self.liveMicrophoneHealth = .idle
                    self.removeTranscription(for: metadata.id)
                    // Nothing was recorded: the directory prepared for it is
                    // not a recording anyone wants back.
                    try? FileManager.default.removeItem(at: directory)
                    if stopped { return }
                    self.notify(DictationNotice(
                        kind: .failure, topic: self.recordingDidNotStart,
                        message: Self.recordingStartFailureMessage(error), reason: .recordingStart
                    ))
                }
            }
        }
    }

    /// End the recording and file it.
    ///
    /// The metadata is written and the directory moved into the list in one
    /// go, so the list never holds a half-written entry. Whatever the recorder
    /// reports — a clean stop, a full disk, a writer that failed — the audio
    /// that reached disk is kept and the reason travels with it.
    public func stopRecording() {
        stopRecording(keepingUntil: nil)
    }

    /// End the recording; with `keepingUntil`, keep only its audio up to that
    /// second, so a silence nobody answered for is not filed.
    private func stopRecording(keepingUntil: TimeInterval?) {
        if meetingState == .starting {
            // An audio start in flight can already have words on disk. Let it return,
            // then file them via the normal stop in meetingState.didSet.
            recordContact = nil
            pendingRelease = .stopping
            screenRecordingCapture?.endCamera()
            return
        }
        if liveRecording?.captureKind == .screen {
            stopScreenRecording()
            return
        }
        guard meetingState == .recording || meetingState == .paused,
              let capture = meetingCapture,
              let live = liveRecording,
              let meetingStore else { return }
        meetingState = .stopping
        stopLiveDurationTimer()
        longRecordingWatch = nil
        if stillRecordingPrompt != .stopped { showStillRecording(nil) }
        let cutFrames = keepingUntil.map { Int(($0 * Double(MeetingWriter.sampleRate)).rounded()) }
        transcription(for: live.id)?.cut = cutFrames
        let directory = meetingStore.incompleteDirectory(for: live.id)
        Task { [weak self] in
            var metadata = live
            let engineReady = await MainActor.run { self?.isEngineReady ?? false }
            metadata.transcriptionState = engineReady ? .live : .waitingForModel
            do {
                let summary = try await capture.stop()
                metadata.duration = summary.duration
                metadata.microphoneDeviceName = summary.microphoneDeviceName
                metadata.microphoneEverDeliveredAudio = summary.microphoneEverDeliveredAudio
                metadata.systemAudio = summary.systemAudio
                metadata.gaps = summary.gaps
                metadata.pauses = summary.pauses
                metadata.endReason = summary.endReason
                if let cutFrames, cutFrames < summary.frameCount {
                    let kept = try MeetingWriter.cut(directory: directory, keepingFrames: cutFrames)
                    let end = Double(kept) / Double(MeetingWriter.sampleRate)
                    metadata.duration = end
                    metadata.gaps = metadata.gaps.compactMap { gap in
                        guard gap.start < end else { return nil }
                        var gap = gap
                        gap.end = min(gap.end, end)
                        return gap
                    }
                }
            } catch {
                metadata.endReason = .writeFailed
            }
            await MainActor.run {
                guard let self else { return }
                do {
                    try meetingStore.write(metadata, incomplete: true)
                    try meetingStore.publish(metadata.id)
                    self.screenRecordingHint = self.screenRecordingHint.afterSaving(metadata)
                    self.announcer.announce(L10n.mac("Saved in Ramble."), urgent: false)
                } catch {
                    self.notify(DictationNotice(
                        kind: .failure,
                        topic: .recordingCutShort,
                        message: L10n.tr("The recording ended, but it couldn’t be saved: %@", String(describing: error.localizedDescription)),
                        reason: .recordingFiling
                    ))
                }
                self.meetingCapture = nil
                self.liveRecording = nil
                self.liveLevels = .silent
                self.liveRecordingStartedAt = nil
                self.liveCaptureHealth = .notRequested
                self.liveMicrophoneHealth = .idle
                self.meetingState = .idle
                if metadata.systemAudio.wasRequested {
                    self.defaults.set(
                        metadata.systemAudio.everDeliveredAudio ? "working" : "unheard",
                        forKey: Self.systemAudioLastResultKey
                    )
                    self.refreshSystemAudioPermission()
                }
                self.reloadRecordings()
                self.lastFinishedRecordingID = metadata.id
                self.finishTranscription(for: metadata.id)
                if let notice = Self.endNotice(for: metadata.endReason) { self.notify(notice) }
            }
        }
    }

    private func stopScreenRecording() {
        guard meetingState == .recording || meetingState == .paused,
              let capture = meetingCapture,
              let screen = screenRecordingCapture,
              let live = liveRecording,
              let meetingStore else { return }
        meetingState = .stopping
        screen.endCamera()
        stopLiveDurationTimer()
        Task { [weak self] in
            var metadata = live
            let engineReady = await MainActor.run { self?.isEngineReady ?? false }
            metadata.transcriptionState = engineReady ? .live : .waitingForModel
            do {
                // Stop the aligned audio first. It flushes the final PCM
                // block into the movie sink before the movie writer seals.
                let summary = try await capture.stop()
                metadata.duration = summary.duration
                metadata.microphoneDeviceName = summary.microphoneDeviceName
                metadata.microphoneEverDeliveredAudio = summary.microphoneEverDeliveredAudio
                metadata.systemAudio = summary.systemAudio
                metadata.gaps = summary.gaps
                metadata.pauses = summary.pauses
                metadata.endReason = summary.endReason
                try await screen.stop()
                metadata.videoFileName = MeetingStore.videoFileName
                metadata.displayName = screen.displayName
            } catch {
                metadata.endReason = .writeFailed
                // A failed movie must not erase the WAV. Keep the local audio
                // recording and show the reason in the library.
                try? await screen.stop()
            }
            await MainActor.run {
                guard let self else { return }
                do {
                    try meetingStore.write(metadata, incomplete: true)
                    try meetingStore.publish(metadata.id)
                    self.announcer.announce(L10n.mac("Saved in Ramble."), urgent: false)
                } catch {
                    self.notify(DictationNotice(
                        kind: .failure,
                        topic: .recordingCutShort,
                        message: L10n.tr("The recording ended, but it couldn’t be saved: %@", String(describing: error.localizedDescription)),
                        reason: .recordingFiling
                    ))
                }
                self.meetingCapture = nil
                self.screenRecordingCapture = nil
                self.screenRecordingDirectory = nil
                self.screenRecordingHUD?.close()
                self.screenRecordingHUD = nil
                self.liveRecording = nil
                self.liveLevels = .silent
                self.liveRecordingStartedAt = nil
                self.liveCaptureHealth = .notRequested
                self.liveMicrophoneHealth = .idle
                self.isCameraChanging = false
                self.meetingState = .idle
                if metadata.systemAudio.wasRequested {
                    self.defaults.set(
                        metadata.systemAudio.everDeliveredAudio ? "working" : "unheard",
                        forKey: Self.systemAudioLastResultKey
                    )
                    self.refreshSystemAudioPermission()
                }
                self.reloadRecordings()
                self.lastFinishedRecordingID = metadata.id
                self.finishTranscription(for: metadata.id)
                if let notice = Self.endNotice(for: metadata.endReason) { self.notify(notice) }
            }
        }
    }

    public func pauseRecording() {
        guard meetingState == .recording, let capture = meetingCapture else { return }
        let id = liveRecording?.id
        Task { [weak self] in
            do {
                if self?.liveRecording?.captureKind == .screen, let screen = self?.screenRecordingCapture {
                    try await screen.pause()
                }
                try await capture.pause()
                let frames = await capture.frameCount
                await MainActor.run {
                    guard let self, self.meetingState == .recording, self.liveRecording?.id == id else { return }
                    self.meetingState = .paused
                    self.liveDuration = Double(frames) / Double(MeetingWriter.sampleRate)
                    self.stopLiveDurationTimer()
                    self.liveLevels = .silent
                    // Pausing is an answer: someone is here.
                    self.longRecordingWatch?.keepGoing(at: self.liveDuration)
                    self.showStillRecording(nil)
                }
            } catch {
                await MainActor.run {
                    self?.notify(DictationNotice(
                        kind: .failure, topic: .recordingTrouble,
                        message: L10n.tr("Couldn't pause the recording."), reason: .recordingPause
                    ))
                }
            }
        }
    }

    public func resumeRecording() {
        guard meetingState == .paused, let capture = meetingCapture else { return }
        let id = liveRecording?.id
        Task { [weak self] in
            do {
                try await capture.resume()
                if self?.liveRecording?.captureKind == .screen, let screen = self?.screenRecordingCapture {
                    do {
                        try await screen.resume()
                    } catch {
                        // The page goes on saying "Paused", so nothing may listen.
                        try? await capture.pause()
                        throw error
                    }
                }
                await MainActor.run {
                    guard let self, self.meetingState == .paused, self.liveRecording?.id == id else { return }
                    self.meetingState = .recording
                    self.liveRecordingStartedAt = .now
                    self.startLiveDurationTimer()
                }
            } catch {
                await MainActor.run {
                    self?.resumePending = false
                    self?.recordContact = nil
                    self?.pendingRelease = nil
                    self?.notify(DictationNotice(
                        kind: .failure, topic: .recordingTrouble,
                        message: Self.recordingStartFailureMessage(error), reason: .recordingResume
                    ))
                }
            }
        }
    }

    public var isRecordingInProgress: Bool {
        meetingState == .recording || meetingState == .paused
    }

    /// A meeting and dictation can run together. Give AppKit one answer,
    /// after both are filed. A slow save vetoes Quit and continues normally.
    /// Whoever asks again within a minute may go: a file that never ends must
    /// not keep Ramble open for good.
    func prepareForTermination(
        timeout: Duration = .seconds(3), confirmStop: () -> Bool,
        reply: @escaping @MainActor (Bool) -> Void
    ) -> NSApplication.TerminateReply {
        guard !terminationPending else { return .terminateLater }
        terminationPending = true
        if (isRecordingInProgress || meetingState == .starting) && !confirmStop() {
            terminationPending = false
            return .terminateCancel
        }
        // Finalize any pending Undo deletion before checking unfinished takes so
        // quit waits for durable delete intents on retired recovery recordings.
        forgetDeleted()
        controller?.isQuitting = true
        recordContact = nil
        if meetingState == .starting || isRecordingInProgress { stopRecording() }
        guard hasUnfinishedRecordings else {
            declinedQuit = nil
            return .terminateNow
        }
        let deadline = ContinuousClock.now + timeout
        let insists = declinedQuit?.allowsRepeat(controller: controller, meetingPending: meetingState != .idle) == true
        Task {
            while hasUnfinishedRecordings && ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(20))
            }
            let ready = !hasUnfinishedRecordings || insists
            declinedQuit = ready ? nil : .init(controller: controller)
            if !ready {
                controller?.isQuitting = false
                terminationPending = false
            }
            reply(ready)
        }
        return .terminateLater
    }

    @ObservationIgnored private var declinedQuit: DictationController.DeclinedQuit?

    private var hasUnfinishedRecordings: Bool {
        meetingState != .idle || controller?.hasUnfinishedTakes == true
    }

    public func reloadRecordings() {
        guard let meetingStore else { return }
        let listed = meetingStore.list()
        if listed != recordings { recordings = listed }
    }

    // MARK: - Imported files

    /// Whether bringing in a file has to ask which language it is in. Only
    /// with the Hebrew model installed: the main model tells its own
    /// languages apart, and a file has no keyboard to follow.
    var importAsksForLanguage: Bool { hebrewModelState.isReady }

    /// The answer the keyboard suggests: Hebrew while it is set to Hebrew.
    var suggestedImportLanguage: RecordingImportLanguage {
        hebrewRule.recognizes ? .hebrew : .automatic
    }

    /// Bring audio or video files into the Library and transcribe them.
    ///
    /// Each becomes a recording at once, with its sound, and its words follow
    /// as they are read. Dictation and recording carry on meanwhile.
    func importFiles(_ files: [URL], language: RecordingImportLanguage = .automatic) {
        guard let importer, !files.isEmpty else { return }
        importer.add(files, language: language)
    }

    /// Files opened from Finder, AirDrop, or another app. A dictionary file
    /// merges directly into the dictionary; audio and video files wait until the window takes them.
    func receiveOpenedFiles(_ files: [URL]) {
        var seen = Set(pendingOpenedFiles.map(\.standardizedFileURL))
        for url in files {
            guard url.isFileURL else { continue }
            if url.pathExtension.lowercased() == "json",
               let data = try? LocalFile.read(url),
               (try? DictionaryTransfer.readBundle(data)) != nil {
                importDictionary(from: data)
                continue
            }
            if seen.insert(url.standardizedFileURL).inserted {
                pendingOpenedFiles.append(url)
            }
        }
    }

    func takePendingOpenedFiles() -> [URL] {
        let files = pendingOpenedFiles
        pendingOpenedFiles = []
        return files
    }

    func reportFilePickerFailure() {
        notify(DictationNotice(
            kind: .failure,
            message: L10n.tr("Couldn't open the selected file."),
            reason: .recordingImport
        ))
    }

    private func startImporter(store: MeetingStore) {
        guard let importRecognizer else { return }
        let importer = RecordingImporter(edges: .init(
            store: store,
            recognizer: importRecognizer,
            modelDirectory: { [weak self] language in
                guard let self else { return nil }
                switch language {
                case .automatic: return self.mainEngineDirectory
                case .hebrew: return self.hebrewModelState.isReady ? self.hebrewEngineDirectory : nil
                }
            },
            standIn: { [weak self] folder in
                guard let self, self.personalModelFolder?.holds(folder) == true else { return nil }
                return self.primaryEngineDirectory
            },
            // Fillers go and the dictionary applies, as in a recording.
            makePipeline: { [weak self] in
                self?.makePipeline(spokenCorrections: false) ?? TextPipeline(replacements: [])
            },
            arbiter: engineArbiter
        ))
        importer.onActivity = { [weak self] activity in
            self?.importActivity = activity
        }
        importer.onImported = { [weak self] metadata in
            guard let self else { return }
            self.loadedTranscripts[metadata.id] = []
            self.reloadRecordings()
            // What was just brought in is what the person came to see: of
            // several files, the first, whose words are the ones arriving.
            if self.importActivity.transcribing == nil, self.importActivity.waiting.isEmpty {
                self.lastFinishedRecordingID = metadata.id
            }
        }
        importer.onTranscript = { [weak self] id, utterances in
            self?.loadedTranscripts[id] = utterances
        }
        importer.onFinished = { [weak self] id in
            guard let self else { return }
            self.reloadRecordings()
            self.indexRecordingInSpotlight(id)
            guard self.recordings.first(where: { $0.id == id })?.transcriptionState == .complete else { return }
            self.notifyRecordingCompleted(id)
            Task { [weak self] in
                await self?.compactAudioIfPossible(for: id, store: store)
                self?.reloadRecordings()
            }
        }
        importer.onFailure = { [weak self] failure, name in
            let message: String
            switch failure {
            case .unreadable:
                message = L10n.tr("Couldn’t read “%@”. Ramble reads audio and video such as M4A, MP3, WAV, MP4 and MOV.", name)
            case .empty:
                message = L10n.tr("“%@” has no sound in it.", name)
            case .cannotStore:
                message = L10n.mac("Couldn’t add “%@” to Ramble.", name)
            }
            self?.notify(DictationNotice(kind: .failure, message: message, reason: .recordingImport))
        }
        self.importer = importer
        // Whatever a quit interrupted. It waits here until its model is ready.
        importer.resume(recordings)
    }

    /// A quit can come before the last words of a recording are written. One
    /// voice is read from its sound again, and the recording stays marked until
    /// that is done, so another quit costs nothing. The rest says that its
    /// transcript did not finish. Only at launch: nothing recorded in this run
    /// is being transcribed yet.
    private func takeUpInterruptedRecordings(in store: MeetingStore) {
        for var recording in recordings where !recording.isImported {
            guard recording.transcriptionState == .live || recording.transcriptionState == .waitingForModel
            else { continue }
            recording.transcriptionState = .partial
            if canTranscribeAgain(recording) {
                importer?.again(recording)
            } else {
                try? store.write(recording)
            }
        }
        reloadRecordings()
    }

    /// Whether the words of a recording are being written now, or will be when
    /// its turn comes. Until then nothing else may change them: it would be
    /// written over.
    func areWordsComing(for id: UUID) -> Bool {
        transcription(for: id) != nil || RecordingsPlaceholder.importing(id, activity: importActivity) != nil
    }

    /// Whether a transcript that did not finish can be read from the sound once
    /// more: one voice stream, with its sound still whole. The two sides of a
    /// call are told apart only while it is recorded, and so are other
    /// people's words when Voice Lock leaves them out of a voice note.
    public func canTranscribeAgain(_ recording: MeetingRecordingMetadata) -> Bool {
        switch recording.transcriptionState {
        case .none, .partial, .failed: break
        case .live, .complete, .waitingForModel: return false
        }
        guard importer != nil, !recording.isMeeting,
              recording.isImported || !isVoiceLockActive,
              !areWordsComing(for: recording.id),
              // Its voices are being told apart, and that ends in the words too.
              diarizingRecordingID != recording.id
        else { return false }
        return meetingStore?.rawAudioURL(for: recording.id) != nil
    }

    public func transcribeAgain(_ id: UUID) {
        guard let recording = recordings.first(where: { $0.id == id }), canTranscribeAgain(recording) else { return }
        importer?.again(recording)
    }

    public func recordingAudioURL(_ id: UUID) -> URL? {
        meetingStore?.audioURL(for: id)
    }

    public func recordingVideoURL(_ id: UUID) -> URL? {
        meetingStore?.videoURL(for: id)
    }

    public func recordingPeaksURL(_ id: UUID) -> URL? {
        meetingStore?.peaksURL(for: id)
    }

    public func recordingBytes(_ id: UUID) -> Int64? {
        meetingStore?.bytes(for: id)
    }

    public func renameRecording(_ id: UUID, title: String?) {
        guard let meetingStore else { return }
        do {
            try meetingStore.rename(id, title: title)
            reloadRecordings()
            indexRecordingInSpotlight(id)
        } catch {
            notify(DictationNotice(kind: .failure, message: L10n.tr("Couldn't rename the recording."), reason: .fileOperation))
        }
    }

    /// Move a selection as one library operation. Reloading once matters: a
    /// multi-selection must not collapse and rebuild the list after every row.
    public func trashRecordings(_ ids: Set<UUID>) {
        guard let meetingStore, !ids.isEmpty else { return }
        var gone: [UUID] = []
        for id in ids {
            // A file still being transcribed stops being transcribed.
            importer?.cancel(id)
            if (try? meetingStore.trash(id)) != nil { gone.append(id) }
        }
        // Its words have nowhere to go any more.
        for id in gone { removeTranscription(for: id) }
        SpotlightIndexer.remove(identifiers: gone.map { SpotlightIndexer.recordingIdentifier(for: $0) })
        reloadRecordings()
        if gone.count < ids.count {
            notify(DictationNotice(kind: .failure, message: L10n.tr("Couldn't move the recording to the Trash."), reason: .fileOperation))
        }
    }

    public func revealRecording(_ id: UUID) {
        guard let meetingStore else { return }
        let target = meetingStore.videoURL(for: id)
            ?? meetingStore.audioURL(for: id)
            ?? meetingStore.directory(for: id)
        NSWorkspace.shared.activateFileViewerSelecting([target])
    }

    // MARK: - Live transcript

    /// The transcript for a recording — live while it is being made or
    /// drained, from disk otherwise (see `loadTranscript`).
    public func transcript(for id: UUID) -> [MeetingUtterance] {
        transcription(for: id)?.words ?? loadedTranscripts[id] ?? []
    }

    public func loadTranscript(_ id: UUID) {
        // A file being transcribed is shown from memory, piece by piece.
        guard transcription(for: id) == nil, id != importActivity.transcribing, let meetingStore else { return }
        loadedTranscripts[id] = meetingStore.transcript(for: id)?.utterances ?? []
    }

    /// Host-only and concealed, like every copy this app makes: a meeting
    /// transcript is precisely what Universal Clipboard must never carry off.
    @discardableResult
    public func copyTranscript(_ id: UUID) -> Bool {
        let words = plainTranscript(id)
        guard !words.isEmpty else { return false }
        do {
            try copyText(words)
            return true
        } catch {
            notify(DictationNotice(kind: .failure, message: L10n.tr("Couldn't copy the transcript."), reason: .clipboard))
            return false
        }
    }

    /// The words of a recording, with who said them; empty while there are none.
    func plainTranscript(_ id: UUID) -> String {
        var utterances = transcript(for: id)
        // One that was never opened has its words on disk only.
        if utterances.isEmpty { utterances = meetingStore?.transcript(for: id)?.utterances ?? [] }
        guard !utterances.isEmpty else { return "" }
        let recording = recordings.first { $0.id == id }
        // The page of a short note shows no name over its words, so a copy has none either.
        // While it is still recorded, or once somebody else is in it, the names stay.
        let isNote = recording.map {
            utterances.allSatisfy { $0.channel == .microphone } && Talk.isNote(
                $0,
                people: Talk.people(in: utterances),
                letters: utterances.reduce(0) { $0 + $1.text.count },
                moments: momentFlags(for: id).count
            )
        } ?? false
        return MeetingTranscriptFormatter.plainText(
            utterances,
            speakers: !(recording?.isImported ?? false) && !isNote,
            speakerNames: recording?.speakerNames ?? [:]
        )
    }

    /// Generates and persists a structured on-device summary for a recording
    /// using Apple's Foundation Models. Nothing leaves this Mac.
    public func summarizeRecording(_ id: UUID) {
        guard summarizingRecordingID == nil else { return }
        guard intelligence.isAvailable else {
            notify(DictationNotice(
                kind: .warning,
                message: L10n.tr("On-device Apple Intelligence is not available on this Mac.")
            ))
            return
        }
        let utterances = transcript(for: id)
        guard !utterances.isEmpty else { return }
        let recording = recordings.first { $0.id == id }
        let imported = recording?.isImported ?? false
        let plain = MeetingTranscriptFormatter.plainText(
            utterances,
            speakers: !imported,
            speakerNames: recording?.speakerNames ?? [:]
        )
        let title = recording?.title
        let intelligence = self.intelligence
        summarizingRecordingID = id
        Task { [weak self] in
            defer { self?.summarizingRecordingID = nil }
            do {
                let summary = try await intelligence.summarize(transcript: plain, title: title)
                guard let self, let store = self.meetingStore, var metadata = store.metadata(for: id) else { return }
                metadata.summary = summary
                try store.write(metadata)
                self.recordings = store.list()
                self.indexRecordingInSpotlight(id)
            } catch {
                self?.notify(DictationNotice(
                    kind: .failure,
                    message: L10n.tr("Couldn't summarize this recording: %@", error.localizedDescription)
                ))
            }
        }
    }

    @discardableResult
    public func copySummary(_ id: UUID) -> Bool {
        guard let summary = recordings.first(where: { $0.id == id })?.summary else { return false }
        do {
            try copyText(summary.markdown)
            return true
        } catch {
            notify(DictationNotice(kind: .failure, message: L10n.tr("Couldn't copy the summary."), reason: .clipboard))
            return false
        }
    }

    /// Copies structured Markdown (metadata, optional summary, and full
    /// speaker-labeled transcript) formatted for AI coding and writing agents.
    ///
    /// A screen recording takes its pictures along: "this one jumps away" says
    /// nothing without them. The film is looked through first, so the words are
    /// on the clipboard at once and say where the pictures will be. A moment
    /// later each picture stands under its sentence, unless the person has
    /// copied something else by then.
    public func copyForAgent(_ id: UUID) {
        guard let recording = recordings.first(where: { $0.id == id }) else { return }
        let utterances = transcript(for: id)
        agentPictures?.cancel()
        agentPictures = nil
        guard recording.captureKind == .screen, !utterances.isEmpty,
              let film = recordingVideoURL(id), let store = meetingStore else {
            copyForAgent(MeetingTranscriptFormatter.agentMarkdown(metadata: recording, utterances: utterances))
            return
        }
        let folder = store.directory(for: id).appending(path: FilmPictures.folderName, directoryHint: .isDirectory)
        copyForAgent(MeetingTranscriptFormatter.agentMarkdown(
            metadata: recording, utterances: utterances, picturesOnTheirWayTo: folder.path
        ))
        let copied = NSPasteboard.general.changeCount
        agentPictures = Task { [weak self] in
            // A film that can't be read gives none, and then the text doesn't
            // promise them any more.
            let pictures = try? await Task.detached(priority: .userInitiated) {
                try await FilmPictures.make(from: film, for: utterances, in: folder)
            }.value
            guard let self, !Task.isCancelled, NSPasteboard.general.changeCount == copied else { return }
            self.copyForAgent(MeetingTranscriptFormatter.agentMarkdown(
                metadata: recording, utterances: utterances, pictures: pictures ?? [:]
            ))
        }
    }

    private func copyForAgent(_ markdown: String) {
        do {
            try copyText(markdown)
        } catch {
            notify(DictationNotice(kind: .failure, message: L10n.tr("Couldn’t copy it for an AI app."), reason: .clipboard))
        }
    }

    // MARK: - Still recording?

    /// One look a second while an audio recording runs.
    private func lookAtLongRecording(id: UUID?) async {
        guard longRecordingWatch != nil, let id, liveRecording?.id == id else { return }
        longRecordingLooks += 1
        if longRecordingLooks % 3 == 1 {
            let probe = otherMicrophoneProbe
            otherAppUsesMicrophone = await Task.detached(priority: .utility) { probe() }.value
            guard meetingState == .recording, liveRecording?.id == id else { return }
        }
        let heard = longRecordingPeak >= LongRecordingWatch.soundPeak
        longRecordingPeak = 0
        observeLongRecording(at: liveDuration, heard: heard, otherAppUsesMicrophone: otherAppUsesMicrophone)
    }

    /// What the watch decides at `time`, carried out. Separate from the
    /// timer so tests can drive the recording's clock.
    func observeLongRecording(at time: TimeInterval, heard: Bool, otherAppUsesMicrophone: Bool) {
        guard meetingState == .recording,
              let decision = longRecordingWatch?.observe(at: time, heard: heard, otherAppUsesMicrophone: otherAppUsesMicrophone)
        else { return }
        switch decision {
        case .none:
            break
        case let .ask(reason):
            showStillRecording(.question(callEnded: reason == .callEnded))
        case .withdraw:
            showStillRecording(nil)
        case let .stop(keepingUntil):
            stopRecording(keepingUntil: keepingUntil)
            showStillRecording(.stopped)
        }
    }

    /// The person answered Keep going.
    func keepRecording() {
        longRecordingWatch?.keepGoing(at: liveDuration)
        showStillRecording(nil)
    }

    /// The person answered Stop: an ordinary stop, nothing cut.
    func stopRecordingFromQuestion() {
        showStillRecording(nil)
        stopRecording()
    }

    /// One tap after the recording stopped itself: record again, the same way.
    func continueAfterQuietStop() {
        let options = watchedRecordingOptions ?? (systemAudio: false, solo: false)
        showStillRecording(nil)
        guard meetingState == .idle else { return }
        startRecording(includingSystemAudio: options.systemAudio, solo: options.solo)
    }

    private func showStillRecording(_ prompt: StillRecordingPrompt?) {
        guard prompt != stillRecordingPrompt else { return }
        stillRecordingPrompt = prompt
        if let stillRecordingPresenter {
            stillRecordingPresenter(prompt)
            return
        }
        switch prompt {
        case nil:
            stillRecordingBanner.close()
        case let .question(callEnded):
            stillRecordingBanner.show(.question(
                callEnded: callEnded,
                onKeepGoing: { [weak self] in self?.keepRecording() },
                onStop: { [weak self] in self?.stopRecordingFromQuestion() }
            ))
        case .stopped:
            stillRecordingBanner.show(.stopped(
                onContinue: { [weak self] in self?.continueAfterQuietStop() },
                onDismiss: { [weak self] in self?.showStillRecording(nil) }
            ))
        }
    }

    // MARK: - Botless Call Detection & Local Spotlight Indexing

    private func reconcileCallDetector() {
        guard detectCalls else {
            callDetector.stop()
            callDetectionBanner.close()
            return
        }
        callDetector.start(
            isOpenRambleBusy: { [weak self] in
                guard let self else { return true }
                return self.dictationState != .idle || self.meetingState != .idle
            },
            onPresent: { [weak self] appName in
                guard let self else { return }
                self.callDetectionBanner.show(
                    appName: appName,
                    onRecord: { [weak self] in
                        self?.callDetector.dismissCurrentCall()
                        self?.startRecording()
                    },
                    onDismiss: { [weak self] in
                        self?.callDetector.dismissCurrentCall()
                    }
                )
            },
            onDismiss: { [weak self] in
                self?.callDetectionBanner.close()
            }
        )
    }

    public func openSpotlightItem(uniqueIdentifier: String) -> Bool {
        guard let reference = SpotlightIndexer.parseIdentifier(uniqueIdentifier) else { return false }
        switch reference {
        case let .recording(id), let .dictation(id), let .take(id):
            pendingSpotlightItemID = id
            return true
        }
    }

    /// Something found in Spotlight was deleted here. It leaves the index too:
    /// earlier versions left things there.
    func sayGoneFromSpotlight(_ id: UUID) {
        SpotlightIndexer.remove(identifiers: [
            SpotlightIndexer.dictationIdentifier(for: id), SpotlightIndexer.recordingIdentifier(for: id),
        ])
        notify(DictationNotice(kind: .info, message: L10n.mac("It is no longer in Ramble.")), on: .home)
    }

    public func takePendingSpotlightItemID() -> UUID? {
        defer { pendingSpotlightItemID = nil }
        return pendingSpotlightItemID
    }

    func indexDictationInSpotlight(_ entry: HistoryEntry) {
        guard spotlightIndexingEnabled else { return }
        SpotlightIndexer.indexDictation(id: entry.id, text: entry.text, date: entry.date)
    }

    /// What leaves History leaves Spotlight, however it went: deleted, grown
    /// too old, or over the limit. The two lists are compared beside the main
    /// thread, because nearly every change only adds a take to a long one.
    private func takeOutOfSpotlight(whatLeft before: [HistoryEntry]) {
        guard spotlightIndexingEnabled, !before.isEmpty else { return }
        let now = history
        Task.detached(priority: .utility) {
            let gone = DictationHistoryStore.gone(from: before, to: now)
            SpotlightIndexer.remove(identifiers: gone.map { SpotlightIndexer.dictationIdentifier(for: $0) })
        }
    }

    func indexRecordingInSpotlight(_ id: UUID) {
        guard spotlightIndexingEnabled, let store = meetingStore, let metadata = store.metadata(for: id) else { return }
        let utterances = loadedTranscripts[id] ?? store.transcript(for: id)?.utterances ?? []
        let plain = MeetingTranscriptFormatter.plainText(
            utterances,
            speakers: !metadata.isImported,
            speakerNames: metadata.speakerNames
        )
        let title = RecordingTime.title(of: metadata)
        SpotlightIndexer.indexRecording(
            id: metadata.id,
            title: title,
            transcript: plain,
            summary: metadata.summary,
            speakers: Array(metadata.speakerNames.values),
            date: metadata.startedAt
        )
    }

    private func reindexAllInSpotlight() {
        guard spotlightIndexingEnabled else { return }
        for entry in history {
            indexDictationInSpotlight(entry)
        }
        for recording in recordings {
            indexRecordingInSpotlight(recording.id)
        }
    }

    /// Receives a dictated take handed off locally from OpenRamble for iPhone
    /// over Apple Continuity Handoff (Bluetooth LE / peer-to-peer Wi-Fi, zero cloud).
    public func receiveHandoffTake(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if recoveredEntryID != nil { waitingWords = nil }
        recoveredText = trimmed
        do {
            try HostOnlyPasteboard().copyHostOnly(trimmed)
            let chord = lastTakeShortcut?.displayString ?? KeyCombination.controlCommandV.displayString
            notify(DictationNotice(
                kind: .info,
                topic: .fromIPhone,
                message: L10n.tr("Dictation received from iPhone and copied. Press %@ to paste.", chord)
            ))
        } catch {
            notify(DictationNotice(
                kind: .info,
                topic: .fromIPhone,
                message: L10n.tr("Dictation received from iPhone.")
            ))
        }
    }

    /// Starts or finishes an on-device voice edit of the currently selected text.
    public func handleEditSelectionShortcut() {
        if isEditingSelection, dictationState == .listening || dictationState == .preparing {
            controller?.stopHandsFree()
            return
        }
        guard dictationState == .idle else { return }
        guard isDictationReady else {
            notify(DictationNotice(
                kind: .warning,
                topic: .cannotRewrite,
                message: L10n.tr("Finish setup before editing selected text by voice.")
            ))
            return
        }
        guard intelligence.isAvailable else {
            notify(DictationNotice(
                kind: .warning,
                topic: .cannotRewrite,
                message: L10n.tr("On-device Apple Intelligence is not available on this Mac.")
            ))
            return
        }
        guard let selected = focusedFieldReader.selectedText(), !selected.isEmpty else {
            let chord = editSelectionShortcut?.displayString ?? KeyCombination.controlCommandE.displayString
            notify(DictationNotice(
                kind: .info,
                topic: .cannotRewrite,
                message: L10n.tr("Select text first, then press %@ and say how to edit it.", chord)
            ))
            return
        }
        let intelligence = self.intelligence
        let selectedIn = targetApplicationSnapshot()
        isEditingSelection = true
        controller?.transformBeforeInsert = { [weak self] instruction, target in
            guard let self, target == selectedIn else { throw TextInsertionError.targetChanged }
            if !self.isTakeWaiting {
                (self.overlay as? any LivePreviewPresenting)?.setLivePreview(L10n.tr("Editing selection on this Mac"))
            }
            // The selection can change during either recognition or rewriting.
            @MainActor func checkSelection() throws {
                guard self.targetApplicationSnapshot() == selectedIn,
                      self.focusedFieldReader.selectedText() == selected
                else { throw TextInsertionError.targetChanged }
            }
            try checkSelection()
            let revision = try await intelligence.rewrite(text: selected, instruction: instruction)
            try Task.checkCancellation()
            try checkSelection()
            return revision
        }
        syncStreamLongTakes()
        controller?.begin(
            handsFree: true,
            isEnabled: isDictationReady,
            isModelReady: modelState.isReady
        )
        (overlay as? any LivePreviewPresenting)?.setLivePreview(L10n.tr("Say how to edit the selection"))
    }

    // MARK: - Leaving the Mac

    /// The name a file takes when it leaves: the person's own title, or the
    /// date they would recognise it by.
    public func exportName(_ id: UUID) -> String {
        let recording = recordings.first { $0.id == id } ?? liveRecording
        return MeetingExportNaming.fileName(
            recording?.title ?? "",
            fallback: RecordingTime.moment(recording?.startedAt ?? Date())
        )
    }

    /// The transcript as Markdown, with the one line that must survive being
    /// pasted somewhere else: that the other side was never captured.
    public func transcriptMarkdown(_ id: UUID) -> String? {
        let utterances = transcript(for: id)
        guard !utterances.isEmpty, let recording = recordings.first(where: { $0.id == id }) else { return nil }
        let subtitle = [
            recording.startedAt.formatted(Date.FormatStyle(date: .long, time: .shortened, locale: L10n.shared.language.locale)),
            RecordingTime.brief(recording.duration),
            RecordingsPlaceholder.kind(of: recording),
        ].joined(separator: " · ")
        return MeetingTranscriptFormatter.markdown(
            utterances,
            title: RecordingTime.title(of: recording),
            subtitle: subtitle,
            note: RecordingsPlaceholder.degradedNote(for: recording),
            speakers: !recording.isImported,
            speakerNames: recording.speakerNames
        )
    }

    public func exportTranscript(_ id: UUID, to url: URL) {
        guard let markdown = transcriptMarkdown(id) else { return }
        do {
            try markdown.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            notify(DictationNotice(kind: .failure, message: L10n.tr("Couldn't save the transcript."), reason: .export))
        }
    }

    /// Encode the recording to m4a at `url`. Long enough on a two-hour
    /// meeting to need a progress figure and a way out of it.
    public func exportAudio(_ id: UUID, to url: URL) {
        guard let source = recordingAudioURL(id), audioExportProgress == nil else { return }
        audioExportProgress = 0
        audioExportCancelled.value = false
        let cancelled = audioExportCancelled
        Task { [weak self] in
            do {
                let report: @Sendable (Double) -> Void = { [weak self] progress in
                    Task { @MainActor in self?.audioExportProgress = progress }
                }
                do {
                    try await Self.encode(from: source, to: url, cancelled: cancelled, progress: report)
                } catch let failure as MeetingAudioExporter.Failure {
                    // Compaction can replace the WAV after Save but before the
                    // background encoder opens it. Retry only that transition.
                    guard case .unreadable = failure,
                          let archive = self?.recordingAudioURL(id), archive != source else { throw failure }
                    try await Self.encode(from: archive, to: url, cancelled: cancelled, progress: report)
                }
                await MainActor.run { self?.audioExportProgress = nil }
            } catch MeetingAudioExporter.Failure.cancelled {
                await MainActor.run { self?.audioExportProgress = nil }
            } catch {
                await MainActor.run {
                    self?.audioExportProgress = nil
                    self?.notify(DictationNotice(kind: .failure, message: L10n.tr("Couldn't save the audio."), reason: .export))
                }
            }
        }
    }

    public func cancelAudioExport() {
        audioExportCancelled.value = true
    }

    /// Copy a finished local movie through the Save panel's destination. The
    /// source is never opened as a remote asset and a failed copy leaves no
    /// partial export behind.
    public func exportVideo(_ id: UUID, to destination: URL) {
        guard let source = recordingVideoURL(id), source.isFileURL else { return }
        Task { [weak self] in
            do {
                try await Task.detached(priority: .userInitiated) {
                    // Beside the destination first: a copy that fails half way
                    // leaves the file that was there.
                    let files = FileManager.default
                    let folder = try files.url(
                        for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true
                    )
                    defer { try? files.removeItem(at: folder) }
                    let copy = folder.appending(path: destination.lastPathComponent, directoryHint: .notDirectory)
                    try files.copyItem(at: source, to: copy)
                    if files.fileExists(atPath: destination.path) {
                        _ = try files.replaceItemAt(destination, withItemAt: copy)
                    } else {
                        try files.moveItem(at: copy, to: destination)
                    }
                }.value
            } catch {
                self?.notify(DictationNotice(kind: .failure, message: L10n.tr("Couldn't save the video."), reason: .export))
            }
        }
    }

    private static func encode(
        from source: URL,
        to destination: URL,
        cancelled: UncheckedBox<Bool>,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        try await Task.detached(priority: .userInitiated) {
            try MeetingAudioExporter.export(
                from: source,
                to: destination,
                isCancelled: { cancelled.value },
                progress: progress
            )
        }.value
    }

    /// Take the held segments up again after failures paused the queue.
    public func resumeTranscription() {
        guard let job = transcriptions.last else { return }
        job.paused = false
        Task { await job.queue.resume() }
    }

    private func noteAudienceChanged() {
        guard let meetingCapture, let job = transcriptions.last, job.audience != nil else { return }
        let boundary = meetingCapture.recordedThrough
        let choice: NoteAudience.Requirement = isVoiceLockActive
            ? .owner(lesson: voiceLessonRevision)
            : .everyone
        job.audience?.change(at: boundary, to: choice)
    }

    func noteReference(for id: UUID, frames: Range<Int>) -> VoiceLockProfile? {
        guard let job = transcription(for: id), let input = job.input,
              case let .owner(lesson)? = job.audience?.requirement(for: frames),
              lesson == voiceLessonRevision else { return nil }
        let ready = voiceLockProfiles.filter { $0.value.isReady(requiredSeconds: voiceLockGate.requiredEnrolledSeconds) }
        // One lesson travels with the speaker. Older installs sometimes
        // have several. Never guess which person a missing input meant.
        if ready.count <= 1 { return ready.values.first }
        let devices = input.microphoneUIDs(in: frames)
        var selected: VoiceLockProfile?
        for device in devices {
            guard let device, let profile = ready[VoiceLockProfileStore.deviceKey(for: device)],
                  selected == nil || selected == profile else { return nil }
            selected = profile
        }
        return selected
    }

    /// Only speech recorded for everyone can skip the check. Never enroll
    /// from a note or compare old speech against a replacement lesson.
    private func noteDecision(
        for id: UUID, segment: MeetingSegmentRef, words: [ASRResult.Word], samples: [Float]
    ) async -> VoiceLockWordFilterResult? {
        guard let noteAudience = transcription(for: id)?.audience else { return .unavailable }
        switch noteAudience.requirement(for: segment.startFrame..<segment.endFrame) {
        case .everyone: return nil
        case .unavailable: return .unavailable
        case let .owner(lesson):
            guard lesson == voiceLessonRevision, !samples.isEmpty,
                  diarizationModelState.isReady, let modelDir = diarizationModelDirectory else { return .unavailable }
            let stats = await Task.detached(priority: .userInitiated) {
                VoiceLockGate.analyzeAudio(samples: samples)
            }.value
            guard transcription(for: id) != nil, lesson == voiceLessonRevision,
                  let profile = noteReference(for: id, frames: segment.startFrame..<segment.endFrame)
            else { return .unavailable }
            let answer = await compareWords(words, audio: samples, stats: stats, profile: profile, modelDirectory: modelDir)
            guard transcription(for: id) != nil, lesson == voiceLessonRevision else { return .unavailable }
            return answer
        }
    }

    private func beginTranscription(for id: UUID, directory: URL, solo: Bool = false) {
        guard let meetingStore else { return }
        let incompleteAudio = directory.appending(path: MeetingWriter.audioFileName, directoryHint: .notDirectory)
        let transcriber = self.transcriber
        // Fillers go, as in dictation; "scratch that" stays, because in a
        // meeting it is something a person said about their own words.
        let pipeline = makePipeline(spokenCorrections: false)
        let arbiter = engineArbiter
        let readings = RecordingPieces()
        let queue = MeetingTranscriptionQueue(
            read: { segment in
                // The file moves out of .incomplete/ when the recording ends;
                // resolve where it is now, every time.
                let url = meetingStore.audioURL(for: id) ?? incompleteAudio
                let reader = MeetingPCMWindowReader(url: url)
                do {
                    return try reader.read(segment)
                } catch MeetingPCMWindowReader.Failure.shortRead {
                    // A recording cut after a silence nobody answered for
                    // can end inside a segment handed over before the cut.
                    let available = MeetingWriter.frameCount(at: url) - segment.startFrame
                    guard available > 0 else { return [] }
                    return try reader.read(channel: segment.channel, startFrame: segment.startFrame, frameCount: min(available, segment.frameCount))
                }
            },
            decodeSegment: { [weak self] segment, samples in
                guard let transcriber else { throw ASREngineError.modelsNotLoaded }
                let result = try await transcriber.transcribe(
                    samples: samples,
                    shouldYield: { arbiter.isDictationActiveNow }
                )
                if solo {
                    guard let self else { return "" }
                    let decision = await self.noteDecision(for: id, segment: segment, words: result.words, samples: samples)
                    // The Lock's decision belongs to this piece alone.
                    if decision != nil { await readings.forget(segment.channel) }
                    switch decision {
                    case nil: break
                    case .passThrough(.speakerMatched): return pipeline.run(result.text).output.text
                    case let .keepSubset(indices):
                        let words = indices.compactMap { result.words.indices.contains($0) ? result.words[$0].text : nil }
                        return pipeline.run(words.joined(separator: " ")).output.text
                    case .unavailable, .passThrough(.similarityUnavailable), .passThrough(.profileNotReady):
                        throw MeetingTranscriptionQueue.VoiceNotCompared()
                    case .suppressAll, .passThrough: return ""
                    }
                }
                // The same dictionary and typography as dictation; the
                // trailing command a dictation may end with is not a thing a
                // meeting says.
                let checked = try await readings.checked(
                    result, segment: segment, samples: samples, recognizer: transcriber,
                    shouldYield: { arbiter.isDictationActiveNow }
                )
                return pipeline.run(checked.text).output.text
            },
            awaitTurn: { await arbiter.awaitMeetingTurn() },
            emit: { [weak self] segment, outcome in
                if case .failed = outcome { await readings.forget(segment.channel) }
                await self?.segmentDecoded(segment, outcome, for: id)
            },
            shouldRetry: { error in
                if let asr = error as? ASREngineError {
                    return asr == .cancelled || asr == .modelsNotLoaded
                }
                return error is CancellationError
            }
        )
        transcriptions.append(RecordingTranscription(id: id, queue: queue, input: solo ? meetingCapture : nil))
        noteAudienceChanged()
        lessons?.look()
        // The engine is wanted now and stays until this is done.
        shouldStayUnloadedUntilUse = false
        prepareEngineIfIdleAndCold()
        rescheduleIdleUnload()
    }

    private func removeTranscription(for id: UUID) {
        guard let index = transcriptions.firstIndex(where: { $0.id == id }) else { return }
        transcriptions.remove(at: index)
        if transcriptions.isEmpty { applyPendingModelSwitch() }
        lessons?.look()
        everydayLips?.look()
        rescheduleIdleUnload()
    }

    private func segmentReady(_ segment: MeetingSegmentRef, for id: UUID) {
        guard let job = transcription(for: id), !job.isPastCut(segment) else { return }
        job.pendingFrames += segment.frameCount
        // A stop can overtake the hop to the queue. Keep the last submission
        // so the final drain includes every segment handed to us in order.
        let previous = job.submission
        let queue = job.queue
        job.submission = Task {
            await previous?.value
            await queue.submit(segment)
        }
    }

    private func segmentDecoded(_ segment: MeetingSegmentRef, _ outcome: MeetingTranscriptionQueue.Outcome, for id: UUID) {
        guard let job = transcription(for: id) else { return }
        job.pendingFrames -= segment.frameCount
        guard !job.isPastCut(segment) else { return }
        let rate = Double(MeetingWriter.sampleRate)
        let start = Double(segment.startFrame) / rate
        let end = Double(segment.endFrame) / rate
        let piece: MeetingUtteranceAssembler.Segment
        switch outcome {
        case let .decoded(text):
            piece = .init(channel: segment.channel, start: start, end: end, text: text)
        case .failed:
            piece = .init(channel: segment.channel, start: start, end: end, text: "", isFailed: true)
        }
        job.closed += job.assembler.append(piece)
        publishTranscript(job)
        Task { job.paused = await job.queue.isPaused }
    }

    @discardableResult
    private func publishTranscript(_ job: RecordingTranscription) -> Bool {
        job.words = job.closed + (job.assembler.pending.map { [$0] } ?? [])
        guard let meetingStore else { return false }
        do {
            try meetingStore.write(
                MeetingTranscript(utterances: job.words),
                for: job.id,
                incomplete: !meetingStore.isPublished(job.id)
            )
            return true
        } catch {
            // Text that cannot be written is text that would be lost at quit.
            // Said once; the audio is still being recorded regardless.
            if !job.writeFailureReported {
                job.writeFailureReported = true
                notify(DictationNotice(
                    kind: .warning, topic: .recordingTrouble,
                    message: L10n.tr("The transcript can't be saved. The recording continues.")
                ))
            }
            return false
        }
    }

    /// After the recording is filed: let the backlog drain, close the last
    /// paragraph, and say on disk how it went.
    private func finishTranscription(for id: UUID) {
        guard let job = transcription(for: id), let meetingStore else { return }
        Task { [weak self] in
            while true {
                let last = job.submission
                await last?.value
                await job.queue.drain()
                if last == job.submission { break }
            }
            // A recording moved to the Trash must never be written back.
            guard let self, self.transcription(for: id) === job else { return }
            job.closed += job.assembler.flush()
            let saved = self.publishTranscript(job)
            // Resuming a queue processes the held segments. It cannot fill
            // earlier gaps. Keep the raw sound for a deliberate retry.
            let complete = saved && job.pendingFrames == 0 && !job.words.contains(where: \.isFailed)
            var filed = false
            if var metadata = meetingStore.metadata(for: id) {
                metadata.transcriptionState = complete ? .complete : .partial
                filed = (try? meetingStore.write(metadata)) != nil
            }
            self.loadedTranscripts[id] = job.words
            self.removeTranscription(for: id)
            self.evaluateVoiceUpgradeOffer()
            self.reloadRecordings()
            self.indexRecordingInSpotlight(id)
            if complete && filed {
                self.notifyRecordingCompleted(id)
                await self.compactAudioIfPossible(for: id, store: meetingStore)
                self.reloadRecordings()
            }
        }
    }

    /// Announces a finished local recording on this Mac only (zero network),
    /// so local AI bridges or automations can react immediately without polling.
    private func notifyRecordingCompleted(_ id: UUID) {
        meetingStore?.markCompleted(id)
        let name = Notification.Name.said(LocalNotice.recordingCompleted)
        if let distributed = keyboardNotifications as? DistributedNotificationCenter {
            distributed.postNotificationName(name, object: id.uuidString, userInfo: nil, deliverImmediately: true)
        } else {
            keyboardNotifications.post(name: name, object: id.uuidString, userInfo: nil)
        }
    }

    /// Once the transcript is complete, the PCM source has done its job. A
    /// compact AAC archive keeps the same channels for playback and export,
    /// while avoiding hundreds of megabytes of raw 16-bit samples on long
    /// recordings. The source is removed only after the archive closes and is
    /// moved into place successfully.
    private func compactAudioIfPossible(for id: UUID, store: MeetingStore) async {
        guard !audioCompactionInFlight.contains(id),
              let source = store.rawAudioURL(for: id),
              source.isFileURL else { return }
        audioCompactionInFlight.insert(id)
        defer { audioCompactionInFlight.remove(id) }

        let destination = store.directory(for: id)
            .appending(path: "\(MeetingStore.compressedAudioFileName).incomplete", directoryHint: .notDirectory)
        let archive = store.directory(for: id)
            .appending(path: MeetingStore.compressedAudioFileName, directoryHint: .notDirectory)
        do {
            try? FileManager.default.removeItem(at: destination)
            try await Task.detached(priority: .utility) {
                try MeetingAudioExporter.archive(from: source, to: destination)
            }.value
            try? FileManager.default.removeItem(at: archive)
            try FileManager.default.moveItem(at: destination, to: archive)
            try FileManager.default.removeItem(at: source)
        } catch {
            try? FileManager.default.removeItem(at: destination)
        }
    }

    private func recordingFailed(_ failure: MeetingCapture.Failure) {
        diagnostics.record(.recordingFailed)
        switch failure {
        case .diskFull, .writeFailed:
            // The recorder has already stopped writing on its own. End the
            // recording so what reached disk is filed and listed; the notice
            // that follows says why.
            stopRecording()
        case let .microphone(reason):
            microphoneStartFailure = Self.describe(reason)
            let isMeeting = liveRecording?.isMeeting == true || liveCaptureHealth != .notRequested
            let message = isMeeting
                ? L10n.tr("Your microphone isn’t being recorded (%@). The others in the call still are.", String(describing: Self.describe(reason)))
                : L10n.tr("The microphone stopped (%@).", String(describing: Self.describe(reason)))
            notify(DictationNotice(kind: .warning, topic: .recordingTrouble, message: message))
        case let .systemAudio(reason):
            systemAudioStartFailure = Self.describe(reason)
            notify(DictationNotice(
                kind: .warning,
                topic: .recordingTrouble,
                message: L10n.tr("The others in the call aren’t being recorded (%@). Only your microphone is.", String(describing: Self.describe(reason)))
            ))
        case .notIdle, .notRecording, .cannotCreateDirectory:
            notify(DictationNotice(
                kind: .failure, topic: .recordingTrouble,
                message: L10n.tr("Recording failed: %@", String(describing: failure)), reason: .recordingFailed
            ))
        }
    }

    private static func describe(_ reason: MeetingSourceFailure) -> String {
        switch reason {
        case let .unavailable(message), let .startFailed(message), let .conversionFailed(message):
            return CaptureHealth.localizedDetail(message)
        case .configurationChanged:
            return L10n.tr("the device changed")
        }
    }

    private static func recordingStartFailureMessage(_ error: Error) -> String {
        guard let failure = error as? MeetingCapture.Failure else {
            return L10n.tr("Couldn't start recording: %@", String(describing: error.localizedDescription))
        }
        switch failure {
        case .diskFull:
            return L10n.tr("Not enough free space to record. Free up at least 500 MB and try again.")
        case let .microphone(reason):
            return L10n.tr("Couldn't start the microphone: %@.", String(describing: describe(reason)))
        case let .systemAudio(reason):
            return L10n.tr("Couldn’t record the others in the call: %@.", String(describing: describe(reason)))
        case let .cannotCreateDirectory(message), let .writeFailed(message):
            return L10n.tr("Couldn't start recording: %@", String(describing: message))
        case .notIdle:
            return L10n.tr("A recording is already running.")
        case .notRecording:
            return L10n.tr("No recording is running.")
        }
    }

    private static func endNotice(for reason: MeetingEndReason?) -> DictationNotice? {
        switch reason {
        case .diskFull:
            return DictationNotice(
                kind: .warning,
                topic: .recordingCutShort,
                message: L10n.tr("Recording stopped: this Mac ran out of space. Everything up to that moment was kept.")
            )
        case .writeFailed:
            return DictationNotice(
                kind: .warning,
                topic: .recordingCutShort,
                message: L10n.tr("Recording stopped: it could no longer be written. Everything up to that moment was kept.")
            )
        default:
            return nil
        }
    }

    private func startLiveDurationTimer() {
        stopLiveDurationTimer()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.meetingState == .recording, let capture = self.meetingCapture else { return }
                let id = self.liveRecording?.id
                let frames = await capture.frameCount
                guard self.meetingState == .recording, self.liveRecording?.id == id else { return }
                self.liveDuration = Double(frames) / Double(MeetingWriter.sampleRate)
                await self.lookAtLongRecording(id: id)
                await self.refreshCaptureHealth(capture)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        liveDurationTimer = timer
    }

    /// Is each side arriving? Announced when the answer changes — a
    /// blind person cannot see a meter that stopped moving, and this is the
    /// one thing about a meeting recorder that must not be discovered
    /// afterwards.
    private func refreshCaptureHealth(_ capture: any MeetingCapturing) async {
        guard meetingState == .recording, let live = liveRecording else { return }
        let systemChannel = await capture.health(of: .system)
        let microphoneChannel = await capture.health(of: .microphone)
        guard meetingState == .recording, liveRecording?.id == live.id else { return }
        let elapsed = liveRecordingStartedAt.map { started -> TimeInterval in
            let duration = started.duration(to: .now)
            return Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        } ?? 0
        let now = ContinuousClock.now
        let nextSystem = CaptureHealth.make(
            isSupported: SystemAudioAvailability.isSupported,
            requested: live.systemAudio.wasRequested,
            startFailure: systemAudioStartFailure,
            elapsed: elapsed,
            health: systemChannel,
            now: now
        )
        let microphoneRequested = live.screenOptions?.microphoneEnabled ?? true
        let nextMicrophone = MicrophoneHealth.make(
            requested: microphoneRequested,
            startFailure: microphoneStartFailure,
            elapsed: elapsed,
            health: microphoneChannel,
            now: now
        )
        if case let .unheard(unheardElapsed) = nextSystem {
            if lastProbeAt.map({ $0.duration(to: .now) >= .seconds(10) }) ?? true {
                lastProbeAt = .now
        silentSystemProbeAt = nil
                playSystemAudioProbe()
            }
            if unheardElapsed >= 5 {
                await capture.recoverSystemAudio()
            }
            silentSystemProbeAt = nil
        } else if case .wentSilent = nextSystem {
            // Probe first without interrupting a healthy tap when the other side
            // is simply listening quietly; if the probe does not arrive within
            // 4 seconds, rebuild the tap (e.g. after an AirPods HFP switch).
            if let probed = silentSystemProbeAt {
                if probed.duration(to: now) >= .seconds(4) {
                    silentSystemProbeAt = nil
                    await capture.recoverSystemAudio()
                }
            } else {
                silentSystemProbeAt = now
                playSystemAudioProbe()
            }
        } else {
            silentSystemProbeAt = nil
        }

        if microphoneRequested {
            let micBuffersStalled = microphoneChannel.lastBlockAt.map {
                min(elapsed, $0.duration(to: now).appSeconds) >= 4
            } ?? false
            let micWentDigitallyDead = microphoneChannel.lastNonZeroAt.map {
                min(elapsed, $0.duration(to: now).appSeconds) >= 5
            } ?? false
            if case .unheard = nextMicrophone {
                await capture.recoverMicrophone()
            } else if micBuffersStalled || micWentDigitallyDead {
                await capture.recoverMicrophone()
            }
        }
        if nextMicrophone != liveMicrophoneHealth {
            liveMicrophoneHealth = nextMicrophone
            if let announcement = nextMicrophone.announcement, announcement != lastAnnouncedMicrophoneHealth {
                lastAnnouncedMicrophoneHealth = announcement
                announcer.announce(announcement, urgent: true)
            }
        }
        guard nextSystem != liveCaptureHealth else { return }
        liveCaptureHealth = nextSystem
        if let announcement = nextSystem.announcement, announcement != lastAnnouncedHealth {
            lastAnnouncedHealth = announcement
            announcer.announce(announcement, urgent: nextSystem.role == .attention)
        }
    }

    private func stopLiveDurationTimer() {
        liveDurationTimer?.invalidate()
        liveDurationTimer = nil
        silentSystemProbeAt = nil
    }

    // MARK: - Permissions

    public func refreshPermissions() {
        let microphone = permissions.microphoneGranted
        applyPermissionSnapshot(
            accessibility: permissions.accessibilityGranted,
            microphone: microphone,
            // Asked only while the microphone is off, so a working app adds
            // no second permission read to every poll.
            microphoneRefused: !microphone && permissions.microphoneRefused
        )
    }

    /// The timer path of `refreshPermissions`: the TCC reads happen off the
    /// main thread. Both are synchronous IPC to system daemons; polled once a
    /// second on the main thread they were a standing invitation for a frozen
    /// interface the moment a daemon answered slowly under load — observed as
    /// a stuck "Transcribing…" panel while the engine was busy.
    /// The one thread allowed to wait on the permission daemon.
    ///
    /// Reading these is a synchronous IPC round trip to `tccd`, and it used to
    /// run in `Task.detached` — on Swift's cooperative pool, which has one
    /// thread per core and must never be blocked. Once a second, forever, this
    /// app parked a pool thread on another process answering.
    ///
    /// Field logs show what that costs when the daemon is slow: probes stop
    /// arriving for seconds and then land in a single burst, one per elapsed
    /// second, because the work was queued the whole time rather than run. The
    /// same burst brackets the recognition stalls — anything else suspended on
    /// that pool was waiting behind these.
    private static let permissionQueue = DispatchQueue(
        label: "is.waiwai.dictation.permission-poll",
        qos: .utility
    )

    func pollPermissions() {
        // The news that the screen is open again can get lost. The key must not stay dead for it.
        if screenIsLocked, !Self.screenIsLockedNow {
            screenIsLocked = false
            applyDictationKeys()
        }
        let reader = permissions
        Self.permissionQueue.async { [weak self, awaitingGameGrant = gamePermissionTask != nil && !microphoneGranted] in
            let accessibility = reader.accessibilityGranted
            let microphone = reader.microphoneGranted
            let refused = !microphone && reader.microphoneRefused
            Task { @MainActor [weak self] in
                // A grant can land between the two microphone reads. Confirm a loss before ending the take.
                if awaitingGameGrant, !microphone, self?.microphoneGranted == true { self?.pollPermissions(); return }
                self?.applyPermissionSnapshot(
                    accessibility: accessibility,
                    microphone: microphone,
                    microphoneRefused: refused
                )
            }
        }
    }

    private func applyPermissionSnapshot(accessibility: Bool, microphone: Bool, microphoneRefused refused: Bool) {
        let previousAccessibility = accessibilityGranted
        let previousMicrophone = microphoneGranted
        if previousMicrophone != microphone { gameGrantRevision &+= 1 }
        if !accessibility, pendingGamePress != nil { pendingGamePress = nil }
        if previousMicrophone, !microphone {
            gameRunner?.haltWithProblem(L10n.tr("The microphone is off for Ramble."))
        }

        // Check for changes: the interface is subscribed to these fields, and here
        // come both on a timer and with each opening of the settings.
        if accessibility != accessibilityGranted { accessibilityGranted = accessibility }
        if microphone != microphoneGranted { microphoneGranted = microphone }
        if microphone, pendingGamePress != nil { finishGamePress() }
        if microphone, microphoneRefused { microphoneRefused = false }
        // Refused before this run, or in System Settings: macOS will not ask
        // again, so setup shows the switch instead of promising a question.
        if refused, !microphoneRefused { microphoneRefused = true }

        // Turned on in the System Settings window we opened: bring Ramble back,
        // as for Accessibility. A grant that came by itself takes nobody's place.
        if microphone, !previousMicrophone, awaitsMicrophoneFromSettings {
            awaitsMicrophoneFromSettings = false
            activateApplication()
        }

        if accessibility {
            // The person turned it on in the System Settings window we opened.
            // Bring ours back, as the microphone grant does: they should not
            // have to find Ramble behind System Settings.
            if !previousAccessibility, accessibilityState == .waitingForSettings {
                activateApplication()
            }
            // Assignments are guarded: an unconditional write here drew the
            // whole menu bar again on every poll tick, once a second at rest.
            if accessibilityState != .granted { accessibilityState = .granted }
            if accessibilityReturnedWithoutGrant { accessibilityReturnedWithoutGrant = false }
        } else {
            switch accessibilityState {
            case .waitingForSettings, .repairing, .failed:
                break
            case .denied, .granted:
                accessibilityState = .denied
            }
        }

        if !didCompleteInitialPermissionRefresh {
            didCompleteInitialPermissionRefresh = true
            // First launch already shows Welcome. A status-bar HUD on
            // top of it duplicates the same work and competes for attention.
            if defaults.bool(forKey: "onboardingCompleted"), !accessibility || !microphone {
                let missingAccess: String
                switch (microphone, accessibility) {
                case (false, false): missingAccess = L10n.tr("Microphone and Accessibility access")
                case (false, true): missingAccess = L10n.tr("Microphone access")
                case (true, false): missingAccess = L10n.tr("Accessibility access")
                case (true, true): return
                }
                notify(
                    DictationNotice(
                        kind: .warning,
                        topic: .standsInRamble,
                        message: L10n.tr("Dictation is off: grant %@ in System Settings.", String(describing: missingAccess))
                    )
                )
            }
        } else if previousAccessibility, !accessibility {
            endNextTakeWithoutItsKey()
            if dictationState == .preparing || dictationState == .listening {
                controller?.preserveActiveRecording(reason: DictationReadiness.typingIsOff, topic: .typingIsOff)
            } else {
                notify(
                    DictationNotice(
                        kind: .failure,
                        topic: .standsInRamble,
                        message: L10n.tr("Accessibility was turned off for Ramble. Turn it on in System Settings."),
                        reason: .accessibilityRevoked
                    )
                )
            }
        } else if previousMicrophone, !microphone {
            endNextTakeWithoutItsKey()
            if dictationState == .preparing || dictationState == .listening {
                controller?.preserveActiveRecording(
                    reason: L10n.tr("The microphone is off for Ramble."), topic: .microphoneIsOff
                )
            } else {
                notify(
                    DictationNotice(
                        kind: .failure,
                        topic: .standsInRamble,
                        message: L10n.tr("The microphone was turned off for Ramble. Turn it on in System Settings, then open Ramble again."),
                        reason: .microphoneRevoked
                    )
                )
            }
        }

        // The monitor is re-registered every time it is checked: the system starts
        // give events to it only after granting access, and without repeating
        // the start key would be silent until the application was restarted.
        applyDictationKeys()
        if !accessibility { spacebarPauseInterceptor.setActive(false) }
        applyAllShortcuts()

        reschedulePermissionPolling()
    }

    /// Select the polling frequency to match the current state of affairs.
    ///
    /// Polling deliberately continues even when everything is granted — see
    /// `PermissionPollPolicy`: revocation sends no reliable event, and an app
    /// with revoked Accessibility looks intact while silently not working.
    /// The price is kept honest instead: each tick reads TCC off the main
    /// thread and writes no published state unless something changed.
    private func reschedulePermissionPolling() {
        let interval = PermissionPollPolicy.interval(
            accessibilityGranted: accessibilityGranted,
            microphoneGranted: microphoneGranted,
            base: permissionPollInterval,
            // A take that goes on with the displays off still ends when the
            // microphone is taken away; the poll after it stops the polling.
            audience: dictationState == .idle ? audience : Audience()
        )
        guard interval != permissionPollingInterval else { return }

        permissionPollingInterval = interval
        permissionTimer?.invalidate()
        permissionTimer = nil
        guard interval > 0 else { return }

        permissionTimer = Timer.scheduledTimer(
            withTimeInterval: interval,
            repeats: true
        ) { [weak self] _ in
            Task { @MainActor in self?.pollPermissions() }
        }
        permissionTimer?.tolerance = PermissionPollPolicy.tolerance(for: interval)
    }

    /// Somebody can see the Mac again, or nobody can.
    private func audienceChanged() {
        if audience.isThere {
            // Whatever changed in the dark is said now, not a poll later.
            refreshPermissions()
            callDetector.wake()
        } else {
            reschedulePermissionPolling()
            callDetector.rest()
        }
        lessons?.look()
    }

    public func requestAccessibility() {
        guard !accessibilityGranted else { return }
        accessibilityState = .waitingForSettings
        _ = accessibilityManager.requestAccess()
        accessibilityManager.openSettings()
        refreshPermissions()
    }

    public func openAccessibilitySettings() {
        accessibilityManager.openSettings()
    }

    /// Where a keyboard is added: the Hebrew model is used while the
    /// keyboard is set to Hebrew.
    public func openKeyboardSettings() {
        Permissions.openKeyboardSettings()
    }

    public func revealApplicationForAccessibility() {
        accessibilityManager.revealApplication()
    }

    /// Called only after a separate confirmation in the UI: the command deletes
    /// Accessibility records of exactly this bundle id will require access to be granted
    /// again. There is no automatic reset upon startup or request.
    public func repairAccessibility() {
        guard !accessibilityGranted, accessibilityState != .repairing else { return }
        // The repair starts Ramble again, and that would end the recording.
        guard meetingState == .idle else {
            notify(DictationNotice(kind: .warning, message: L10n.tr("A recording is already running.")))
            return
        }
        accessibilityState = .repairing
        Task {
            do {
                try await accessibilityManager.resetAccess()
                // After reset, the lack of grant is expected: the new process
                // shows the normal "Allow" button again.
                try await accessibilityManager.relaunchApplication()
            } catch {
                accessibilityState = .failed(error.localizedDescription)
                notify(
                    DictationNotice(
                        kind: .failure,
                        topic: .standsInRamble,
                        message: L10n.tr("Couldn't repair Accessibility access: %@", String(describing: error.localizedDescription)),
                        reason: .accessibilityRepair
                    )
                )
            }
        }
    }

    public func requestMicrophone() {
        Task {
            let granted = await requestMicrophoneAccess()
            if microphoneRefused == granted { microphoneRefused = !granted }
            if granted {
                // The TCC prompt can restore focus to whichever app was active before
                // this menu-bar app. Bring the Welcome window back after a successful
                // grant so onboarding continues where the user left it.
                awaitsMicrophoneFromSettings = false
                activateApplication()
            } else {
                openMicrophoneSettings()
            }
            refreshPermissions()
        }
    }

    // MARK: - Model

    public func refreshModelState() async {
        guard let store else { return }
        await refreshHebrewModel()
        if usesPersonalModel { await refreshPersonalModel() }
        await refreshDiarizationModel()
        // While the installation is in progress, inspection of the disk would reset the state to "model not
        // installed”: there is no ready flag yet. Progress would disappear from the screen
        // exactly when the person opened the settings to look at it.
        guard !isInstalling else { return }
        let primaryState = await store.refreshState()
        let equivalentState: ModelState = primaryState.isReady
            ? .notInstalled
            : (await equivalentCurrentStore?.refreshState() ?? .notInstalled)
        let usingEquivalent = !primaryState.isReady && equivalentState.isReady
        let mainState = usingEquivalent ? equivalentState : primaryState
        currentEngineDirectory = usingEquivalent ? equivalentCurrentEngineDirectory : primaryEngineDirectory
        let previousState = await previousStore?.refreshState() ?? .notInstalled
        let (lastSaid, lastUpgradeSaid) = (modelState, upgradeState)
        var refreshed = Self.keepingFailure(
            lastSaid, over: await applyLineup(current: mainState, previous: previousState)
        )
        if let lastUpgradeSaid, let found = upgradeState {
            upgradeState = Self.keepingFailure(lastUpgradeSaid, over: found)
        }
        // Inspection of the disk does not see a Core ML failure: the files are intact, but the model has not risen.
        // Until the person explicitly requests restoration, the refusal remains on the screen -
        // otherwise the recovery button disappears and dictation still doesn't work.
        //
        // Decided before publishing, not after: readiness is what starts a
        // preparation, so a "ready" the app is about to take back would start
        // one that instantly finds nothing to do.
        if let engineLoadFailure, refreshed.isReady {
            refreshed = .repairRequired(engineLoadFailure)
        }
        modelState = refreshed
        publishRemainingDownload(main: mainState, speaker: diarizationModelState)
        if transcriber == nil {
            isEngineReady = modelState.isReady
        } else if !modelState.isReady {
            isEngineReady = false
        }
        // An imported file may have been waiting for exactly this model.
        importer?.modelsChanged()
        evaluateVoiceUpgradeOffer()
        // The first look at a new version reads all of it. While the switch is
        // off nothing waits for that but its own row in Settings.
        if !usesPersonalModel { await refreshPersonalModel() }
        await secondEars.refresh()
        await voicePack.refresh()
    }

    /// Somebody spoke and no word came. It can be the take, and it can be a
    /// damaged model, which hears nothing and reports no error. So every byte
    /// of the model in use is read, once until it is replaced or Ramble
    /// starts again. When all are right nobody hears of it. When one is wrong
    /// the window and the menu offer the download.
    private func countUnrecognized() {
        diagnostics.record(.dictationUnrecognized)
        guard doubtsItsModel, !didReadEveryByte, !isInstalling, let folder = activeModel?.current else { return }
        // The person's own version is not here: it is read at every start.
        let stores = [
            (primaryEngineDirectory, store), (equivalentCurrentEngineDirectory, equivalentCurrentStore),
            (previousEngineDirectory, previousStore), (hebrewEngineDirectory, hebrewStore),
        ]
        guard let serving = stores.first(where: { $0.0 == folder })?.1 else { return }
        didReadEveryByte = true
        Task { [weak self] in
            guard !(await serving.readEveryByte().isReady), let self else { return }
            // What replaces it has the same folder, and would never be loaded.
            await self.transcriber?.unload()
            self.didReadEveryByte = false
            await self.refreshModelState()
        }
    }

    /// A look at the disk finds no model after a failed download, which is no
    /// news. The reason stays, with its Try again, until something is tried: a
    /// switch of keyboards or a visit to Settings used to take it away unread.
    static func keepingFailure(_ said: ModelState, over found: ModelState) -> ModelState {
        if case .failed = said, found == .notInstalled { return said }
        return found
    }

    /// Point recognition at the model the lineup chooses and publish both states.
    ///
    /// Returns the state of the model in use, which is what readiness, the
    /// menu and onboarding describe. The newer model's own state goes to
    /// `upgradeState` while the previous one still serves.
    private func applyLineup(current: ModelState, previous: ModelState) async -> ModelState {
        let lineup = ModelLineup(current: current, previous: previous)
        let lineupFolder = lineup.recognizer == .previous
            ? previousEngineDirectory
            : personalEngineDirectory ?? currentEngineDirectory
        mainEngineDirectory = lineup.recognizer == .none ? nil : lineupFolder
        // Hebrew is an addition to a working model, never a replacement for a
        // missing one: without the main model the app is not set up at all.
        let folder = lineup.recognizer != .none && hebrewRule.recognizes ? hebrewEngineDirectory : lineupFolder
        modelSwitchPending = false
        if let folder, let activeModel, activeModel.current != folder {
            // Never under a dictation or a recording: the switch waits for
            // idle, and the model that was serving keeps serving until then.
            // A person who types notes in another language during a call
            // switches keyboards, and the call must not change models halfway.
            guard !isRecognitionInProgress else {
                modelSwitchPending = true
                let servingPrevious = activeModel.current == previousEngineDirectory
                activeModelName = servingPrevious ? previousModelName : currentModelName
                upgradeState = lineup.recognizer == .current ? nil : combinedUpgradeState(current: current, speaker: diarizationModelState)
                return servingPrevious ? previous : current
            }
            activeModel.set(folder)
            // The engine still holds the other model; unload it before
            // publishing readiness so the next preparation never races unload.
            isEngineReady = false
            await transcriber?.unload()
        }
        switch lineup.recognizer {
        case .previous:
            activeModelName = previousModelName
            upgradeState = combinedUpgradeState(current: current, speaker: diarizationModelState)
            return previous
        case .current:
            activeModelName = currentModelName
            upgradeState = nil
            return current
        case .none:
            activeModelName = ""
            upgradeState = nil
            if lineup.removesPrevious { removePreviousModel() }
            return current
        }
    }

    private func combinedUpgradeState(current: ModelState, speaker: ModelState) -> ModelState {
        ModelPairState.combine(
            main: current,
            speaker: speaker,
            mainTotalBytes: mainModelBytes,
            speakerTotalBytes: diarizationModelBytes,
            mainFileCount: mainModelFileCount,
            speakerFileCount: diarizationModelFileCount
        )
    }

    private func publishCombinedInstallProgress(main: ModelState, speaker: ModelState, upgrading: Bool) {
        let combined = ModelPairState.combine(
            main: main,
            speaker: speaker,
            mainTotalBytes: mainModelBytes,
            speakerTotalBytes: diarizationModelBytes,
            mainFileCount: mainModelFileCount,
            speakerFileCount: diarizationModelFileCount
        )
        if upgrading {
            upgradeState = combined
        } else {
            modelState = combined
        }
    }

    /// A take or a recording is being recognized, or is about to be.
    var isRecognitionInProgress: Bool {
        dictationState != .idle || meetingState != .idle || transcribingRecordingID != nil
    }

    func evaluateVoiceUpgradeOffer() {
        let lastSeen = defaults.string(forKey: Keys.seenVoiceUpgradeModelID)
        let shouldPresent = VoiceUpgradePolicy.shouldPresentLaunchOffer(
            onboardingCompleted: hasCompletedOnboarding,
            upgradeState: upgradeState,
            availableModelID: currentModelID,
            lastSeenModelID: lastSeen,
            isRecognitionInProgress: isRecognitionInProgress || isInstalling,
            isAlreadyPresented: isVoiceUpgradeOfferPresented
        )
        if shouldPresent {
            if !isVoiceUpgradeOfferPresented {
                guard !isRecordingForVoiceOffer, shownHomeOffer == nil,
                      voiceOfferState.canSuggest(at: voiceOfferClock()) else { return }
                visibleTry = nil
                voiceOfferState.otherHintAt = voiceOfferClock()
                defaults.set(currentModelID, forKey: Keys.seenVoiceUpgradeModelID)
                isVoiceUpgradeOfferPresented = true
            }
        } else if isVoiceUpgradeOfferPresented, upgradeState != .notInstalled {
            isVoiceUpgradeOfferPresented = false
        }
    }

    func dismissVoiceUpgradeOffer() {
        defaults.set(currentModelID, forKey: Keys.seenVoiceUpgradeModelID)
        isVoiceUpgradeOfferPresented = false
    }

    func startVoiceUpgradeFromOffer() {
        defaults.set(currentModelID, forKey: Keys.seenVoiceUpgradeModelID)
        isVoiceUpgradeOfferPresented = false
        installModel()
    }

    /// "Show me around": the first minutes once more, over everything that is
    /// there. It writes no setting and forgets nothing.
    public func startOnboardingReplay() {
        onboardingLaunchRequest = .replay()
    }

    func openOnboardingSetup() {
        onboardingLaunchRequest = .setup()
    }

    func consumeOnboardingLaunchRequest() {
        onboardingLaunchRequest = nil
    }

    var voiceUpgradeMenuCue: VoiceUpgradeMenuCue? {
        VoiceUpgradeMenuCue.make(upgradeState: upgradeState, upgradeName: availableUpgradeName)
    }

    /// Carry out a model switch that waited for recognition to finish.
    private func applyPendingModelSwitch() {
        reloadEyesIfIdle()
        guard modelSwitchPending, !isRecognitionInProgress else { return }
        Task { await refreshModelState() }
    }

    /// Delete the previous model once the current one has loaded and warmed up.
    ///
    /// Verified files are not yet a working engine; the old copy is the only
    /// fallback until the new one has recognized something, so it goes after
    /// the first successful warm-up and not at the end of the download.
    private func removePreviousModelOnceReplaced() {
        guard let activeModel, let currentEngineDirectory, activeModel.current == currentEngineDirectory else { return }
        removePreviousModel()
    }

    private func removePreviousModel() {
        guard let previousStore else { return }
        Task {
            guard await previousStore.inspectInstalledState() != .notInstalled else { return }
            await previousStore.delete()
        }
    }

    /// Publish what the download button would fetch if it were pressed now.
    ///
    /// Recomputed wherever the answer can have changed, and from one place, so
    /// the two facts it depends on — what the disk holds and whether the engine
    /// has rejected an intact copy — cannot be consulted by half the screens.
    private func publishRemainingDownload(main: ModelState, speaker: ModelState) {
        let bytes = ModelPairState.remainingBytes(
            main: main,
            speaker: speaker,
            mainTotalBytes: mainModelBytes,
            speakerTotalBytes: diarizationModelBytes,
            engineRejectedMainModel: engineLoadFailure != nil
        )
        remainingDownloadMegabytes = Int((bytes + 500_000) / 1_000_000)
    }

    public func installModel() {
        // Pressing again during loading does not start anything: the button is on
        // the screen lives until the first state arrives, and has time to press it
        // twice as simple as it seems.
        guard let store, !isInstalling else { return }
        isInstalling = true
        installCancelRequested = false
        // An upgrade downloads beside a working model: dictation keeps using
        // the previous one and only the upgrade card shows progress.
        let upgrading = upgradeState != nil
        // Core ML failure leaves files on disk “intact” - both storages
        // they will say “ready”. Explicit restoration is required to keep the promise of
        // messages and re-download, rather than silently repeat the warm-up.
        let engineRejectedModels = engineLoadFailure != nil
        // Explicit human command opens a new attempt: previous Core ML failure
        // no longer holds, the fresh installation will warm up again.
        engineLoadFailure = nil

        Task {
            let mainLatest = await store.refreshState()
            let speakerLatest = await diarizationStore?.refreshState() ?? .notInstalled

            // Existing Voice v2 without speaker ID keeps dictation active while fetching the 14 MB bundle.
            if mainLatest.isReady,
               !engineRejectedModels,
               !upgrading,
               let diarizationStore,
               !speakerLatest.isReady {
                await installMissingSpeakerID(
                    diarizationStore: diarizationStore,
                    mainLatest: mainLatest,
                    speakerLatest: speakerLatest
                )
                if modelState.isReady {
                    if !isEngineReady { await warmUpEngine() }
                    prepareEngineIfIdleAndCold()
                }
                return
            }

            if !upgrading { isEngineReady = false }
            let needsSpeaker = !speakerLatest.isReady && diarizationStore != nil
            var latestSpeaker = speakerLatest

            // Download the small 14 MB speaker model FIRST so Voice Lock teaching
            // can start immediately while the large speech model downloads.
            if needsSpeaker, !installCancelRequested, let diarizationStore {
                isDiarizationStoreBusy = true
                let speakerStates = await diarizationStore.states()
                let monitor = Task { @MainActor in
                    for await state in speakerStates {
                        self.diarizationModelState = state
                        self.publishCombinedInstallProgress(
                            main: mainLatest,
                            speaker: state,
                            upgrading: upgrading
                        )
                    }
                }
                if speakerLatest.requiresRepair {
                    await diarizationStore.repair()
                } else {
                    await diarizationStore.install()
                }
                monitor.cancel()
                await monitor.value
                isDiarizationStoreBusy = false
                latestSpeaker = await diarizationStore.currentState()
                diarizationModelState = latestSpeaker
                if latestSpeaker.isReady {
                    await speakerDiarizer.unload()
                    warmVoiceLockModelIfNeeded()
                }
            }

            if (!mainLatest.isReady || engineRejectedModels), !installCancelRequested {
                let speakerOffset = ModelPairState.completedSpeakerOffset(
                    neededSpeaker: needsSpeaker,
                    speakerState: latestSpeaker,
                    speakerTotalBytes: self.diarizationModelBytes
                )
                let states = await store.states()
                let monitor = Task { @MainActor in
                    for await state in states {
                        if speakerOffset > 0, case let .downloading(received, reportedTotal) = state {
                            let mainSize = reportedTotal > 0 ? reportedTotal : self.mainModelBytes
                            let combined = ModelState.downloading(
                                receivedBytes: speakerOffset + max(0, received),
                                totalBytes: speakerOffset + max(max(0, received), mainSize)
                            )
                            if upgrading { self.upgradeState = combined } else { self.modelState = combined }
                        } else {
                            self.publishCombinedInstallProgress(
                                main: state,
                                speaker: latestSpeaker,
                                upgrading: upgrading
                            )
                        }
                    }
                }
                if mainLatest.isReady || mainLatest.requiresRepair {
                    await store.repair()
                } else {
                    await store.install()
                }
                monitor.cancel()
                await monitor.value
            }

            let finalMain = await store.currentState()

            isInstalling = false
            if finalMain.isReady, let primaryEngineDirectory {
                currentEngineDirectory = primaryEngineDirectory
            }
            if upgrading {
                if finalMain.isReady {
                    let previousState = await previousStore?.refreshState() ?? .notInstalled
                    let refreshed = await applyLineup(current: finalMain, previous: previousState)
                    modelState = refreshed
                    diarizationModelState = latestSpeaker
                    publishRemainingDownload(main: finalMain, speaker: latestSpeaker)
                    if transcriber == nil {
                        isEngineReady = modelState.isReady
                    } else if !modelState.isReady {
                        isEngineReady = false
                    }
                    importer?.modelsChanged()
                    evaluateVoiceUpgradeOffer()
                } else {
                    upgradeState = finalMain
                    diarizationModelState = latestSpeaker
                    publishRemainingDownload(main: finalMain, speaker: latestSpeaker)
                    evaluateVoiceUpgradeOffer()
                }
            } else {
                if finalMain.isReady, let folder = personalEngineDirectory ?? primaryEngineDirectory {
                    mainEngineDirectory = folder
                    if let activeModel, activeModel.current != folder { activeModel.set(folder) }
                }
                modelState = finalMain
                activeModelName = finalMain.isReady ? currentModelName : ""
                diarizationModelState = latestSpeaker
                publishRemainingDownload(main: finalMain, speaker: latestSpeaker)
                if transcriber == nil {
                    isEngineReady = modelState.isReady
                } else if !modelState.isReady {
                    isEngineReady = false
                }
                importer?.modelsChanged()
            }

            if modelState.isReady { await warmUpEngine() }
            prepareEngineIfIdleAndCold()
        }
    }

    private func installMissingSpeakerID(
        diarizationStore: ModelStore,
        mainLatest: ModelState,
        speakerLatest: ModelState
    ) async {
        isDiarizationStoreBusy = true
        let states = await diarizationStore.states()
        let monitor = Task { @MainActor in
            for await state in states { diarizationModelState = state }
        }
        if speakerLatest.requiresRepair {
            await diarizationStore.repair()
        } else {
            await diarizationStore.install()
        }
        monitor.cancel()
        await monitor.value
        let finalSpeaker = await diarizationStore.currentState()
        diarizationModelState = finalSpeaker
        isDiarizationStoreBusy = false
        isInstalling = false
        if finalSpeaker.isReady {
            await speakerDiarizer.unload()
        }
        publishRemainingDownload(main: mainLatest, speaker: finalSpeaker)
        // "Use what Ramble learned" may have been switched while this download ran.
        await refreshModelState()
    }

    public func cancelModelInstall() {
        // The voice files may be coming alone, asked for by Voice Lock.
        guard isInstalling else { return cancelDiarizationModelInstall() }
        installCancelRequested = true
        Task {
            await store?.cancelInstall()
            await diarizationStore?.cancelInstall()
        }
    }

    // MARK: - Hebrew

    /// Whether Hebrew is offered here and whether the next take is in it.
    private var hebrewRule: HebrewModelRule {
        let keyboards = keyboardLanguages()
        return HebrewModelRule(
            keyboardLanguage: keyboards.current,
            enabledKeyboardLanguages: keyboards.enabled,
            model: hebrewModelState
        )
    }

    /// Read the Hebrew model off the disk and decide whether to show it.
    private func refreshHebrewModel() async {
        guard let hebrewStore else { return }
        // As with the main model: a look at the disk in the middle of a
        // download would replace its progress with "not installed".
        if !isHebrewStoreBusy {
            var refreshed = await hebrewStore.refreshState()
            if let hebrewLoadFailure, refreshed.isReady {
                refreshed = .repairRequired(hebrewLoadFailure)
            }
            hebrewModelState = Self.keepingFailure(hebrewModelState, over: refreshed)
        }
        let rule = hebrewRule
        offersHebrewModelInSetup = rule.isOfferedInSetup
        hasHebrewKeyboard = rule.hasKeyboard
    }

    /// Download the Hebrew model beside the main one. Dictation is untouched
    /// until it verifies, and uses it from the next take on a Hebrew keyboard.
    public func installHebrewModel() {
        guard let hebrewStore, !isHebrewStoreBusy else { return }
        isHebrewStoreBusy = true
        let engineRejectedFiles = hebrewLoadFailure != nil
        hebrewLoadFailure = nil
        Task {
            let latest = await hebrewStore.refreshState()
            if !latest.isReady || engineRejectedFiles {
                let states = await hebrewStore.states()
                let monitor = Task { @MainActor in
                    for await state in states { hebrewModelState = state }
                }
                if latest.isReady || latest.requiresRepair {
                    await hebrewStore.repair()
                } else {
                    await hebrewStore.install()
                }
                monitor.cancel()
                await monitor.value
            }
            // The store's own last word, as for the main model: a scan after a
            // failure would erase the reason before anyone could read it.
            hebrewModelState = await hebrewStore.currentState()
            isHebrewStoreBusy = false
            // The lineup may point recognition at Hebrew now.
            await refreshModelState()
        }
    }

    public func cancelHebrewModelInstall() {
        guard isHebrewStoreBusy else { return }
        Task { await hebrewStore?.cancelInstall() }
    }

    /// Remove the Hebrew model. The main model takes every take again.
    public func deleteHebrewModel() {
        guard dictationState == .idle else {
            notify(
                DictationNotice(
                    kind: .warning,
                    message: L10n.tr("Dictation is in progress. Wait for it to finish.")
                )
            )
            return
        }
        guard let hebrewStore, !isHebrewStoreBusy else { return }
        isHebrewStoreBusy = true
        hebrewLoadFailure = nil
        // From here the rule no longer chooses Hebrew, so the lineup moves
        // recognition back to the main model before the files go.
        hebrewModelState = .deleting
        Task {
            await refreshModelState()
            await hebrewStore.delete()
            isHebrewStoreBusy = false
            await refreshModelState()
        }
    }

    // MARK: - Personal model

    /// Look for the version that learned from this person's dictations.
    private func refreshPersonalModel() async {
        guard let personalModelFolder else { return }
        let found = await personalModelFolder.look()
        if found.directory != refusedPersonalModel { refusedPersonalModel = nil }
        personalModel = refusedPersonalModel == nil ? found : .damaged
    }

    /// The folder of the personal version while it stands in for the standard
    /// model. It is a version of the model this app ships and never replaces a
    /// missing or an older one.
    private var personalEngineDirectory: URL? {
        guard usesPersonalModel, currentEngineDirectory == primaryEngineDirectory else { return nil }
        return personalModel.directory
    }

    /// The file of the model this app ships and its sum, while the file is here
    /// and Ramble writes with it or with a version of it.
    var shippedModel: (file: URL, sum: String)? {
        guard modelState.isReady, upgradeState == nil, currentEngineDirectory == primaryEngineDirectory,
              let folder = primaryEngineDirectory, let shippedModelFile else { return nil }
        return (folder.appending(path: shippedModelFile.path, directoryHint: .notDirectory), shippedModelFile.sha256)
    }

    /// The engine could not open `folder`. When that was the personal version,
    /// the standard model takes its place, the row in Settings says why, and
    /// the answer is yes.
    ///
    /// Unlike the switch in Settings this doesn't wait for a take or a
    /// recording to end: nothing is loaded, so no model changes under it, and
    /// the same folder once more would leave it without words.
    private func standardModelReplaces(_ folder: URL, after error: any Error) -> Bool {
        guard verifiedModelRejection(from: error) != nil, let primaryEngineDirectory,
              personalModelFolder?.holds(folder) == true
        else { return false }
        refusedPersonalModel = folder
        personalModel = .damaged
        if activeModel?.current == folder { activeModel?.set(primaryEngineDirectory) }
        // There may be a newer version already.
        Task { await refreshModelState() }
        return true
    }

    // MARK: - Speaker Diarization & Local Voiceprints

    private func refreshDiarizationModel() async {
        guard let diarizationStore, !isDiarizationStoreBusy else { return }
        diarizationModelState = Self.keepingFailure(diarizationModelState, over: await diarizationStore.refreshState())
        if voiceLockEnabled {
            warmVoiceLockModelIfNeeded()
        }
    }

    public func installDiarizationModel() {
        guard let diarizationStore, !isDiarizationStoreBusy else { return }
        isDiarizationStoreBusy = true
        Task {
            let latest = await diarizationStore.refreshState()
            if !latest.isReady {
                let states = await diarizationStore.states()
                let monitor = Task { @MainActor in
                    for await state in states { diarizationModelState = state }
                }
                if latest.requiresRepair {
                    await diarizationStore.repair()
                } else {
                    await diarizationStore.install()
                }
                monitor.cancel()
                await monitor.value
            }
            diarizationModelState = await diarizationStore.currentState()
            isDiarizationStoreBusy = false
            if recordingWaitingForVoices != nil, !diarizationModelState.isReady {
                recordingWaitingForVoices = nil
                if ![.notInstalled, .failed(.cancelled)].contains(diarizationModelState) {
                    notify(DictationNotice(
                        kind: .failure, topic: .setting, message: L10n.mac("The download to tell voices apart failed")
                    ))
                }
            }
            if voiceLockEnabled {
                warmVoiceLockModelIfNeeded()
            }
        }
    }

    /// The menu named the download with its size, so the click was for both.
    private func tellWaitingVoicesApart() {
        guard diarizationModelState.isReady, let id = recordingWaitingForVoices else { return }
        recordingWaitingForVoices = nil
        diarizeRecording(id)
    }

    public func cancelDiarizationModelInstall() {
        guard isDiarizationStoreBusy else { return }
        Task { await diarizationStore?.cancelInstall() }
    }

    /// Runs on-device CoreML speaker diarization on a finished recording and
    /// matches discovered speakers against local Voiceprints.
    public func diarizeRecording(_ id: UUID) {
        guard diarizingRecordingID == nil, !areWordsComing(for: id) else { return }
        guard diarizationModelState.isReady, let modelDir = diarizationModelDirectory else {
            recordingWaitingForVoices = id
            installDiarizationModel()
            return
        }
        guard let store = meetingStore,
              let metadata = store.metadata(for: id),
              let said = store.transcript(for: id)?.utterances, !said.isEmpty,
              let audioURL = store.audioURL(for: id) else { return }

        // In a call the microphone is the person, and only the other side is told
        // apart. The finished file keeps the two sides apart, too.
        let others = metadata.channelOfOthers(in: said)
        let channels: Set<MeetingChannel> = others == nil ? [.microphone, .system] : [.system]
        let known = (voiceprints + namedVoices(of: metadata)).map(\.embedding)

        diarizingRecordingID = id
        Task { [weak self] in
            defer { self?.diarizingRecordingID = nil }
            do {
                let samples = try await Task.detached {
                    try AudioFileReader().samples(from: audioURL, channel: others)
                }.value
                // With models of its own, which go when it is done. A dictation
                // that asks whose voice it is doesn't wait for a long meeting.
                let result = try await CoreMLSpeakerDiarizer()
                    .diarize(samples: samples, known: known, modelDirectory: modelDir)
                let heard = await self?.wordTimes(in: id, channels, sound: samples, segments: result.segments)
                try self?.keepVoices(result, of: id, in: channels, heard: heard ?? [:])
            } catch {
                self?.notify(DictationNotice(
                    kind: .failure,
                    message: L10n.tr("Couldn’t find out who said what: %@", error.localizedDescription)
                ))
            }
        }
    }

    /// When each word was said, where more than one voice speaks. The recording is
    /// read once more for it, and a dictation goes first. What can't be read is
    /// parted by the length of its words.
    private func wordTimes(
        in id: UUID, _ channels: Set<MeetingChannel>, sound: [Float], segments: [DiarizationSegment]
    ) async -> [UUID: [WordTimestamp]] {
        guard Set(segments.map(\.speakerID)).count > 1, let transcriber,
              let said = meetingStore?.transcript(for: id)?.utterances else { return [:] }
        if !isEngineReady { await warmUpEngine() }
        let arbiter = engineArbiter
        return await SpeakerClustering.wordTimes(
            in: said, segments: segments, channelsToDiarize: channels, sound: sound
        ) { samples in
            while true {
                await arbiter.awaitDictationEnd()
                do {
                    return try await transcriber.transcribeTimed(
                        samples: samples, speakerConditioning: nil, marks: false,
                        shouldYield: { arbiter.isDictationActiveNow }
                    ).words.map { WordTimestamp(text: $0.text, start: $0.start, end: $0.end) }
                } catch ASREngineError.cancelled {
                    // A dictation went first.
                } catch {
                    return []
                }
            }
        }
    }

    /// Writes into a recording who said what.
    ///
    /// Telling the voices apart takes a while. A word may have been put right
    /// meanwhile, so the transcript is read here, and its words stay as they
    /// are now: each gets the voice that was heard at its time.
    func keepVoices(
        _ result: DiarizationResult, of id: UUID, in channels: Set<MeetingChannel>, heard: [UUID: [WordTimestamp]] = [:]
    ) throws {
        // Where no voice was found, what is there stays.
        guard !result.segments.isEmpty, let store = meetingStore, var metadata = store.metadata(for: id),
              var transcript = store.transcript(for: id) else { return }
        transcript.utterances = SpeakerClustering.assignSpeakers(
            to: transcript.utterances, segments: result.segments, channelsToDiarize: channels, heard: heard
        )
        try store.write(transcript, for: id)

        // A name belongs to a voice, whose number may be another than last time.
        let given = SpeakerClustering.matchVoiceprints(
            centroids: result.centroids, voiceprints: namedVoices(of: metadata)
        )
        metadata.speakerNames = SpeakerClustering.matchVoiceprints(
            centroids: result.centroids, voiceprints: voiceprints.filter { !given.values.contains($0.name) }
        ).merging(given) { _, given in given }
        metadata.speakerEmbeddings = result.centroids
        try store.write(metadata)

        recordings = store.list()
        loadedTranscripts[id] = transcript.utterances
        indexRecordingInSpotlight(id)
    }

    private func namedVoices(of recording: MeetingRecordingMetadata) -> [Voiceprint] {
        recording.speakerNames.compactMap { speakerID, name in
            recording.speakerEmbeddings[speakerID].map { Voiceprint(name: name, embedding: $0) }
        }
    }

    /// Renames a diarized speaker across a recording and optionally enrolls
    /// their embedding as a local Voiceprint for future recordings.
    public func renameSpeaker(
        recordingID: UUID,
        speakerID: String,
        to name: String,
        saveAsVoiceprint: Bool
    ) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let store = meetingStore, var metadata = store.metadata(for: recordingID) else { return }
        if trimmed.isEmpty {
            metadata.speakerNames.removeValue(forKey: speakerID)
        } else {
            metadata.speakerNames[speakerID] = trimmed
        }
        try? store.write(metadata)
        recordings = store.list()
        indexRecordingInSpotlight(recordingID)

        if saveAsVoiceprint, !trimmed.isEmpty,
           let embedding = metadata.speakerEmbeddings[speakerID],
           let vpStore = voiceprintStore,
           let updated = try? vpStore.upsert(name: trimmed, embedding: embedding) {
            voiceprints = updated
        }
    }

    public func deleteVoiceprint(_ id: UUID) {
        guard let vpStore = voiceprintStore,
              let updated = try? vpStore.delete(id: id) else { return }
        voiceprints = updated
    }

    /// Forgets the voice, spoken and whispered: the samples and how loud they were,
    /// the cleaner's sample, the usual likeness, the numbers of the last lesson, and
    /// when the lessons were offered. The voices named in recordings stay: whose
    /// they are only the person can say, not a likeness, and each has its own button.
    @discardableResult
    public func resetVoiceLockProfile() -> Bool {
        gameRunner?.leave()
        gameRunner = nil
        cancelVoiceOfferCheck()
        homeOffer = nil
        pendingVoiceLockExtraMark = nil
        whisperOfferReadAgainSession = nil
        pendingWhisperReadAgainSession = nil
        stopVoiceLockTeaching()
        forgetLesson()
        // The lips count only beside a voice that Ramble knows. Left on, they would be back
        // with the next one, and nobody turned the camera on for that.
        if readsMyLips { turnOffLips() }
        voiceLockEnabled = false
        invalidateVoiceLockEnrollment()
        // It proved itself by saying what this voice said.
        forgetYourMouth()
        voiceCleaners?.ownerGeneration.withLock { $0 &+= 1 }
        cleanerOwnerTask?.cancel()
        cleanerOwnerTask = nil
        voiceCleaners?.rest()
        cleanerNeedsLesson = false
        threeMicDirectionStore?.invalidateInMemory()
        whisperOwnerPlaceStore?.invalidateInMemory()
        threeMicProvider?.discardActiveRawAudio()
        forgetLastWhisper()
        controller?.discardWhisperOwnerAudio()

        let isDone = delete(
            files: [
                voiceLockStore?.fileURL, voiceCleanerOwnerStore?.fileURL, usualVoicesStore?.fileURL,
                (try? paths.models()).map(LessonCenter.recordFile), voiceOfferStateStore?.fileURL,
                threeMicDirectionStore?.fileURL, whisperOwnerPlaceStore?.fileURL,
            ].compactMap(\.self),
            folders: [], keys: [UsualVoiceStore.olderKey, LessonCenter.recordKey, VoiceOfferStateStore.olderKey],
            for: .forgetMyVoice
        )
        if isDone {
            if deletionProblems[.deleteAllHistory] != .stuck {
                threeMicDirectionStore?.allowReloadAfterDeletionCleared()
                whisperOwnerPlaceStore?.allowReloadAfterDeletionCleared()
            }
        } else {
            threeMicDirectionStore?.invalidateInMemory(blockReload: true)
            whisperOwnerPlaceStore?.invalidateInMemory(blockReload: true)
        }

        // Even if a file is still there: nothing goes on from it, and the next
        // lesson begins anew.
        voiceLockProfiles = [:]
        voiceLockProfile = nil
        hasUnreadableVoiceProfile = false
        usualVoices = [:]
        voiceOfferState = VoiceOfferState()
        lessons?.forgetRecord()
        voicePack.updatePlan()
        if !isDone { tellOfDeletion(.forgetMyVoice) }
        return isDone
    }

    /// The driver can open without ever sending a block, or go quiet after a route change.
    func lessonLostMicrophone(enrolled: Double, required: Double, line: Int) {
        stopVoiceLockTeaching()
        voiceLockTeachingState = .listening(
            enrolledSeconds: enrolled, requiredSeconds: required, level: 0, promptIndex: line,
            feedback: .microphoneMissing
        )
    }

    public func stopVoiceLockTeaching() {
        voiceLockTeachingTask?.cancel()
        voiceLockTeachingTask = nil
        voiceLockTeachingSource?.stop()
        voiceLockTeachingSource = nil
        if case .completed = voiceLockTeachingState {
            // Leave completed state visible briefly until the view dismisses.
        } else {
            voiceLockTeachingState = .idle
        }
    }

    /// The lesson can be heard once more in a café, with a stranger beside the
    /// person, to see what it was good for. That needs the speech model, and a
    /// language that this one understands.
    var canVisitCafe: Bool {
        lessonSound != nil && knowsVoice && modelState.isReady && diarizationModelState.isReady
            && L10n.shared.language != .hebrew
    }

    /// Write the lesson as it would have sounded in the café, with the voice
    /// and without it. Nothing comes of it where Ramble writes nothing there.
    func visitCafe() async {
        guard canVisitCafe, cafeVisit == nil, let lesson = lessonSound, let visit = await cafe(around: lesson),
              // The page was left meanwhile, or the voice is read once more.
              !Task.isCancelled, !visit.withVoice.isEmpty, lessonSound == lesson
        else { return }
        cafeVisit = visit
    }

    enum CafeOutcome: Equatable {
        case visit(CafeVisit)
        case tooShort
        case unavailable
    }

    /// Runs the café mix and distinguishes short/silent speech from a voice-filter
    /// or engine failure. Conditions from the saved profile even when "Everyone"
    /// is active so the demo works without changing the user's listening mode.
    func cafeOutcome(around lesson: [Float]) async -> CafeOutcome {
        let language = L10n.shared.language
        let mix = await Task.detached(priority: .userInitiated) {
            VoiceInACafe.mix(lesson: lesson, cafe: CafeSound.recording(for: language))
        }.value
        guard let mix else { return .tooShort }
        if !isEngineReady { await warmUpEngine() }
        guard let transcriber, isEngineReady, transcriber.hasSpeakerConditioning,
              knowsVoice, diarizationModelState.isReady,
              let voice = await prepareSpeakerConditioningForCurrentTake(
                  samples: mix, requiringVoiceLockEnabled: false
              )
        else { return .unavailable }
        let pipeline = makePipeline(for: ApplicationCategory.unknown)
        func write(_ voice: SpeakerConditioning?) async -> String? {
            let heard = try? await transcriber.transcribeTimed(
                samples: mix, speakerConditioning: voice, marks: true, shouldYield: { false }
            )
            return heard.map { pipeline.run($0.text).output.text }
        }
        guard let own = await write(voice),
              !own.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let all = await write(nil)
        else { return .unavailable }
        return .visit(CafeVisit(withVoice: own, without: all, sound: mix))
    }

    /// Both texts of one lesson. `nil` where there is no voice to follow.
    func cafe(around lesson: [Float]) async -> CafeVisit? {
        if case let .visit(visit) = await cafeOutcome(around: lesson) { return visit }
        return nil
    }

    /// The page of the lesson is left, or the voice is taught anew or deleted.
    func forgetLesson() {
        isReadingCafeLesson = false
        lessonSound = nil
        cafeVisit = nil
    }

    /// Whether a door to "Reed aloud" may be shown: the voice is known and
    /// readable, both models are ready, and the app speaks English or Russian.
    var canPlayGame: Bool {
        let language = L10n.shared.language
        return knowsVoice
            && voiceLockStore?.isUnreadable != true
            && diarizationModelState.isReady
            && modelState.isReady
            && (language == .english || language == .russian)
    }

    /// The runner for "Reed aloud".
    var game: GameRunner? {
        let language = L10n.shared.language
        guard canPlayGame else {
            if let existing = gameRunner {
                existing.leave()
                gameRunner = nil
            }
            return nil
        }
        if let existing = gameRunner, existing.language == language { return existing }
        gameRunner?.leave()
        nonisolated(unsafe) let defaults = self.defaults
        let inputDevice = self.inputDevice
        let protectedInputDevice = self.protectedInputDevice
        let activeInputDeviceUID = self.activeInputDeviceUID
        let microphoneFactory = self.makeGameMicrophone
        let runner = GameRunner(
            language: language,
            dictationLanguages: dictationLanguages,
            defaults: defaults,
            resolveInput: {
                let explicitUID = defaults.string(forKey: Keys.inputDevice)
                    .flatMap { $0.isEmpty ? nil : $0 }
                let deviceID = explicitUID.flatMap(inputDevice) ?? protectedInputDevice(AudioRoutingPolicy(
                    protectBluetoothA2DP: !RetiredSwitch.protectBluetoothA2DP.isOff(in: defaults),
                    preferExternalMicOverBuiltIn: true,
                    pinnedInputDeviceID: explicitUID
                ))
                let uid = activeInputDeviceUID(deviceID)
                return GameInputSelection(deviceID: deviceID, deviceUID: uid)
            },
            makeMicrophone: { deviceID in
                if let microphoneFactory { return microphoneFactory(deviceID) }
                return MicrophoneAudioSource(preferredInputDeviceID: deviceID)
            },
            output: makeGameOutput?() ?? GameSoundPlayer(),
            recognizer: makeGameRecognizer?() ?? AppGameRecognizer(state: self),
            requestMicrophoneAccess: { [weak self] in
                self?.gameMicrophoneAccess() ?? Task { false }
            },
            microphoneBusyReason: { [weak self] in
                guard let self else { return nil }
                if self.dictationState != .idle {
                    return L10n.tr("Dictation is in progress. Wait for it to finish.")
                }
                if self.meetingState != .idle || self.voiceLockTeachingSource != nil {
                    return L10n.tr("A recording is already running.")
                }
                return nil
            },
            streamStallTimeout: gameStreamStallTimeout
        )
        runner.onLeave = { [gameDiarizer] in Task { await gameDiarizer.unload() } }
        gameRunner = runner
        return runner
    }

    private func finishGamePress() {
        guard let press = pendingGamePress else { return }
        pendingGamePress = nil
        // A quick key-up can still be waiting for the double-tap window to close.
        if !press.hardware, !press.handsFree, let keys = hotkeyMonitor as? GlobalHotkeyMonitor,
           !gameKeyIsDown(keys.hotkey.keyCode) { return }
        guard dictationState == .idle, explainIfNotReady() else { return }
        syncStreamLongTakes()
        controller?.begin(
            handsFree: press.handsFree, isEnabled: isDictationReady,
            isModelReady: modelState.isReady, destination: { press.target }
        )
        if !press.hardware { keyTake = controller?.lastAdmission }
    }

    /// The question belongs to the app. A key may cancel the game while the
    /// answer is still on its way. Never query the permission daemon on main.
    private func gameMicrophoneAccess() -> Task<Bool, Never> {
        if let gamePermissionTask { return gamePermissionTask }
        let revision = gameGrantRevision
        let reader = permissions
        let task = Task { @MainActor [weak self] in
            let allowed: Bool = await withCheckedContinuation { done in
                Self.permissionQueue.async { done.resume(returning: reader.microphoneGranted) }
            }
            guard let self else { return false }
            defer { self.gamePermissionTask = nil }
            var granted = allowed
            if !granted, revision == self.gameGrantRevision,
               self.gameRunner?.isStarting == true || self.pendingGamePress != nil {
                granted = await self.requestMicrophoneAccess()
            }
            // The poll may have seen the grant, or a later revocation, first.
            if revision != self.gameGrantRevision {
                granted = self.microphoneGranted
            } else if granted != self.microphoneGranted {
                self.microphoneGranted = granted
            }
            if granted, self.microphoneRefused { self.microphoneRefused = false }
            if self.pendingGamePress != nil {
                self.finishGamePress()
                return false
            }
            return granted
        }
        gamePermissionTask = task
        return task
    }

    /// A load may outlive the window. The worker takes no page, and a
    /// cancelled reader leaves the stream without waiting for the worker.
    private func waitForGameEngine() async {
        let (stream, signal) = AsyncStream<Void>.makeStream()
        guard !Task.isCancelled else { return }
        // The shared load survives cancellation. Let its owner arm idle unload.
        Task { @MainActor [weak self] in
            defer { signal.finish() }
            await self?.warmUpEngineSilentlyForGame()
        }
        for await _ in stream {}
    }

    /// Recognizes one piece of a game page over the same Voice Lock path as `cafe(around:)`,
    /// returning the recognizer's own text before the pipeline.
    ///
    /// A dictation goes first. The page waits for its end before every step and
    /// retries the interrupted piece without repeating the rest of the page.
    func recognizeGamePage(
        samples: [Float],
        withVoice: Bool,
        deviceUID: String?
    ) async -> String? {
        guard !samples.isEmpty else { return nil }
        let arbiter = engineArbiter
        let isCancelled = OSAllocatedUnfairLock(initialState: false)
        return await withTaskCancellationHandler { () async -> String? in
            var voice: SpeakerConditioning?
            while await dictationHasEnded() {
                guard let transcriber else { return nil }
                if !isEngineReady {
                    await waitForGameEngine()
                    guard !Task.isCancelled, isEngineReady else { return nil }
                    continue
                }
                // A shared inference warm-up cannot be interrupted once
                // joined. Wait outside the engine while it is busy.
                if await transcriber.isBusy {
                    try? await Task.sleep(for: .milliseconds(25))
                    continue
                }
                guard !Task.isCancelled else { return nil }
                if arbiter.isDictationActiveNow { continue }
                if withVoice, voice == nil {
                    guard transcriber.hasSpeakerConditioning,
                          let known = await prepareGameSpeakerConditioning(samples: samples, deviceUID: deviceUID)
                    else { return nil }
                    voice = known
                    continue
                }
                do {
                    let heard = try await transcriber.transcribeTimed(
                        samples: samples,
                        speakerConditioning: voice,
                        marks: true,
                        shouldYield: { arbiter.isDictationActiveNow || isCancelled.withLock { $0 } }
                    )
                    // What was written without the voice must not pass for
                    // Voice Lock's.
                    return withVoice && !heard.usedSpeakerConditioning ? nil : heard.text
                } catch ASREngineError.cancelled {
                    // A dictation went first, and may be over already.
                } catch {
                    return nil
                }
            }
            return nil
        } onCancel: {
            isCancelled.withLock { $0 = true }
        }
    }

    /// False once the page belongs to nobody. Looks again and again, because
    /// the arbiter's own wait can't be cancelled and would keep the sound.
    private func dictationHasEnded() async -> Bool {
        while engineArbiter.isDictationActiveNow, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(25))
        }
        return !Task.isCancelled
    }

    /// Prepares a cold engine for the game without recording any entry to
    /// `diagnostics` or `engineLog`, keeping the game's no-log promise intact.
    private func warmUpEngineSilentlyForGame() async {
        guard let transcriber, modelState.isReady, let activeModel else { return }
        if let engineWarmupTask {
            _ = await engineWarmupTask.value
            return
        }
        let folder = activeModel.current
        do {
            try await transcriber.prepare(modelDirectory: folder)
            guard await dictationHasEnded(), !isEngineReady else { return }
            try await transcriber.warmUpInference()
            guard !Task.isCancelled else { return }
            suppressDiagnosticsForGame = true
            isEngineReady = true
            suppressDiagnosticsForGame = false
            shouldStayUnloadedUntilUse = false
            engineLoadFailure = nil
            rescheduleIdleUnload()
        } catch {
            // Leave cold and return nil from `recognizeGamePage` without logging.
        }
    }

    fileprivate func gamePipeline() -> any TextProcessing {
        makePipeline(for: ApplicationCategory.unknown)
    }

    /// Builds `SpeakerConditioning` for the game using the known voice profile
    /// for the microphone UID captured off-main when the game opened it.
    private func prepareGameSpeakerConditioning(
        samples: [Float],
        deviceUID: String?
    ) async -> SpeakerConditioning? {
        if let override = gameSpeakerConditioning {
            return await override(samples)
        }
        guard !samples.isEmpty,
              diarizationModelState.isReady,
              let modelDir = diarizationModelDirectory
        else { return nil }
        let key = VoiceLockProfileStore.deviceKey(for: deviceUID)
        guard let profile = VoiceLockReference.choose(
            from: voiceLockProfiles,
            key: key,
            requiredSeconds: voiceLockGate.requiredEnrolledSeconds
        ) else { return nil }
        return await gameDiarizer.speakerConditioning(
            samples: samples,
            profile: profile,
            modelDirectory: modelDir
        )
    }

    public func resetVoiceLockTeachingUI() {
        voiceLockTeachingTask?.cancel()
        voiceLockTeachingTask = nil
        voiceLockTeachingSource?.stop()
        voiceLockTeachingSource = nil
        voiceLockTeachingState = .idle
        isVoiceFromDictations = false
    }

    /// Only for an explicit request to learn from saved dictations. Opening
    /// Voice Lock is not such a request. A frequent speaker can be a guest.
    func learnVoiceFromDictations() {
        guard voiceLockTeachingState == .idle, voiceLockTeachingTask == nil,
              !knowsVoice, voiceLockStore?.isUnreadable != true,
              diarizationModelState.isReady, let modelDirectory = diarizationModelDirectory else { return }
        let sounds = soundsOfTheOwner()
        guard sounds.count >= OwnerVoice.fewestAlike else { return }
        let deviceUID = activeInputDeviceUID(preferredInputDeviceID)
        let gate = voiceLockGate
        let voiceOf: @Sendable ([Float]) async -> [Float]? = voiceOfSound ?? { [speakerDiarizer] samples in
            await speakerDiarizer.voiceEmbedding(samples: samples, modelDirectory: modelDirectory)
        }
        readingVoiceHistory = true
        voiceLockTeachingTask = Task(priority: .userInitiated) { @MainActor [weak self] in
            // Not a task of its own, so that ending this one ends the reading.
            let takes = await Self.takes(of: sounds, gate: gate, voiceOf: voiceOf)
            // Cancellation and the save both run on the main actor. Never
            // clear a newer lesson's task if this scan was cancelled.
            guard !Task.isCancelled, let self else { return }
            self.voiceLockTeachingTask = nil
            guard !self.knowsVoice, self.historyRetention != .never,
                  self.diarizationModelState.isReady, self.activeVoiceLockDeviceUID == deviceUID,
                  let voice = OwnerVoice.profile(from: takes, gate: gate, deviceUID: deviceUID),
                  self.saveVoice(voice) else { return }
            self.voiceLockEnabled = true
            self.isVoiceFromDictations = true
            self.voiceLockTeachingState = .completed
        }
    }

    /// The dictations as voices. Stops between two of them, and in the middle
    /// of one, as soon as nobody waits for it any more.
    private nonisolated static func takes(
        of sounds: [URL], gate: VoiceLockGate, voiceOf: @Sendable ([Float]) async -> [Float]?
    ) async -> [OwnerVoiceTake] {
        var takes: [OwnerVoiceTake] = []
        for sound in sounds {
            guard !Task.isCancelled else { return [] }
            guard let start = await Self.start(of: sound) else { continue }
            let stats = VoiceLockGate.analyzeAudio(samples: start)
            guard gate.isCleanEnrollmentCandidate(stats: stats, samples: start),
                  let voice = await voiceOf(start) else { continue }
            takes.append(OwnerVoiceTake(embedding: voice, stats: stats))
        }
        return takes
    }

    /// Holding a possible bystander for review and removing words with
    /// Voice Lock are separate decisions. Neither can teach the owner.
    func soundsOfTheOwner() -> [URL] {
        guard historyRetention != .never, !historyErasePending, let historyStore else { return [] }
        return Array(
            history.lazy
                .filter(\.mayTeachOwner)
                .compactMap { historyStore.audioURL(for: $0) }
                .prefix(OwnerVoice.takesLookedAt)
        )
    }

    private nonisolated static func start(of sound: URL) async -> [Float]? {
        guard let stream = try? await AudioFileStream(url: sound) else { return nil }
        let enough = Int(OwnerVoice.secondsOfTake * 16_000)
        var samples: [Float] = []
        while samples.count < enough {
            guard !Task.isCancelled, let more = try? await stream.read() else { return nil }
            if more.isEmpty { break }
            samples += more
        }
        return Array(samples.prefix(enough))
    }

    /// Actively teaches Voice Lock on the active microphone without requiring
    /// the speech model. Captures 16 kHz mono audio, evaluates ~3.5 s chunks,
    /// reports acoustic rejection reasons, and turns Voice Lock on at 12 s.
    /// `fresh` replaces a voice that is known, and only once the new one is
    /// complete: closing the page in the middle loses nothing.
    public func startVoiceLockTeaching(fresh: Bool = false) {
        // Replacing a saved voice is not a request to change who is heard.
        let firstVoice = !knowsVoice
        cancelVoiceOfferCheck()
        homeOffer = nil
        gameRunner?.say(.halt)
        stopVoiceLockTeaching()
        forgetLesson()
        isVoiceFromDictations = false
        voiceLockTeachingTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let auth = AVCaptureDevice.authorizationStatus(for: .audio)
            let granted: Bool
            switch auth {
            case .authorized:
                granted = true
            case .notDetermined:
                granted = await AVCaptureDevice.requestAccess(for: .audio)
                self.refreshPermissions()
            default:
                granted = false
            }
            guard !Task.isCancelled else { return }
            guard granted else {
                self.voiceLockTeachingState = .microphoneDenied
                return
            }

            if !fresh, self.knowsVoice, self.diarizationModelState.isReady {
                self.voiceLockTeachingState = .completed
                return
            }
            let source = LessonMicrophone(preferredInputDeviceID: self.preferredInputDeviceID)
            let input = source.inputDeviceID
            let deviceUID = self.activeInputDeviceUID(input)
            // A kept voice that cannot be read stays until the new one is whole.
            let fresh = fresh || self.voiceLockStore?.isUnreadable == true
            var taught = fresh ? nil : self.voiceLockProfiles[VoiceLockProfileStore.deviceKey(for: deviceUID)]

            let required = self.voiceLockGate.requiredEnrolledSeconds
            var enrolled = taught?.enrolledSeconds ?? 0
            var promptIndex = 0
            var feedback: VoiceLockTeachingFeedback?

            let ring = VoiceLockTeachingRing()
            let inputLevel = await Self.inputLevel(of: input)
            // Stopped meanwhile: the microphone must not open any more.
            guard !Task.isCancelled else { return }
            self.voiceLockTeachingSource = source
            defer {
                source.stop()
                if self.voiceLockTeachingSource === source {
                    self.voiceLockTeachingSource = nil
                }
            }
            do {
                try await source.start { block in ring.append(block.samples) }
            } catch {
                guard !Task.isCancelled else { return }
                return self.lessonLostMicrophone(enrolled: enrolled, required: required, line: promptIndex)
            }
            guard !Task.isCancelled else { return }

            var lastVoicedAt = Date()
            var piece = VoiceLockLessonPiece()
            // What counted, for the café.
            var read: [Float] = []

            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(60))
                guard !Task.isCancelled else { break }

                let observation = ring.poll(at: Date(), lastActivity: &lastVoicedAt,
                                            minimumDBFS: self.voiceLockGate.minEnrollmentRMSDBFS)
                if observation.gone {
                    return self.lessonLostMicrophone(enrolled: enrolled, required: required, line: promptIndex)
                }
                let level = observation.level
                if observation.active, feedback == .silence { feedback = nil }
                if observation.silent {
                    feedback = .silence
                    piece.beginAnew()
                }

                self.voiceLockTeachingState = .listening(
                    enrolledSeconds: min(required, enrolled),
                    requiredSeconds: required,
                    level: level,
                    promptIndex: promptIndex,
                    feedback: feedback
                )

                guard let chunk = ring.takeIfAtLeast(Int(piece.seconds * 16_000)),
                      self.diarizationModelState.isReady,
                      let modelDir = self.diarizationModelDirectory else {
                    continue
                }

                let gate = self.voiceLockGate
                let diarizer = self.speakerDiarizer
                let (stats, rejection) = await Task.detached(priority: .userInitiated) {
                    let stats = VoiceLockGate.analyzeAudio(samples: chunk)
                    return (stats, gate.diagnoseEnrollmentCandidate(stats: stats, samples: chunk))
                }.value
                guard !Task.isCancelled else { break }

                if let rejection {
                    switch rejection {
                    case .tooShort:
                        // A breath between two lines: what was said before it
                        // still counts.
                        if piece.isKeptWithTooLittleVoice() { ring.putBack(chunk) }
                        continue
                    case .tooQuiet: feedback = .tooQuiet
                    case .tooNoisy: feedback = .tooNoisy
                    case .anotherVoice: feedback = .anotherVoice
                    case .notAWhisper: feedback = .notAWhisper
                    }
                    piece.beginAnew()
                    continue
                }

                piece.beginAnew()

                guard let embedding = await diarizer.voiceEmbedding(samples: chunk, modelDirectory: modelDir) else {
                    continue
                }
                guard !Task.isCancelled else { break }

                switch gate.enrollChecked(
                    profile: taught,
                    embedding: embedding,
                    stats: stats.readAloud(seconds: Double(chunk.count) / 16_000),
                    activeDeviceUID: deviceUID
                ) {
                case let .success(updated):
                    var savedProfile = updated
                    let ready = savedProfile.isReady(requiredSeconds: required)
                    read += chunk
                    if ready, taught?.isReady(requiredSeconds: required) != true {
                        // Turned up or down while they read, it says nothing.
                        savedProfile.keepInputLevel(await Self.inputLevel(of: input) == inputLevel ? inputLevel : nil)
                    }
                    if ready, !read.isEmpty,
                       let cond = await diarizer.speakerConditioning(
                           samples: read,
                           profile: savedProfile,
                           modelDirectory: modelDir
                       ),
                       let selfVoice = LipVoiceMatchGate.VoiceLikeness(fddt: cond.fddt),
                       let selfLikeness = LipVoiceMatchGate.SeeingLockRule.enrollmentSelfLikeness(from: selfVoice) {
                        guard !Task.isCancelled else { return }
                        savedProfile.enrollmentSelfLikeness = selfLikeness
                    }
                    if ready || !fresh, !self.saveVoice(savedProfile) {
                        self.voiceLockTeachingState = .listening(
                            enrolledSeconds: enrolled,
                            requiredSeconds: required,
                            level: 0,
                            promptIndex: promptIndex,
                            feedback: .notSaved
                        )
                        return
                    }
                    taught = savedProfile
                    enrolled = savedProfile.enrolledSeconds
                    feedback = nil
                    promptIndex = (promptIndex + 1) % 4
                    if ready {
                        if firstVoice { self.voiceLockEnabled = true }
                        self.lessonSound = read
                        self.voiceLockTeachingState = .completed
                        self.learnVoiceCleanerOwnerIfEnabled(from: read)
                        return
                    }
                case let .failure(reason):
                    switch reason {
                    case .tooShort: break
                    case .tooQuiet: feedback = .tooQuiet
                    case .tooNoisy: feedback = .tooNoisy
                    case .anotherVoice: feedback = .anotherVoice
                    case .notAWhisper: feedback = .notAWhisper
                    }
                }
            }
        }
    }

    /// A voice that is taught to the end is the only one. Until then its
    /// beginning is kept beside whatever else there is. What is not on the disk
    /// is not known: it would be gone after a restart, with the lock still on.
    @discardableResult
    func saveVoice(_ profile: VoiceLockProfile) -> Bool {
        let key = VoiceLockProfileStore.deviceKey(for: profile.enrolledDeviceUID)
        _ = finishDeletion(for: .forgetMyVoice)
        do {
            if profile.isReady(requiredSeconds: voiceLockGate.requiredEnrolledSeconds) {
                try voiceLockStore?.replaceAll(with: profile)
                // Up to 0.76 the switch of the lips outlived the voice that was deleted. A new voice
                // alone opens no camera: whoever wants it says so, or reads into it now.
                if !knowsVoice, readsMyLips, !lipsWereAskedFor, !isReadingLines { turnOffLips() }
                if !isReadingLines || readingLesson?.knowsMouth != true { forgetYourMouth() }
                voiceLockProfiles = [key: profile]
                clearVoiceCleanerOwner()
                try? threeMicDirectionStore?.clear()
                try? whisperOwnerPlaceStore?.clear()
                usualVoices = [:]
            } else if voiceLockProfiles.isEmpty {
                // Also where a voice that should be gone is still in the file.
                try voiceLockStore?.replaceAll(with: profile)
                voiceLockProfiles[key] = profile
            } else {
                try voiceLockStore?.save(profile)
                voiceLockProfiles[key] = profile
            }
        } catch {
            return false
        }
        voiceLockProfile = profile
        hasUnreadableVoiceProfile = false
        voicePack.updatePlan()
        return true
    }

    /// The setting that keeps the words of a running dictation off the screen
    /// although "Show words while I talk" is on. Its row names it, because a
    /// switch that is on and shows nothing looks broken.
    var livePreviewCover: LivePreviewCover? {
        if coverHistoryText { return .coveredText }
        return isVoiceLockActive ? .voiceLock : nil
    }

    /// How the words of the take that starts now reach the capsule, or nil when
    /// another setting covers them. With `showsLivePreview` off, no look runs
    /// until the person points at the small window.
    private func liveWordsSource(heardBy quietTake: QuietTake) -> LiveWords.Source? {
        guard let transcriber, livePreviewCover == nil else { return nil }
        return LiveWords.Source(looks: LiveWordsPace.current, alwaysShows: showsLivePreview) { samples in
            try await transcriber.transcribeTimed(
                samples: quietTake.raisedForALook(samples),
                speakerConditioning: nil,
                marks: false,
                shouldYield: { false }
            )
        }
    }

    func syncLiveWordsPresentation() {
        guard let take = (overlay as? any TakeShowing)?.shownTake else { return }
        take.setLiveWordsConfiguration(alwaysShows: showsLivePreview, cover: livePreviewCover)
    }

    private func invalidateVoiceLockEnrollment() {
        voiceLockResetGeneration &+= 1
        voiceCleaners?.ownerGeneration.withLock { $0 &+= 1 }
    }

    private func warmVoiceLockModelIfNeeded() {
        guard voiceLockEnabled,
              diarizationModelState.isReady,
              let modelDir = diarizationModelDirectory else { return }
        let diarizer = speakerDiarizer
        Task.detached(priority: .utility) {
            await diarizer.warmEmbeddingModel(modelDirectory: modelDir)
        }
    }

    func prepareSpeakerConditioningForCurrentTake(
        samples: [Float],
        requiringVoiceLockEnabled: Bool = true
    ) async -> SpeakerConditioning? {
        let allowed = !requiringVoiceLockEnabled || voiceLockEnabled
        if let personInSound, allowed { return await personInSound(samples) }
        guard !samples.isEmpty,
              allowed,
              diarizationModelState.isReady,
              let modelDir = diarizationModelDirectory else {
            return nil
        }
        let key = UsualVoice.Reading.current?.microphone
            ?? VoiceLockProfileStore.deviceKey(for: activeInputDeviceUID(preferredInputDeviceID))
        guard let profile = voiceSample(on: key) else { return nil }
        let diarizer = speakerDiarizer
        return await takeVoice.look(at: samples, for: profile) {
            await diarizer.speakerConditioning(samples: samples, profile: profile, modelDirectory: modelDir)
        }
    }

    /// Check the same unraised sound and speaker rows the recognizer used. A first
    /// speculative reading can still become the whole take when the key comes up.
    private func strangerAlone(in result: ASRResult, samples: [Float], voice: SpeakerConditioning?) async -> Bool {
        guard result.usedSpeakerConditioning, !result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !RecognitionCut.current.before, samples.count <= SecondEarSource.longestTake,
              let voice, !voice.usedWhisperedMark, voiceLockEnabled else { return false }
        let key = UsualVoice.Reading.current?.microphone
            ?? VoiceLockProfileStore.deviceKey(for: activeInputDeviceUID(preferredInputDeviceID))
        guard let profile = voiceSample(on: key) else { return false }
        let gate = voiceLockGate
        return await Task.detached(priority: .userInitiated) {
            gate.shouldHoldStranger(fddt: voice.fddt, samples: samples, profile: profile)
        }.value
    }

    func prepareSpokenSpeakerConditioningForCurrentTake(
        samples: [Float]
    ) async -> SpeakerConditioning? {
        guard !samples.isEmpty,
              voiceLockEnabled,
              diarizationModelState.isReady,
              let modelDir = diarizationModelDirectory else {
            return nil
        }
        let deviceUID = activeInputDeviceUID(preferredInputDeviceID)
        let key = VoiceLockProfileStore.deviceKey(for: deviceUID)
        guard let profile = VoiceLockReference.choose(
            from: voiceLockProfiles,
            key: key,
            requiredSeconds: voiceLockGate.requiredEnrolledSeconds
        ) else {
            return nil
        }
        let diarizer = speakerDiarizer
        return await diarizer.spokenSpeakerConditioning(samples: samples, profile: profile, modelDirectory: modelDir)
    }

    /// The microphones are joined for a voice that is taught and that Voice Lock can hear.
    func tellMicrophonesOfTheVoice() {
        let readyProfiles = voiceLockProfiles.values.filter {
            $0.isReady(requiredSeconds: voiceLockGate.requiredEnrolledSeconds)
        }
        // A lesson hears one microphone as it is, also where the voice is known (`ReadingLesson`).
        let hasVoice = voiceLockEnabled && !isReadingLines && diarizationModelState.isReady
            && diarizationModelDirectory != nil && !readyProfiles.isEmpty
        threeMicProvider?.knowsVoice = hasVoice
        threeMicProvider?.hearsOneMicrophone = isReadingLines
        // It or "Only me" was switched off soon after a take, or a lesson has begun: the
        // ordinary microphone comes back now.
        if threeMicProvider?.aims() != true || isReadingLines {
            MicrophoneCapture.stopWantingThreeMicrophones()
        }
        threeMicProvider?.prepareToAim { [weak provider = threeMicProvider] in
            guard let provider, provider.aims(), provider.wantsThreeMicrophones() else { return }
            MicrophoneCapture.wantThreeMicrophones()
        }
        let wantsWhisperOwner = isTrying(.whisperOwner)
        threeMicProvider?.knowsWhisper = hasVoice
            && wantsWhisperOwner
            && readyProfiles.contains { $0.hasWhisperedMark }
            && whisperOwnerLoader.engineIfAvailable() != nil
    }

    /// Ramble has just asked for a whisper, so already the first one is aimed.
    func expectWhisper() {
        guard threeMicProvider?.aims() == true else { return }
        MicrophoneCapture.getThreeMicrophonesReady(on: preferredInputDeviceID)
    }

    /// Per-take source for the hidden three-microphone whisper owner judge.
    /// Returns `nil` when switch is off, model is missing, place is unlearned,
    /// or no whispered mark is taught (byte-for-byte today's behaviour).
    func whisperOwnerSource(microphone: String?) -> WhisperOwnerSource? {
        guard isTrying(.whisperOwner),
              voiceLockEnabled,
              diarizationModelState.isReady,
              let modelDir = diarizationModelDirectory,
              deletionProblems[.forgetMyVoice] != .stuck,
              deletionProblems[.deleteAllHistory] != .stuck,
              let placeStore = whisperOwnerPlaceStore,
              placeStore.hasLearnedPlace,
              let engine = whisperOwnerLoader.engineIfAvailable() else {
            return nil
        }
        let fallbackKey = activeVoiceLockDeviceUID.map(VoiceLockProfileStore.deviceKey(for:))
        guard let activeKey = microphone ?? fallbackKey, !activeKey.isEmpty,
              let profile = VoiceLockReference.choose(
                  from: voiceLockProfiles,
                  key: activeKey,
                  requiredSeconds: voiceLockGate.requiredEnrolledSeconds
              ),
              let spokenMark = profile.anchorEmbedding,
              let whisperedMark = profile.mark(in: .whispered)?.embedding,
              let judge = OreWhisperOwnerJudge(
                  engine: engine,
                  diarizer: speakerDiarizer,
                  modelDirectory: modelDir,
                  spokenMark: spokenMark,
                  whisperedMark: whisperedMark,
                  placeStore: placeStore
              ) else {
            return nil
        }
        let enrolledKey = profile.enrolledDeviceUID.map(VoiceLockProfileStore.deviceKey(for:))
        let microphoneChanged = enrolledKey != activeKey
        let usualProven = usualVoices[activeKey]?.isProven(for: profile.updatedAt) == true
        let startResetGen = voiceLockResetGeneration
        let startPlaceGen = placeStore.currentGeneration
        return WhisperOwnerSource(
            judge: judge,
            timeout: WhisperOwnerRule.judgeTimeout,
            microphoneChanged: microphoneChanged,
            usualVoiceProvenOnActiveMic: usualProven,
            isOwnerValid: { [weak self, placeStore] in
                guard let self else { return false }
                return self.voiceLockEnabled
                    && self.hasWhisperedVoiceMark
                    && self.voiceLockResetGeneration == startResetGen
                    && placeStore.currentGeneration == startPlaceGen
            }
        )
    }

    /// Updates the stored whisper-owner mouth place off the main actor after a
    /// verified solo quiet built-in spoken take (`ore_place_add`).
    func enrollQuietWhisperOwnerPlace(_ raw: WhisperOwnerRawAudio) {
        guard isTrying(.whisperOwner),
              voiceLockEnabled,
              hasWhisperedVoiceMark,
              whisperOwnerLoader.engineIfAvailable() != nil,
              deletionProblems[.forgetMyVoice] != .stuck,
              deletionProblems[.deleteAllHistory] != .stuck,
              let placeStore = whisperOwnerPlaceStore,
              let channels = raw.take() else {
            raw.discard()
            return
        }
        let expectedGeneration = placeStore.currentGeneration
        Task.detached(priority: .utility) {
            _ = placeStore.add(raw48: channels, expectedGeneration: expectedGeneration)
        }
    }

    /// Updates the stored 1,025-bin owner direction prior off the main actor
    /// after a verified solo quiet built-in MacBook take finishes.
    func enrollQuietThreeMicDirection(_ enroller: ThreeMicQuietDirectionEnroller) {
        guard voiceLockEnabled,
              threeMicProvider?.isEnabled() == true,
              deletionProblems[.forgetMyVoice] != .stuck,
              deletionProblems[.deleteAllHistory] != .stuck else {
            enroller.discard()
            return
        }
        let expectedGeneration = (threeMicDirectionStore ?? threeMicProvider?.currentDirectionStore)?.currentGeneration
        Task.detached(priority: .utility) {
            _ = enroller.run(expectedGeneration: expectedGeneration)
        }
    }

    /// Voice Lock's 80 ms rows for the three-microphone joiner; `nil` when
    /// Voice Lock is off or has no sample for this device.
    private func voiceLockMarksForThreeMic(
        samples16k: [Float],
        deviceUID: String?
    ) async -> ThreeMicMarks? {
        guard !samples16k.isEmpty,
              voiceLockEnabled,
              diarizationModelState.isReady,
              let modelDir = diarizationModelDirectory else {
            return nil
        }
        let resolvedUID = deviceUID ?? activeInputDeviceUID(preferredInputDeviceID)
        let key = VoiceLockProfileStore.deviceKey(for: resolvedUID)
        guard let profile = VoiceLockReference.choose(
            from: voiceLockProfiles,
            key: key,
            requiredSeconds: voiceLockGate.requiredEnrolledSeconds
        ) else {
            return nil
        }
        let diarizer = speakerDiarizer
        return await diarizer.speakerConditioning(
            samples: samples16k,
            profile: profile,
            modelDirectory: modelDir
        ).map { ThreeMicMarks(rows: $0.fddt, isWhispered: $0.usedWhisperedMark) }
    }

    /// Looks at the voices of a take while it is spoken, where Voice Lock will
    /// ask about them after the key.
    private func voiceAhead() -> VoiceAhead? {
        guard diarizationModelState.isReady, let folder = diarizationModelDirectory,
              transcriber?.hasSpeakerConditioning == true else { return nil }
        let key = VoiceLockProfileStore.deviceKey(for: activeInputDeviceUID(preferredInputDeviceID))
        let isLocked = voiceLockEnabled && VoiceLockReference.choose(
            from: voiceLockProfiles, key: key, requiredSeconds: voiceLockGate.requiredEnrolledSeconds
        ) != nil
        return isLocked ? VoiceAhead(speakerDiarizer, modelDirectory: folder) : nil
    }

    /// Computes dense 80 ms owner-voice likeness from where Voice Lock keeps
    /// the owner's marks (`voiceLockProfiles` + `speakerDiarizer`), carrying
    /// `profile.enrollmentSelfLikeness` when the owner recorded a sample and
    /// `nil` otherwise (which keeps today's words letter-for-letter untouched).
    func ownerVoiceLikenessForCurrentTake(
        samples: [Float],
        sampleRate: Int
    ) async -> LipVoiceMatchGate.VoiceLikeness? {
        guard !samples.isEmpty,
              sampleRate == CoreMLSpeakerDiarizer.sampleRate,
              voiceLockEnabled,
              diarizationModelState.isReady,
              let modelDir = diarizationModelDirectory else {
            return nil
        }
        let deviceUID = activeInputDeviceUID(preferredInputDeviceID)
        let key = VoiceLockProfileStore.deviceKey(for: deviceUID)
        guard let profile = VoiceLockReference.choose(
            from: voiceLockProfiles,
            key: key,
            requiredSeconds: voiceLockGate.requiredEnrolledSeconds
        ) else {
            return nil
        }
        let diarizer = speakerDiarizer
        if let cond = await diarizer.speakerConditioning(
            samples: samples,
            profile: profile,
            modelDirectory: modelDir
        ),
        !cond.fddt.isEmpty,
        let voice = LipVoiceMatchGate.VoiceLikeness(
            fddt: cond.fddt,
            enrollmentLikeness: cond.usedWhisperedMark ? nil : profile.enrollmentSelfLikeness
        ) {
            return voice
        }
        if let scan = await diarizer.voiceScan(
            samples: samples,
            against: profile.embedding,
            modelDirectory: modelDir
        ),
        !scan.stepSimilarities.isEmpty {
            return LipVoiceMatchGate.VoiceLikeness(
                stepSimilarities: scan.stepSimilarities,
                enrollmentLikeness: profile.enrollmentSelfLikeness
            )
        }
        return nil
    }

    private func evaluateVoiceLockWordsForCurrentTake(
        words: [ASRResult.Word],
        samplesProvider: @Sendable () async -> [Float]?
    ) async -> VoiceLockWordFilterResult {
        // Match the choice displayed in Settings. A stale preference alone
        // does not authorize using a guest's dictation to teach Voice Lock.
        guard isVoiceLockActive else { return .passThrough(.profileNotReady) }
        let key = VoiceLockProfileStore.deviceKey(for: activeVoiceLockDeviceUID)
        return await compareWords(words, recordedOn: key, samplesProvider: samplesProvider)
    }

    private func compareWords(
        _ words: [ASRResult.Word], recordedOn key: String,
        samplesProvider: @Sendable () async -> [Float]?
    ) async -> VoiceLockWordFilterResult {
        // With a known voice the caller holds the take if it cannot check it.
        guard diarizationModelState.isReady, let modelDir = diarizationModelDirectory else {
            return .passThrough(.similarityUnavailable)
        }
        guard let audio = await samplesProvider(), !audio.isEmpty else {
            return .passThrough(.similarityUnavailable)
        }

        let gate = voiceLockGate

        let stats = await Task.detached(priority: .userInitiated) {
            VoiceLockGate.analyzeAudio(samples: audio)
        }.value

        guard let profile = VoiceLockReference.choose(
            from: voiceLockProfiles, key: key,
            requiredSeconds: gate.requiredEnrolledSeconds
        ) else {
            return .passThrough(.profileNotReady)
        }
        return await compareWords(words, audio: audio, stats: stats, profile: profile, modelDirectory: modelDir)
    }

    private func compareWords(
        _ words: [ASRResult.Word], audio: [Float], stats: VoiceLockAudioStats,
        profile: VoiceLockProfile, modelDirectory modelDir: URL
    ) async -> VoiceLockWordFilterResult {
        // The voice is compared on the terms of the microphone that taught it.
        if voiceLockGate.precheckFailOpen(
            stats: stats, activeDeviceUID: profile.enrolledDeviceUID, profile: profile
        ) != nil { return .suppressAll(score: 0) }
        return await speakerDecision(
            words: words, audio: audio, stats: stats, profile: profile, modelDirectory: modelDir
        )
    }

    /// The words of a take taken up again from History that may be shown.
    ///
    /// Voice Lock left words out of this take, and its recording still holds
    /// them. It is checked against the voice known for the microphone it was
    /// recorded on, whatever the switch says now. A check that cannot run
    /// allows nothing, as in a live take.
    private func wordsAllowed(
        in result: ASRResult, of entry: HistoryEntry, audio: URL
    ) async -> (text: String, words: [ASRResult.Word]) {
        // A sound brought back from a damaged list no longer says whether the
        // lock left it out. While the lock is on, it is asked again.
        guard let key = entry.voiceLockDeviceKey
            ?? (entry.text.isEmpty && isVoiceLockActive ? VoiceLockProfileStore.defaultDeviceKey : nil)
        else { return (result.text, result.words) }
        let gate = voiceLockGate
        guard let profile = VoiceLockReference.choose(
            from: voiceLockProfiles, key: key, requiredSeconds: gate.requiredEnrolledSeconds
        ), diarizationModelState.isReady,
              let modelDirectory = diarizationModelDirectory,
              let samples = try? await AudioFileReader().samplesOnDiskQueue(from: audio), !samples.isEmpty
        else { return ("", []) }
        let stats = await Task.detached(priority: .userInitiated) {
            VoiceLockGate.analyzeAudio(samples: samples)
        }.value
        guard gate.precheckFailOpen(
            stats: stats, activeDeviceUID: profile.enrolledDeviceUID, profile: profile
        ) == nil else { return ("", []) }
        switch await speakerDecision(
            words: result.words, audio: samples, stats: stats, profile: profile, modelDirectory: modelDirectory
        ) {
        case .passThrough(.speakerMatched):
            return (result.text, result.words)
        case .passThrough, .suppressAll, .unavailable:
            return ("", [])
        case let .keepSubset(indices):
            let words = indices.compactMap { result.words.indices.contains($0) ? result.words[$0] : nil }
            let text = words.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }.joined(separator: " ")
            return (text, words)
        }
    }

    /// Whose voice the words are in.
    private func speakerDecision(
        words: [ASRResult.Word],
        audio: [Float],
        stats: VoiceLockAudioStats,
        profile known: VoiceLockProfile,
        modelDirectory modelDir: URL
    ) async -> VoiceLockWordFilterResult {
        let gate = voiceLockGate
        let diarizer = speakerDiarizer
        // Frozen Round 5 camera-free mark-anchored Voice Lock (M_NoCam):
        // gated off by default until the TS2 honest count passes. Without a
        // recorded enrollment mark, falls straight through to today's Voice Lock.
        if isMarkAnchoredVoiceLockSwitchActive,
           let mark = known.enrollmentSelfLikeness,
           !words.isEmpty,
           let cond = await diarizer.speakerConditioning(
               samples: audio,
               profile: known,
               modelDirectory: modelDir
           ),
           !cond.usedWhisperedMark,
           !cond.fddt.isEmpty,
           let ownerVoice = LipVoiceMatchGate.VoiceLikeness(
               fddt: cond.fddt,
               enrollmentLikeness: mark
           ) {
            let outcome = LipVoiceMatchGate.SeeingLockRule.default.filterWords(
                words: words,
                ownerVoice: ownerVoice,
                signal: nil
            )
            if outcome.keptIndices.isEmpty {
                return .suppressAll(score: 0)
            }
            if outcome.didDropWords {
                return .keepSubset(keptIndices: outcome.keptIndices)
            }
            return .passThrough(.speakerMatched)
        }
        if !words.isEmpty,
           let scanned = await diarizer.voiceScan(
               samples: audio,
               profile: known,
               modelDirectory: modelDir
           ) {
            let timedWords = words.map {
                VoiceLockTimedWord(
                    startSeconds: max(0.0, $0.start),
                    endSeconds: max(max(0.0, $0.start), $0.end)
                )
            }
            return gate.viterbiFilterWords(
                enabled: true,
                stats: stats,
                activeDeviceUID: known.enrolledDeviceUID,
                profile: known,
                words: timedWords,
                wholeSimilarity: scanned.wholeSimilarity,
                stepSimilarities: scanned.stepSimilarities
            )
        }

        let similarity = await diarizer.voiceSimilarity(
            samples: audio,
            profile: known,
            modelDirectory: modelDir
        )
        switch gate.evaluate(
            stats: stats,
            wholeSimilarity: similarity?.whole,
            maxSubWindowSimilarity: similarity?.maxSubWindow,
            activeDeviceUID: known.enrolledDeviceUID,
            profile: known
        ) {
        case let .keep(reason):
            return .passThrough(reason)
        case let .suppressStranger(score):
            return .suppressAll(score: score)
        }
    }

    public func deleteModel() {
        // Dictation in progress - the model is currently at work. To remove it from under oneself means
        // lose what was already said and show the loading error instead.
        //
        // The check comes before the rest on purpose: a person needs an answer to
        // your own pressing, and not silence due to the fact that something is not inside.
        guard dictationState == .idle else {
            notify(
                DictationNotice(
                    kind: .warning,
                    message: L10n.tr("Dictation is in progress. Wait for it to finish.")
                )
            )
            return
        }
        guard let store else { return }

        // Deletion is an ownership boundary, not another model lifecycle event.
        // Revoke every AppState task before asking the recognizer to unload so a
        // cancellation-deaf continuation cannot publish Ready or queue a retry
        // after the files have gone away. The process-backed recognizer also
        // serializes unload against its active request and fences queued calls.
        modelState = .deleting
        isEngineReady = false
        engineLoadFailure = nil
        engineWarmupTaskRevision &+= 1
        engineWarmupTask?.cancel()
        engineWarmupTask = nil
        engineWarmupRetryRevision &+= 1
        engineWarmupRetryTask?.cancel()
        engineWarmupRetryTask = nil
        // A revoked preparation has nobody left to put its indicator down. The
        // ladder lowers it when it finishes, but only for the revision it still
        // owns, and the revision bump above has just taken that revision away —
        // so a ladder cancelled mid-wait woke up belonging to nobody and left
        // the app saying it was preparing a model that no longer exists. It
        // said so for the rest of the run, and while it did, the standing rule
        // was disabled: `prepareEngineIfIdleAndCold` will not start a
        // preparation while the app believes one is already running. Deletion
        // is where the revoking happens, so deletion is where it is undone.
        isPreparingEngine = false
        endPreparationCountdown()
        installCancelRequested = true
        diarizationModelState = .deleting
        Task { [equivalentCurrentStore, previousStore, diarizationStore] in
            await store.cancelInstall()
            await diarizationStore?.cancelInstall()
            await transcriber?.unload()
            await speakerDiarizer.unload()
            await store.delete()
            await equivalentCurrentStore?.delete()
            await previousStore?.delete()
            await diarizationStore?.delete()
            await refreshModelState()
        }
    }

    private enum EngineWarmupOutcome: Sendable {
        case ready
        case skipped
        case retryable(String)
        case repairRequired(String)
    }

    /// Does one attempt's outcome leave the app still owing a ready engine?
    ///
    /// Two places read an outcome — the first attempt and the retry ladder —
    /// and this is the only sentence either of them is allowed to read it by.
    /// They used to answer it separately, and they answered `.skipped`
    /// differently: 0.8.2 taught the first attempt that "nothing happened" is
    /// one moment's answer, and left the ladder treating it as the world's. A
    /// single cancelled load inside the ladder therefore ended preparation for
    /// good, on the one engine nothing else can rescue — an engine that has
    /// never been ready is not woken by a key press, has no residency comeback
    /// to wait for, and is reloaded only when readiness changes, which it does
    /// not, because the model has been ready the whole time. That is ⌘Q as the
    /// only way out, which is the defect this branch exists to remove.
    ///
    /// With one sentence there is no second opinion left to drift.
    private func preparationContinues(after outcome: EngineWarmupOutcome) -> Bool {
        switch outcome {
        case .ready:
            // The engine is loaded. Nothing is owed.
            return false
        case .repairRequired:
            // The files are the problem, and only the person can answer for
            // them. The card says so and offers the button.
            return false
        case .retryable:
            // A dead pipe, a worker watchdog, a Mac momentarily busy with the
            // model it just wrote. The files are fine; wait longer and retry.
            return true
        case .skipped:
            // Nothing happened: a cancelled request, a fenced generation, a
            // guard that was briefly false. Whether that is the end depends on
            // one thing only — whether the app still wants a ready engine.
            return wantsEngineReady
        }
    }

    /// Prepare one fully warm generation. Calls from launch, wake, pressure
    /// recovery and a key-down are coalesced here so only the owner updates the
    /// UI and decides whether a failure means "retry worker" or "repair files".
    @discardableResult
    private func warmUpEngine(
        allowAutomaticRetry: Bool = true
    ) async -> EngineWarmupOutcome {
        if let engineWarmupTask {
            return await engineWarmupTask.value
        }

        engineWarmupTaskRevision &+= 1
        let revision = engineWarmupTaskRevision
        if transcriber != nil, modelState.isReady {
            isEngineReady = false
            isPreparingEngine = true
            if engineWarmupRetryTask == nil, preparationTimer == nil {
                beginPreparationCountdown(phase: .loadingRecognizer)
            }
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return EngineWarmupOutcome.skipped }
            return await self.performEngineWarmup()
        }
        engineWarmupTask = task
        let outcome = await task.value
        if engineWarmupTaskRevision == revision {
            engineWarmupTask = nil
            if engineWarmupRetryTask == nil, !preparationContinues(after: outcome) {
                isPreparingEngine = false
                endPreparationCountdown()
            }
        }

        if allowAutomaticRetry, preparationContinues(after: outcome) {
            if case let .retryable(detail) = outcome {
                scheduleEngineWarmupRetry(after: detail)
            } else {
                scheduleEngineWarmupRetry(after: "preparation did not start")
            }
        }
        return outcome
    }

    private func performEngineWarmup() async -> EngineWarmupOutcome {
        // One source of truth. `modelState` is computed from the stores, so
        // asking a store again only introduces a second opinion that can
        // disagree for an instant — and that instant used to be terminal: the
        // disagreement returned "nothing to do", which schedules no retry, so
        // a fresh install could sit on a promise nobody was keeping. If the
        // files really are not usable, `prepare` says so and that failure is
        // retried like any other.
        guard let transcriber else { return .skipped }
        guard modelState.isReady else { return .skipped }
        isEngineReady = false
        isPreparingEngine = true
        diagnostics.record(.enginePreparing)
        // The retry loop owns one continuous countdown across its waits; a
        // lone attempt owns its own. Whoever owns it also ends it, so the
        // indicator never blinks between two attempts of the same preparation.
        if engineWarmupRetryTask == nil, preparationTimer == nil {
            beginPreparationCountdown(phase: .loadingRecognizer)
        }
        defer {
            if engineWarmupRetryTask == nil {
                isPreparingEngine = false
                endPreparationCountdown()
            }
        }

        do {
            let clock = ContinuousClock()
            let preparationStart = clock.now
            guard let activeModel else { return .skipped }
            let folder = activeModel.current
            do {
                try await transcriber.prepare(modelDirectory: folder)
            } catch {
                guard standardModelReplaces(folder, after: error) else { throw error }
                diagnostics.record(.engineFailed, errorCode: (error as NSError).code)
                return .retryable(error.localizedDescription)
            }
            try Task.checkCancellation()
            engineLog.info(
                "engine prepared in \(preparationStart.duration(to: clock.now).appSeconds, format: .fixed(precision: 2))s"
            )
            try Task.checkCancellation()
            setPreparationPhase(.warmingUp)
            let inferenceStart = clock.now
            try await transcriber.warmUpInference()
            try Task.checkCancellation()
            engineLog.info(
                "engine inference warmed in \(inferenceStart.duration(to: clock.now).appSeconds, format: .fixed(precision: 2))s"
            )
            isEngineReady = true
            engineLoadFailure = nil
            engineWarmupRetryRevision &+= 1
            engineWarmupRetryTask?.cancel()
            engineWarmupRetryTask = nil
            rescheduleIdleUnload()
            removePreviousModelOnceReplaced()
            return .ready
        } catch is CancellationError {
            return .skipped
        } catch {
            diagnostics.record(.engineFailed, errorCode: (error as NSError).code)
            if let reason = verifiedModelRejection(from: error) {
                let detail =
                    L10n.tr("the files passed verification, but Core ML couldn't load the model: %@", String(describing: reason))
                if let hebrewEngineDirectory, activeModel?.current == hebrewEngineDirectory {
                    // The addition failed, not the app: the Hebrew card says
                    // so, and the main model takes the next take.
                    hebrewLoadFailure = detail
                    await refreshModelState()
                    return .retryable(detail)
                }
                // Both stores said the files are there — the guard at the top of
                // this function is that very statement, and it is what makes
                // this a rejection rather than a missing model. The repair
                // redownloads them anyway, so the volume has to be republished
                // right here: without it the only control on the setup screen
                // read "Redownload Model · 0 MB".
                let filesOnDisk = modelState
                engineLoadFailure = detail
                modelState = .repairRequired(detail)
                publishRemainingDownload(main: filesOnDisk, speaker: diarizationModelState)
                engineWarmupRetryRevision &+= 1
                engineWarmupRetryTask?.cancel()
                engineWarmupRetryTask = nil
                notify(
                    DictationNotice(
                        kind: .failure,
                        topic: .standsInRamble,
                        message: L10n.tr(
                            "The speech model didn’t start. Download it again: %@ MB.",
                            String(describing: remainingDownloadMegabytes)
                        ),
                        reason: .modelLoad
                    )
                )
                return .repairRequired(detail)
            }

            // A dead pipe, worker watchdog, cancellation, launch failure or
            // protocol fence says nothing about the verified files on disk.
            // Keep them and recover the process generation in the background.
            let detail = error.localizedDescription
            engineLoadFailure = nil
            engineLog.error(
                "engine warm-up failed without model rejection: \(detail, privacy: .public)"
            )
            return .retryable(detail)
        }
    }

    private func verifiedModelRejection(from error: any Error) -> String? {
        guard let engineError = error as? ASREngineError else { return nil }
        guard case let .modelsUnavailable(reason) = engineError else { return nil }
        return reason
    }

    /// Keep preparing until it works. There is nothing else to do.
    ///
    /// The files are verified; only the worker generation failed, and the
    /// commonest reason is a Mac momentarily busy with the model it just
    /// wrote. A budget of attempts turned that into a permanent "give up"
    /// state with a button, on the very first run — the app now simply waits
    /// longer between attempts and stays honestly "preparing" throughout, so
    /// the interface never has to ask a person to retry work it can do itself.
    /// One task at a time, fenced by revision, cancelled by unload and delete.
    private func scheduleEngineWarmupRetry(after initialDetail: String) {
        guard engineWarmupRetryTask == nil, modelState.isReady else { return }

        engineWarmupRetryRevision &+= 1
        let revision = engineWarmupRetryRevision
        engineLog.info(
            "engine rewarm scheduled: \(initialDetail, privacy: .public)"
        )
        // The countdown keeps running across the waits: the person sees one
        // continuous "preparing", which is exactly what is happening.
        isPreparingEngine = true
        beginPreparationCountdown(phase: .loadingRecognizer)
        engineWarmupRetryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var failures = 0
            while true {
                // Re-assert after each attempt: the attempt's own bookkeeping
                // runs while this loop is still going to try again.
                self.isPreparingEngine = true
                do {
                    try await Task.sleep(
                        for: self.engineWarmupRetryDelay(afterFailures: failures)
                    )
                } catch {
                    self.finishRetryPresentation(revision: revision)
                    return
                }
                guard self.engineWarmupRetryRevision == revision,
                      self.modelState.isReady
                else {
                    self.finishRetryPresentation(revision: revision)
                    return
                }

                let outcome = await self.warmUpEngine(allowAutomaticRetry: false)
                guard self.preparationContinues(after: outcome) else {
                    self.finishRetryPresentation(revision: revision)
                    return
                }
                failures += 1
            }
        }
    }

    private func engineWarmupRetryDelay(afterFailures failures: Int) -> Duration {
        engineWarmupRetryDelayOverride
            ?? EngineWarmupBackoff.delay(afterFailures: failures)
    }

    /// Hand the preparation indicator back once the loop is done owning it.
    ///
    /// A revoked ladder arrives here with a stale revision by definition — that
    /// is what revoking means — so refusing it outright left the indicator lit
    /// with nobody behind it. Deleting the model mid-wait did exactly that: the
    /// app went on narrating a preparation of files that no longer existed, and
    /// because `prepareEngineIfIdleAndCold` stands down while a preparation
    /// looks live, the next installed model could never start one.
    ///
    /// Only a live successor may keep the indicator, and a successor is exactly
    /// what `engineWarmupRetryTask` being non-nil means: every revocation site
    /// clears it, so a stale revision with nothing in that slot is a ladder that
    /// left without an heir.
    private func finishRetryPresentation(revision: Int) {
        guard engineWarmupRetryRevision == revision || engineWarmupRetryTask == nil
        else { return }
        engineWarmupRetryTask = nil
        isPreparingEngine = false
        endPreparationCountdown()
    }

    // MARK: - Duration limit

    // MARK: - Recording feedback

    /// A queued peak belongs to the interval in which it was recorded.
    private func resetSilenceTimer() {
        levelGate.clear()
        silence.reset()
    }

    /// Peak level from the microphone — feeds the waveform in the panel.
    ///
    /// There is deliberately no "no sound detected" watcher here: pausing to
    /// think before a phrase is normal speech, not an error, and a hint built
    /// on a two-second timer fired on every such pause. A dead input is still
    /// honestly visible — by the flat waveform during recording and by the
    /// final "Nothing was recognized" at the end.
    func registerInputLevel(_ peak: Float, at now: ContinuousClock.Instant = .now) {
        (overlay as? RecordingFeedbackPresenting)?.updateInputLevel(peak)

        // The microphone may already hear the next take while the last one is being written.
        guard stopsOnSilence, isHandsFreeActive, microphoneHears, !isRamblePaused else {
            silence.reset()
            return
        }
        if silence.observe(peak: peak, at: now, wait: handsFreeEnd) {
            silence.reset()
            stopCurrentRecording()
        }
    }

    /// Registration error visible: silently leave a person without autostart -
    /// means returning the problem “the key is silent after a reboot.”
    private func applyLaunchAtLogin() {
        do {
            if launchAtLogin {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            let actual = SMAppService.mainApp.status == .enabled
            if launchAtLogin != actual {
                isReconcilingLaunchAtLogin = true
                launchAtLogin = actual
                isReconcilingLaunchAtLogin = false
            }
            notify(
                DictationNotice(
                    kind: .warning,
                    topic: .setting,
                    message: L10n.tr("Couldn’t change “Start at login”: %@", String(describing: error.localizedDescription))
                )
            )
        }
    }

    // MARK: - Engine preparation countdown

    private func beginPreparationCountdown(phase: EnginePreparationState.Phase) {
        preparationTimer?.invalidate()
        preparationStartedAt = Date()
        enginePreparation = .make(phase: phase, elapsed: 0)
        preparationTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tickPreparation() }
        }
    }

    private func setPreparationPhase(_ phase: EnginePreparationState.Phase) {
        guard preparationTimer != nil else { return }
        enginePreparation = .make(phase: phase, elapsed: elapsedPreparation())
    }

    private func tickPreparation() {
        guard preparationTimer != nil else { return }
        enginePreparation = .make(phase: enginePreparation.phase, elapsed: elapsedPreparation())
    }

    private func elapsedPreparation() -> TimeInterval {
        guard let preparationStartedAt else { return 0 }
        return Date().timeIntervalSince(preparationStartedAt)
    }

    private func endPreparationCountdown() {
        preparationTimer?.invalidate()
        preparationTimer = nil
        preparationStartedAt = nil
        enginePreparation = .make(phase: isEngineReady ? .ready : .idle, elapsed: 0)
    }

    // MARK: - Conveyor

    /// One pipeline for both paths: live dictation and replay after failure.
    ///
    /// There were two paths, and they were already diverging - the replay was losing `output.command`.
    /// Generic assembly makes "both paths are the same" a property of the code, not something that
    /// must be remembered when ruling one of two places.
    ///
    /// `category` is the kind of app the words are going to. Prose apps get
    /// paragraph breaks. Only terminals and apps enabled for “Send it” may
    /// submit. Unknown apps get verbatim text. Meetings have no app:
    /// verbatim, and nothing is ever pressed. A take recognized again from
    /// History uses the kind its take went to.
    func makePipeline(
        for target: TargetApplication?,
        spokenCorrections: Bool = true
    ) -> any TextProcessing {
        let category = PromptModePolicy.category(for: target)
        // Chats, mail and notes are written the way people write there. Code
        // and unknown apps get the words with no style of their own. Whoever
        // had chosen "Literal" keeps the words as they were said.
        let isLiteral = RetiredStyles.isLiteral(target, in: defaults)
        let style = target == nil ? nil : ToneProfile.defaultProfile(for: category)
        let toneProfile = isLiteral ? .literal : style == .codeTerminal ? nil : style
        let contextCategory = PromptModePolicy.contextCategory(for: target)
        return makePipeline(
            for: category,
            target: target,
            mode: isLiteral ? .verbatim : ToneProfilePolicy().profile(for: target).promptMode,
            contextCategory: contextCategory,
            spokenCorrections: spokenCorrections,
            toneProfile: toneProfile
        )
    }

    private func makePipeline(
        for category: ApplicationCategory = .unknown,
        target: TargetApplication? = nil,
        mode: PromptMode? = nil,
        contextCategory: ContextAppCategory? = nil,
        spokenCorrections: Bool = true,
        toneProfile: ToneProfile? = nil
    ) -> any TextProcessing {
        let resolvedContextCategory: ContextAppCategory
        if let contextCategory {
            resolvedContextCategory = contextCategory
        } else {
            switch category {
            case .codeEditor: resolvedContextCategory = .codeEditor
            case .terminal: resolvedContextCategory = .terminal
            default: resolvedContextCategory = .general
            }
        }
        // Safe built-in technical vocabulary is part of recognition, not a
        // hidden setup chore. Personal entries win when they use the same
        // heard spelling.
        //
        // Run by the shared core, so an improvement to these rules reaches
        // every platform rather than this one. `DictationCore.TextPipeline`
        // remains the specification the conformance fixtures record, and
        // `SharedCorePipelineTests` compares the two on every case in that
        // corpus.
        let corePipeline = TrailingSpacePipeline(
            wrapped: SharedCorePipeline(
                replacements: StarterDictionary.missing(from: replacements) + replacements,
                snippets: snippets,
                // The core checks the spoken ending before replacements and cleanup.
                // Rechecking the finished text can revive a withdrawn “Send it.”
                allowPressReturnCommand: target == nil
                    ? category == .terminal && sendItPolicy.allowAllTerminals
                    : sendItPolicy.isEnabled(for: target),
                spokenCorrections: spokenCorrections,
                mode: mode ?? category.defaultMode,
                context: DictationContext(
                    fieldTerms: activeFieldContextTerms,
                    appCategory: resolvedContextCategory,
                    useBuiltInPack: true,
                    leavesYoOut: writingHabits.leavesYoOut,
                    // A meeting holds other people's words to each other.
                    writesYouLarge: spokenCorrections && writingHabits.writesYouLarge,
                    ownNames: ownNames
                ),
                toneProfile: toneProfile
            ),
            appendsSpace: appendsTrailingSpace
        )
        return RoadmapTextPostProcessor(
            wrapped: corePipeline,
            category: category,
            toneProfile: toneProfile,
            repoSnapshot: activeRepoContext,
            formatShellIdioms: !RetiredSwitch.formatSpokenShellIdioms.isOff(in: defaults)
        )
    }

    // MARK: - Dictionary

    /// Is it possible to change the dictionary now?
    ///
    /// It is impossible in exactly one case: the previous dictionary was not read. Then any
    /// the recording would have erased it entirely - and the person would have lost everything accumulated.
    public var isDictionaryEditable: Bool { dictionaryProblem == nil }

    /// Learn edits to pasted text noticed in the target application.
    /// Word-by-word diff with conservative filter: only terms are learned
    /// (change of writing, brand register), speech edits do not work.
    @discardableResult
    public func learn(original: String, edited: String) -> Int {
        writingHabits.learn(original: original, edited: edited)
        let proposals = CorrectionLearning.propose(
            original: original,
            edited: edited,
            existing: replacements,
            // Spans of the last dictation: editing inside the path or backticks is
            // code editing, and it will not become a silent rule for future dictations.
            protecting: lastDictation?.provenance.spans ?? []
        )
        for proposal in proposals {
            addReplacement(spoken: proposal.spoken, written: proposal.written, inflects: proposal.inflects)
        }
        return proposals.count
    }

    public func addReplacement(spoken: String, written: String, inflects: Bool = true) {
        let spoken = spoken.trimmingCharacters(in: .whitespaces)
        let written = written.trimmingCharacters(in: .whitespaces)
        guard !spoken.isEmpty, !written.isEmpty else { return }
        updateReplacements(replacements + [DictionaryReplacement(spoken: spoken, written: written, inflects: inflects)])
    }

    /// Adds a taught word (`heardAs` empty → `spoken == written` for acoustic boost)
    /// or a spoken-variant replacement, merging cleanly so duplicates don't pile up.
    public func addDictionaryWord(written: String, heardAs: String = "") {
        let cleanWritten = written.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanWritten.isEmpty else { return }
        let cleanSpoken = heardAs.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedSpoken = cleanSpoken.isEmpty ? cleanWritten : cleanSpoken
        let merged = DictionaryTransfer.merge(
            existing: replacements,
            imported: [DictionaryReplacement(spoken: resolvedSpoken, written: cleanWritten)]
        )
        guard merged.added + merged.updated > 0 else { return }
        updateReplacements(merged.replacements)
    }

    public func removeReplacements(ids: Set<DictionaryReplacement.ID>) {
        guard !ids.isEmpty else { return }
        let updated = replacements.filter { !ids.contains($0.id) }
        guard updated.count != replacements.count else { return }
        updateReplacements(updated)
    }

    /// The dictionary and voice snippets as a portable file — personal terms
    /// and triggers move cleanly between Macs and iPhones.
    public func exportedDictionary() throws -> Data {
        try DictionaryTransfer.export(replacements, snippets: snippets)
    }

    public var areSnippetsEditable: Bool { snippetsProblem == nil }

    public func addSnippet(trigger: String, expansion: String) {
        let cleanTrigger = trigger.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTrigger.isEmpty, !expansion.isEmpty else { return }
        let merged = DictionaryTransfer.mergeSnippets(
            existing: snippets,
            imported: [VoiceSnippet(trigger: cleanTrigger, expansion: expansion)]
        )
        updateSnippets(merged.snippets)
    }

    public func removeSnippets(at offsets: IndexSet) {
        var updated = snippets
        updated.remove(atOffsets: offsets)
        updateSnippets(updated)
    }

    func updateSnippets(_ updated: [VoiceSnippet]) {
        guard let problem = snippetsProblem else {
            do {
                try snippetsStore.save(updated)
            } catch {
                notify(
                    DictationNotice(
                        kind: .failure,
                        topic: .dictionary,
                        message: L10n.tr("Your dictionary phrases weren’t saved: %@", String(describing: error.localizedDescription)),
                        reason: .dictionary
                    )
                )
                return
            }
            snippets = updated
            devices?.touched()
            return
        }
        notify(DictationNotice(kind: .warning, topic: .dictionary, message: problem.message))
    }

    /// Merge a dictionary file (replacements and optional voice snippets).
    ///
    /// Imports never destroy: existing entries are edited in place when the
    /// file knows the same phrase, everything else is appended. The outcome is
    /// always named — including "nothing changed".
    public func importDictionary(from data: Data) {
        guard dictionaryProblem == nil else {
            notify(DictationNotice(kind: .warning, topic: .dictionary, message: dictionaryProblem?.message ?? ""))
            return
        }
        let bundle: DictionaryTransfer.BundleContent
        do {
            bundle = try DictionaryTransfer.readBundle(data)
        } catch {
            notify(
                DictationNotice(
                    kind: .failure,
                    topic: .dictionary,
                    message: (error as? LocalizedError)?.errorDescription
                        ?? L10n.tr("The dictionary file couldn't be read."),
                    reason: .dictionary
                )
            )
            return
        }
        applyDictionaryBundle(bundle)
    }

    /// Reloads replacements and voice snippets from `UserDefaults` when an
    /// external local tool (`openramble dictionary`) modifies them.
    public func reloadDictionaryFromStore() {
        let loadedWords = replacementsStore.load()
        dictionaryProblem = loadedWords.problem
        if loadedWords.problem == nil, loadedWords.replacements != replacements {
            replacements = loadedWords.replacements
            devices?.touched()
        }
        let loadedSnippets = snippetsStore.load()
        snippetsProblem = loadedSnippets.problem
        if loadedSnippets.problem == nil, loadedSnippets.snippets != snippets {
            snippets = loadedSnippets.snippets
            devices?.touched()
        }
    }

    private func applyDictionaryBundle(_ bundle: DictionaryTransfer.BundleContent) {
        if !bundle.snippets.isEmpty, let problem = snippetsProblem {
            notify(DictationNotice(kind: .warning, topic: .dictionary, message: problem.message))
            return
        }
        let mergedWords = DictionaryTransfer.merge(existing: replacements, imported: bundle.replacements)
        let mergedSnippets = DictionaryTransfer.mergeSnippets(existing: snippets, imported: bundle.snippets)
        let totalAdded = mergedWords.added + mergedSnippets.added
        let totalUpdated = mergedWords.updated + mergedSnippets.updated
        guard totalAdded > 0 || totalUpdated > 0 else {
            notify(
                DictationNotice(
                    kind: .info,
                    topic: .dictionary,
                    message: L10n.tr("Nothing to import. Every phrase in the file is already in the dictionary.")
                )
            )
            return
        }
        if mergedWords.added > 0 || mergedWords.updated > 0 {
            updateReplacements(mergedWords.replacements)
            guard replacements == mergedWords.replacements else { return }
        }
        if mergedSnippets.added > 0 || mergedSnippets.updated > 0 {
            updateSnippets(mergedSnippets.snippets)
            guard snippets == mergedSnippets.snippets else { return }
        }
        notify(
            DictationNotice(
                kind: .info,
                topic: .dictionary,
                message: importSummary(added: totalAdded, updated: totalUpdated)
            )
        )
    }

    /// The file dialogs live in the view; their failures surface through the
    /// same channel as every other notice.
    public func reportDictionaryFileProblem(_ message: String) {
        notify(DictationNotice(kind: .failure, topic: .dictionary, message: message, reason: .dictionary))
    }

    private func importSummary(added: Int, updated: Int) -> String {
        let phrases = { (count: Int) in count == 1 ? L10n.tr("1 phrase") : L10n.tr("%@ phrases", String(describing: count)) }
        switch (added > 0, updated > 0) {
        case (true, true):
            return L10n.tr("Imported %@, updated %@.", String(describing: phrases(added)), String(describing: phrases(updated)))
        case (true, false):
            return L10n.tr("Imported %@.", String(describing: phrases(added)))
        case (false, true):
            return L10n.tr("Updated %@ from the file.", String(describing: phrases(updated)))
        case (false, false):
            return L10n.tr("Nothing to import.")
        }
    }

    public func removeReplacements(at offsets: IndexSet) {
        var updated = replacements
        updated.remove(atOffsets: offsets)
        updateReplacements(updated)
    }

    /// The words and snippets that all of the person's devices know now take the
    /// place of those here. A dictionary that could not be read stays as it is.
    public func write(words: [DictionaryReplacement], snippets shared: [VoiceSnippet]?) throws {
        struct Locked: Error {}
        guard dictionaryProblem == nil, shared == nil || snippetsProblem == nil else { throw Locked() }
        try replacementsStore.save(words)
        replacements = words
        guard let shared else { return }
        try snippetsStore.save(shared)
        snippets = shared
    }

    func updateReplacements(_ updated: [DictionaryReplacement]) {
        guard let problem = dictionaryProblem else {
            do {
                try replacementsStore.save(updated)
            } catch {
                // It’s not saved, which means it can’t be changed in memory: the list is on
                // the screen would differ from what is on the disk, and the person would find out about
                // this only after a restart.
                notify(
                    DictationNotice(
                        kind: .failure,
                        topic: .dictionary,
                        message: L10n.tr("The dictionary wasn't saved: %@", String(describing: error.localizedDescription)),
                        reason: .dictionary
                    )
                )
                return
            }
            replacements = updated
            devices?.touched()
            return
        }

        notify(DictationNotice(kind: .warning, topic: .dictionary, message: problem.message))
    }
}

/// The game owns a separate speaker model for the lifetime of its pages.
protocol GameVoiceModel: Sendable {
    func speakerConditioning(
        samples: [Float], profile: VoiceLockProfile, modelDirectory: URL
    ) async -> SpeakerConditioning?
    func unload() async
}

extension CoreMLSpeakerDiarizer: GameVoiceModel {}

/// Bridges `GameRunner`'s recognition needs onto `AppState`'s shared engine
/// and text pipeline without touching History, statistics, or logs.
private final class AppGameRecognizer: GameRecognizing, @unchecked Sendable {
    private weak var state: AppState?

    @MainActor
    init(state: AppState) {
        self.state = state
    }

    func recognize(samples: [Float], withVoice: Bool, deviceUID: String?) async -> String? {
        guard let state = await MainActor.run(body: { self.state }) else { return nil }
        return await state.recognizeGamePage(samples: samples, withVoice: withVoice, deviceUID: deviceUID)
    }

    @MainActor
    func cleaner() -> @Sendable (String) -> String {
        let pipeline = state?.gamePipeline()
        return { raw in pipeline?.run(raw).output.text ?? raw }
    }
}

/// Thread-safe PCM accumulator for active Voice Lock teaching capture.
final class VoiceLockTeachingRing: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [Float] = []
    private var currentLevel: Float = 0
    private var strongestNewRMS: Float = 0
    private var hasNewBlock = false
    private var lastBlockAt: Date?

    func append(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        var sumSq: Float = 0
        for s in samples { sumSq += s * s }
        let rms = sqrt(sumSq / Float(samples.count))
        let scaled = min(1, max(0, rms * 5.2))
        lock.withLock {
            pending.append(contentsOf: samples)
            currentLevel = scaled
            hasNewBlock = true
            if rms.isFinite { strongestNewRMS = max(strongestNewRMS, rms) }
        }
    }

    /// The pace bar shows the last block. A lesson may be quieter than the bar.
    /// Only clear on a pause if no fresh block reached this lesson's own input
    /// floor. The enrollment gate still judges the whole piece and its identity.
    /// `gone`: not even silence comes, so the microphone was unplugged. One that
    /// works sends blocks in a quiet room too.
    func poll(at now: Date, lastActivity: inout Date, minimumDBFS: Double)
        -> (level: Float, active: Bool, silent: Bool, gone: Bool) {
        let floor = Float(pow(10.0, minimumDBFS / 20))
        return lock.withLock {
            let active = strongestNewRMS >= floor
            strongestNewRMS = 0
            if active { lastActivity = now }
            let lastBlock = hasNewBlock ? now : lastBlockAt ?? now
            lastBlockAt = lastBlock
            hasNewBlock = false
            let silent = now.timeIntervalSince(lastActivity) >= 6
            if silent {
                pending.removeAll(keepingCapacity: true)
                currentLevel = 0
            }
            return (currentLevel, active, silent, now.timeIntervalSince(lastBlock) >= 6)
        }
    }

    func takeIfAtLeast(_ count: Int) -> [Float]? {
        lock.withLock {
            guard pending.count >= count else { return nil }
            let out = pending
            pending.removeAll(keepingCapacity: true)
            return out
        }
    }

    /// Sound that was taken and is still needed, before what came meanwhile.
    func putBack(_ samples: [Float]) {
        lock.withLock { pending.insert(contentsOf: samples, at: 0) }
    }
}
