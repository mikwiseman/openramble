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
    public var clipboardRestoreReporter: ClipboardRestoreReporter?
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
        clipboardRestoreReporter: ClipboardRestoreReporter? = nil,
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
        activeInputDeviceUID: @escaping @Sendable (AudioDeviceID?) -> String? = AudioInputDevices.recordingUID(of:)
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
        self.playSystemAudioProbe = playSystemAudioProbe
    }

    /// Real edges are what a working application is built from.
    public static func system() -> AppEnvironment {
        let transcriber = LocalTranscriber()
        let restoreReporter = ClipboardRestoreReporter()
        let visit = WritingVisit()
        let activeApplication = ActiveApplicationSnapshot(visit: visit)
        let sharedMicrophoneFeed = SharedMicrophoneFeed()
        return AppEnvironment(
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
            spacebarPauseInterceptor: SystemSpacebarPauseInterceptor(),
            protectedInputDevice: AudioInputDevices.protectedInputDeviceID(policy:),
            inserter: TextInserter(restoreReporter: restoreReporter, visit: visit),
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
                    sharedMicrophoneFeed: sharedMicrophoneFeed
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
            switch dictationState {
            case .idle:
                diagnostics.record(.dictationIdle)
                evaluateVoiceUpgradeOffer()
            case .preparing:
                diagnostics.record(.dictationPreparing)
            case .listening:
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

    /// The next microphone can hear the room while the previous take is written.
    private var microphoneHears = false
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
    public private(set) var isPreparingEngine = false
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
            let arbiter = engineArbiter
            let ready = isEngineReady
            let queue = transcriptionQueue
            Task {
                await arbiter.setEngineReady(ready)
                if ready, let queue, await queue.isPaused {
                    await queue.resume()
                    await MainActor.run { [weak self] in self?.isTranscriptionPaused = false }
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
            Task { await refreshModelState() }
        }
    }
    /// The recognizers that read a dictation once more, one for a language.
    let secondEars = SecondEars()
    /// Whether there is a Hebrew model to offer at all.
    public var isHebrewModelAvailable: Bool { hebrewStore != nil }
    /// What the Hebrew model's button downloads.
    public private(set) var hebrewModelMegabytes = 0
    /// Optional 14 MB CoreML speaker diarization bundle state.
    public private(set) var diarizationModelState: ModelState = .notInstalled
    public var isDiarizationModelAvailable: Bool { diarizationStore != nil }
    public private(set) var diarizationModelMegabytes = 0
    public private(set) var currentModelID = (try? ModelManifest.bundled().modelID) ?? "openramble-voice-v5-gguf"
    public private(set) var activeModelName = ""
    public private(set) var availableUpgradeName = (try? ModelManifest.bundled().displayName) ?? "OpenRamble Voice v5"
    public private(set) var isVoiceUpgradeOfferPresented = false { didSet { ask(upgradeRequest) } }
    var requestedPlace: WindowRequest? { didSet { ask(requestedPlace) } }
    public private(set) var onboardingLaunchRequest: OnboardingLaunchRequest? { didSet { ask(welcomeRequest) } }
    /// Recording currently being diarized on-device, if any.
    public private(set) var diarizingRecordingID: UUID?
    /// Locally saved speaker Voiceprints (256-dim centroids, never synced).
    public private(set) var voiceprints: [Voiceprint] = []
    /// Locally auto-learned Voice Lock profiles keyed by microphone UID (~1 KB each,
    /// excluded from cloud backups, removable in one click).
    public internal(set) var voiceLockProfiles: [String: VoiceLockProfile] = [:]
    /// Most recently updated Voice Lock profile (kept for callers observing profile presence).
    public internal(set) var voiceLockProfile: VoiceLockProfile?
    /// Active Voice Lock teaching UI state (used by the page that teaches the voice).
    /// A test can put one here.
    public internal(set) var voiceLockTeachingState: VoiceLockTeachingState = .idle

    /// The sound of the lesson that was just read, while its page or the first
    /// run is open. It is in memory only.
    private var lessonSound: [Float]?
    /// What Ramble writes of it in a café. A test can put one here.
    var cafeVisit: CafeVisit?
    /// Learned just now from the dictations on this Mac, with nothing read
    /// aloud: the page says so. It ends with the page.
    private(set) var isVoiceFromDictations = false

    /// Active Voice Lock teaching feedback shown beneath the read-aloud line.
    public enum VoiceLockTeachingFeedback: Sendable, Equatable {
        case tooQuiet
        case tooNoisy
        case anotherVoice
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
            recoveredEntryID = recoveredText.flatMap(historyEntryID(holding:))
            // Words that are gone cannot wait: deleting the take's History
            // entry takes the block with it.
            if recoveredText == nil { waitingWords = nil }
        }
    }

    /// Words that could not land, waiting on the take block where the person
    /// is working. A tap of the dictation key pastes them, or copies them
    /// after a paste nobody read while typing is protected; Later keeps them in History; holding the
    /// key starts a new take. Nothing here sends anyone to the menu bar.
    private(set) var waitingWords: WaitingWords? {
        didSet {
            guard oldValue != waitingWords else { return }
            waitingPresenter?.setWaiting(waitingWords, key: hotkey)
            watchTypingProtection()
            if waitingWords?.isCopied != true {
                copiedDismissal?.cancel()
                copiedDismissal = nil
                isWaitingHovered = false
            }
        }
    }

    /// Words that could not land while the next take was said, kept until that
    /// one is over.
    private var unseenWaitingWords: WaitingWords?
    /// Everything was deleted while the words of this take were on their way.
    @ObservationIgnored private(set) var isRunningTakeDeleted = false

    /// Whether a take waits for the one before it to be written.
    private var isTakeWaiting: Bool { controller?.isTakeWaiting == true }

    private var waitingPresenter: (any WaitingWordsPresenting)? {
        overlay as? any WaitingWordsPresenting
    }
    /// The key is down over waiting words and has not yet said whether it is
    /// a tap or a hold.
    @ObservationIgnored private var waitingKeyHold: Task<Void, Never>?
    @ObservationIgnored private var typingProtectionWatch: Task<Void, Never>?
    @ObservationIgnored private var copiedDismissal: Task<Void, Never>?
    @ObservationIgnored private var isWaitingHovered = false
    /// The History entry holding the words behind Insert Last. Nil while the
    /// entry is not written yet, or could not be: then nothing deletes them.
    @ObservationIgnored private var recoveredEntryID: HistoryEntry.ID?
    /// Technical-failure audio retained under the documented age/count/size
    /// limits. The menu exposes the count and an exact Finder destination;
    /// crash recovery is never a hidden disk write.
    public private(set) var recoveredRecordingCount = 0
    /// The date of the newest of them, so that Home can tell a new one from
    /// those the person has put away.
    public private(set) var newestRecoveredRecording: Date?
    /// One re-run at a time: the engine takes one call, and a queue of them
    /// would be a queue nobody asked for.
    public private(set) var isRetranscribing = false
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
    }
    public private(set) var lastDictation: LastDictation?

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
            switch meetingState {
            case .idle: diagnostics.record(.recordingIdle)
            case .starting:
                pendingGamePress = nil
                gameRunner?.interrupt()
                diagnostics.record(.recordingStarting)
            case .recording:
                gameRunner?.interrupt()
                diagnostics.record(.recordingActive)
            case .paused: diagnostics.record(.recordingPaused)
            case .stopping: diagnostics.record(.recordingStopping)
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
    public static let screenRecordingOptionsKey = "screenRecordingOptions"
    public var screenRecordingOptions: ScreenRecordingOptions {
        didSet {
            guard oldValue != screenRecordingOptions,
                  let data = try? JSONEncoder().encode(screenRecordingOptions)
            else { return }
            defaults.set(data, forKey: Self.screenRecordingOptionsKey)
            if oldValue.cameraEnabled != screenRecordingOptions.cameraEnabled {
                diagnostics.record(screenRecordingOptions.cameraEnabled ? .cameraEnabled : .cameraDisabled)
            }
        }
    }
    public private(set) var isScreenRecordingSetupPresented = false {
        didSet {
            ask(screenRequest)
            guard oldValue != isScreenRecordingSetupPresented else { return }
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
    @ObservationIgnored private var screenRecordingCapture: (any ScreenRecordingCapturing)?
    @ObservationIgnored private var screenRecordingDirectory: URL?
    @ObservationIgnored private var screenRecordingHUD: ScreenRecordingHUD?
    @ObservationIgnored private var liveDurationTimer: Timer?
    @ObservationIgnored private var hasPiecesNobodyCompared = false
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
    /// A recording cut short after nobody answered: segments past the cut
    /// are silence that is no longer on disk.
    @ObservationIgnored private var recordingCut: (id: UUID, frames: Int)?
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
    public private(set) var liveTranscript: [MeetingUtterance] = []
    /// How far an m4a export has got, or nothing when none is running.
    /// One at a time: the encoder is the slow part and two would race.
    public private(set) var audioExportProgress: Double?
    private let audioExportCancelled = UncheckedBox<Bool>(false)
    /// Seconds of speech waiting for the engine. Measured from what was
    /// submitted and what came back, never modelled.
    public private(set) var transcriptBacklogSeconds: TimeInterval = 0
    /// The queue stopped itself after repeated failures. The audio is safe.
    public private(set) var isTranscriptionPaused = false
    /// Transcripts read from disk for the detail pane, by recording.
    public private(set) var loadedTranscripts: [UUID: [MeetingUtterance]] = [:]
    /// Which recording `liveTranscript` belongs to.
    public private(set) var transcribingRecordingID: UUID? {
        didSet {
            // Only now, and not with every sentence: whoever shows another
            // recording would look at all of them again each time.
            if let oldValue, transcribingRecordingID == nil { loadedTranscripts[oldValue] = liveTranscript }
            if transcribingRecordingID == nil { applyPendingModelSwitch() }
        }
    }
    /// Dictation always wins the engine; meeting decodes wait their turn.
    private let engineArbiter = EngineArbiter()
    private let dictationPriority: Result<DictationPriority, any Error>
    @ObservationIgnored private var transcriptionQueue: MeetingTranscriptionQueue?
    @ObservationIgnored private var utteranceAssembler = MeetingUtteranceAssembler()
    @ObservationIgnored private var closedUtterances: [MeetingUtterance] = []
    @ObservationIgnored private var transcriptWriteFailureReported = false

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
            if let kept = lastDictation?.historyEntryID, !history.contains(where: { $0.id == kept }) {
                lastDictation = nil
            }
            if let kept = recoveredEntryID, !history.contains(where: { $0.id == kept }) {
                recoveredText = nil
            }
            earlierTakes.removeAll { take in !history.contains { $0.id == take.historyEntryID } }
            takeOutOfSpotlight(whatLeft: oldValue)
            findOwnNames()
        }
    }

    /// Names the person says, spelled as Ramble already wrote them. Worked out
    /// from `history` alone and never saved.
    @ObservationIgnored private(set) var ownNames: [String] = []
    @ObservationIgnored private var ownNamesSearch: Task<Void, Never>?

    private func findOwnNames() {
        let takes = history.map(\.text)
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
            applyHistoryRetention()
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
    public var stopsOnSilence: Bool {
        didSet {
            guard oldValue != stopsOnSilence else { return }
            defaults.set(stopsOnSilence, forKey: Keys.stopsOnSilence)
        }
    }

    /// Opt-in pause-only Voice Lock: learns the user's voice locally from 12 s
    /// of clean solo takes and ignores other voices speaking during pauses.
    /// Raw PCM always reaches ORE untouched; off by default.
    public var voiceLockEnabled: Bool {
        didSet {
            guard oldValue != voiceLockEnabled else { return }
            defaults.set(voiceLockEnabled, forKey: Keys.voiceLockEnabled)
            if voiceLockEnabled {
                warmVoiceLockModelIfNeeded()
            } else {
                gameRunner?.leave()
                invalidateVoiceLockEnrollment()
            }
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
    public var isRamblePaused = false
    public var pendingRecoveryDrafts: [CrashRecoveryDraft] = []

    /// The Mac's own sound goes down while the person dictates.
    public var quieterSound: Bool {
        didSet {
            guard oldValue != quieterSound else { return }
            defaults.set(quieterSound, forKey: RoadmapKeys.quieterSound)
            if !quieterSound {
                quieterSoundController.dictationEnded()
            } else if microphoneHears {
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
            Task { await secondEars.onChange() }
        }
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
    public var shapedRambles: [UUID: ShapedRamble] = [:]
    public var shapingEntryID: UUID?

    public var targetAppLockEnabled: Bool {
        didSet {
            guard oldValue != targetAppLockEnabled else { return }
            defaults.set(targetAppLockEnabled, forKey: RoadmapKeys.targetAppLockEnabled)
            if !targetAppLockEnabled { lockedOriginTarget = nil }
        }
    }
    public var lockedOriginTarget: TargetApplication?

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
    }
    public internal(set) var translations: [UUID: Translation] = [:]
    /// Why a dictation was not shaped or translated. It belongs to that one.
    public struct ShapeProblem: Equatable, Sendable {
        public let entryID: UUID
        public let message: String
    }
    public internal(set) var shapeProblem: ShapeProblem?

    public var rambleStats = RambleStatsSnapshot()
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
        if accessibilityGranted, !isListening {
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

    /// Shows rolling partial text inside the dictation block while speaking.
    /// While words are visible, the panel is excluded from screen captures.
    public var showsLivePreview: Bool {
        didSet {
            guard oldValue != showsLivePreview else { return }
            defaults.set(showsLivePreview, forKey: Keys.showsLivePreview)
            if !showsLivePreview {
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

    private func clearFieldContext() {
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
        static let editSelectionShortcut = "editSelectionShortcut"
        static let trailingSpace = "appendsTrailingSpace"
        static let inputDevice = "inputDeviceUID"
        static let presence = "presence"
        static let detailedLogging = "detailedLogging"
        static let stopsOnSilence = "stopsOnSilence"
        static let overlayPlacement = "overlayPlacement"
        static let overlaySize = "overlaySize"
        static let showsLivePreview = "showsLivePreview"
        static let coverHistoryText = "coverHistoryText"
        static let historyRetention = "historyRetention"
        static let detectCalls = "detectCalls"
        static let spotlightIndexingEnabled = "spotlightIndexingEnabled"
        static let voiceLockEnabled = "voiceLockEnabled"
        static let usesPersonalModel = "usesPersonalModel"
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
    private let hotkeyMonitor: any HotkeyMonitoring
    private let lastTakeShortcutMonitor: (any ShortcutMonitoring)?
    private let recordingShortcutMonitor: (any ShortcutMonitoring)?
    private let screenRecordingShortcutMonitor: (any ShortcutMonitoring)?
    private let editSelectionShortcutMonitor: (any ShortcutMonitoring)?
    let intelligence: any OnDeviceIntelligenceServicing
    private let inserter: any TextInserting
    let targetApplicationSnapshot: @Sendable () -> TargetApplication?
    private let clipboardRestoreReporter: ClipboardRestoreReporter?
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
    private let activeInputDeviceUID: @Sendable (AudioDeviceID?) -> String?
    private let transcribe: (@escaping @Sendable () -> URL) -> @Sendable (URL) async throws -> ASRResult
    private let recoveryInsertionDeadline: Duration
    private let engineWarmupRetryDelayOverride: Duration?
    private let recordingRecoveryCompatibilityGrace: TimeInterval
    private let recordingRecoveryMaintenanceRetryDelay: TimeInterval
    private let recordingRecoveryIdleScanInterval: TimeInterval
    private let permissionPollInterval: TimeInterval
    private let modelDownloader: any ModelDownloading
    private let requestMicrophoneAccess: () async -> Bool
    private let openMicrophoneSettingsPane: () -> Void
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
    @ObservationIgnored private var currentEngineDirectory: URL?
    @ObservationIgnored private var previousEngineDirectory: URL?
    private var hebrewStore: ModelStore?
    @ObservationIgnored private var hebrewEngineDirectory: URL?
    /// The Hebrew store is downloading or deleting: its own word is final
    /// until it finishes, and a look at the disk would contradict it.
    @ObservationIgnored private var isHebrewStoreBusy = false
    private var diarizationStore: ModelStore?
    @ObservationIgnored private var diarizationModelDirectory: URL?
    private var diarizationModelBytes: Int64 = 0
    @ObservationIgnored private var diarizationModelFileCount = 0
    @ObservationIgnored private var currentModelName = (try? ModelManifest.bundled().displayName) ?? "OpenRamble Voice v5"
    @ObservationIgnored private var previousModelName = ""
    @ObservationIgnored private var installCancelRequested = false
    @ObservationIgnored private var isDiarizationStoreBusy = false
    @ObservationIgnored private var voiceprintStore: VoiceprintStore?
    @ObservationIgnored var voiceLockStore: VoiceLockProfileStore?
    private let voiceLockGate = VoiceLockGate()
    @ObservationIgnored var voiceLockEnrollmentTask: Task<Void, Never>?
    @ObservationIgnored private var voiceLockTeachingTask: Task<Void, Never>?
    @ObservationIgnored private var voiceLockTeachingSource: MicrophoneAudioSource?
    @ObservationIgnored private var voiceLockResetGeneration: UInt64 = 0
    @ObservationIgnored private var voiceLockTakeGeneration: UInt64?
    /// The microphone the take is being recorded on, noted once sound arrives:
    /// it may be unplugged before the words are ready.
    @ObservationIgnored private var voiceLockTakeDeviceKey: String?
    private let speakerDiarizer = CoreMLSpeakerDiarizer()
    /// Turns sound into a voice in place of the speaker model. Only tests set it.
    @ObservationIgnored var voiceOfSound: (@Sendable ([Float]) async -> [Float]?)?
    /// The game runner, built lazily while a door may be shown.
    @ObservationIgnored private var gameRunner: GameRunner?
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
    /// The personal version the engine refused. A newer one lies in another
    /// folder and is tried again.
    @ObservationIgnored private var refusedPersonalModel: URL?
    let keyboardLanguages: @MainActor () -> KeyboardLanguages
    private let keyboardNotifications: NotificationCenter
    /// Which of the two folders recognition loads from; see `ModelLineup`.
    @ObservationIgnored private var activeModel: ActiveModelDirectory?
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
    @ObservationIgnored private(set) var isRecoveryOperationActive = false
    /// A press of the dictation key while a paste of the last take finishes
    /// its paste, and whether that key is up again. If the text landed, the
    /// person went on: the press starts its take once the paste is done.
    @ObservationIgnored private var pressDuringRecovery: (target: TargetApplication?, released: Bool)?
    /// A message that waits for the end of the session.
    @ObservationIgnored private var noticeAfterSession: DictationNotice?
    /// History could not keep the take now ending. Said inside the take's
    /// one notice, by `takeEndingNotice`.
    @ObservationIgnored private var takeNotKept = false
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
    private let editWatcher: EditLearningWatcher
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
    /// Learned from words they change by hand in Ramble's own window, and with
    /// `learnFromEdits` from what they change and type beside a dictation.
    @ObservationIgnored private(set) var writingHabits: WritingHabits {
        didSet {
            guard oldValue != writingHabits, let data = try? JSONEncoder().encode(writingHabits) else { return }
            defaults.set(data, forKey: Self.writingHabitsKey)
        }
    }

    nonisolated static let writingHabitsKey = "writingHabits"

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
        accessibilityGranted && microphoneGranted && modelState.isReady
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
    @ObservationIgnored private var audience = Audience() {
        didSet { if audience.isThere != oldValue.isThere { audienceChanged() } }
    }

    /// Warning about the selected key, if any.
    public var hotkeyWarning: String? {
        HotkeyAdvice.warning(
            for: hotkey,
            fnUsage: FnKeyUsage(rawValue: defaults.object(forKey: Keys.fnUsage) as? Int)
        )
    }

    public convenience init() {
        self.init(environment: .system())
    }

    public init(environment: AppEnvironment) {
        defaults = environment.defaults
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
        quieterSound = environment.defaults.object(forKey: RoadmapKeys.quieterSound) as? Bool
            ?? SettingsDefaults.quieterSound
        checksWordsTwice = environment.defaults.object(forKey: RoadmapKeys.checksWordsTwice) as? Bool
            ?? SettingsDefaults.checksWordsTwice
        let quieterSoundController = QuieterSoundController(
            driver: environment.soundVolumeDriver,
            note: try? environment.paths.volumeNote()
        )
        quieterSoundController.appLaunched()
        self.quieterSoundController = quieterSoundController
        targetAppLockEnabled = environment.defaults.object(forKey: RoadmapKeys.targetAppLockEnabled) as? Bool
            ?? SettingsDefaults.targetAppLockEnabled
        translateTargetLanguage = environment.defaults.string(forKey: RoadmapKeys.translateTargetLanguage)
            ?? SettingsDefaults.translateTargetLanguage
        if let sendItData = environment.defaults.data(forKey: RoadmapKeys.sendItPolicy),
           let decodedSendIt = try? JSONDecoder().decode(SendItTargetPolicy.self, from: sendItData) {
            sendItPolicy = decodedSendIt
        } else {
            sendItPolicy = SendItTargetPolicy()
        }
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
        announcer = environment.announcer
        openSystemAudioSettingsPane = environment.openSystemAudioSettings
        playSystemAudioProbe = environment.playSystemAudioProbe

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
        stopsOnSilence = environment.defaults.object(forKey: Keys.stopsOnSilence) as? Bool
            ?? SettingsDefaults.stopsOnSilence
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
        // Observers do not run in an initializer; the loaded dictionary still
        // has to reach the recognizers.
        publishVocabulary()
        publishLanguages()
        reconcileCallDetector()

        // We inform you after the build: before it there would have been nowhere to show the message.
        if let problem = loaded.problem {
            notify(DictationNotice(kind: .warning, message: problem.message))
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
        voiceLockEnrollmentTask?.cancel()
        recoveryCheckpointTask?.cancel()
        copiedDismissal?.cancel()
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
                        // The microphone itself went away or stopped delivering
                        // audio: what was recorded until then is sound, and is
                        // kept for Retry.
                        if error == .deviceDisconnected || error == .noAudioArriving {
                            self?.diagnostics.record(.audioConfigurationChanged)
                            self?.controller?.preserveActiveRecording(
                                session: session,
                                reason: Self.captureFailureMessage(error)
                            )
                            return
                        }
                        self?.diagnostics.record(.audioCaptureFailed, errorCode: (error as NSError).code)
                        self?.controller?.interrupt(
                            session: session,
                            reason: Self.captureFailureMessage(error)
                        )
                    }
                },
                { [weak self] samples in
                    // The peak is sufficient for the waveform; RMS would hide short
                    // consonant transients that make the live signal feel responsive.
                    let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
                    // At most one hop to the main actor in flight at a time.
                    //
                    // This fired per audio frame — about twenty times a second
                    // for the whole dictation — and each one is a hop the main
                    // actor has to service. The recognition path is main-actor
                    // bound too, so the meter was competing with the dictation
                    // it was drawn for. Under load that queue is where seconds
                    // went.
                    //
                    // Dropping intermediate frames costs nothing visible: the
                    // waveform draws 24 samples and a display refresh cannot
                    // show more than it is given. The newest peak always wins,
                    // so the meter still tracks the voice rather than lagging.
                    guard self?.levelGate.take() == true else { return }
                    Task { @MainActor in
                        self?.registerInputLevel(peak)
                        self?.levelGate.release()
                    }
                },
                { [weak self] session in
                    // Disk spill never gates the microphone. If it remained
                    // unavailable until the bounded PCM buffer became full,
                    // finish the complete retained take normally instead of
                    // dropping history or continuing into unrecoverable audio.
                    Task { @MainActor in
                        guard let self,
                              self.controller?.stopAtCaptureMemoryLimit(session: session) == true
                        else { return }
                        self.noticeAfterSession = DictationNotice(
                            kind: .warning,
                            message: L10n.tr("Recording stopped because audio couldn't be saved to disk. The audio held in memory was kept for transcription.")
                        )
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
            personalModelFolder = PersonalModelFolder(models: try paths.models(), standard: manifest)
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
            secondEars.open(SecondEarModel.all(), in: try paths.models(), downloader: modelDownloader)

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
            voiceLockProfiles = vlStore.loadAll()
            voiceLockProfile = vlStore.load()

            publishRemainingDownload(main: modelState, speaker: diarizationModelState)

            let historyStore = DictationHistoryStore(
                directory: try paths.support()
                    .appending(path: "History", directoryHint: .isDirectory)
            )
            self.historyStore = historyStore
            let found = historyStore.loadAtLaunch()
            history = found.entries
            applyHistoryRetention()
            if found.wasDamaged, historyRetention != .never {
                notify(DictationNotice(
                    kind: .warning,
                    message: L10n.mac("The file with your dictations was damaged. Ramble brought back what it could. Dictations without words can be recognized again.")
                ))
            }

            let crashStore = CrashRecoveryDraftStore(
                indexURL: try paths.support()
                    .appending(path: "crash-recovery-drafts.json", directoryHint: .notDirectory)
            )
            crashRecoveryDraftStore = crashStore
            reloadPendingRecoveryDrafts()

            let statsStore = RambleStatsStore(
                fileURL: try paths.support()
                    .appending(path: "ramble-stats.json", directoryHint: .notDirectory)
            )
            rambleStatsStore = statsStore
            rambleStats = statsStore.load()

            devices = startDevices(
                fileURL: try paths.support().appending(path: "devices.json", directoryHint: .notDirectory)
            )

            momentFlagsFileURL = try paths.support()
                .appending(path: "moment-flags.json", directoryHint: .notDirectory)
            loadMomentFlags()

            let meetingStore = MeetingStore(root: try paths.recordings(), trasher: trashItem)
            self.meetingStore = meetingStore
            // Whatever a crash left is repaired and listed before anything
            // else is shown, and disclosed once — a recording that reappears
            // without a word would read as one the person never made.
            let recovered = meetingStore.recoverIncomplete()
            reloadRecordings()
            startImporter(store: meetingStore)
            refreshSystemAudioPermission()
            if !recovered.isEmpty {
                notify(DictationNotice(
                    kind: .info,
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
                transcribeSamples = { [weak self] samples in
                    // Voice Lock knows the voice as the microphone hears it.
                    let speakerCond: SpeakerConditioning?
                    if transcriber.hasSpeakerConditioning, let self {
                        speakerCond = await self.prepareSpeakerConditioningForCurrentTake(samples: samples)
                    } else {
                        speakerCond = nil
                    }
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
                        usedSpeakerConditioning: result.usedSpeakerConditioning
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
                            usedSpeakerConditioning: result.usedSpeakerConditioning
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
                let preview = self.showsLivePreview && self.livePreviewCover == nil ? text : nil
                (self.overlay as? any LivePreviewPresenting)?.setLivePreview(preview)
            }
            controller.onTakeReachesRecognizer = { quietTake.begin() }
            controller.onMicrophoneAwake = { [weak self] in
                self?.microphoneHears = true
                self?.turnSoundDown()
            }
            controller.onMicrophoneStopped = { [weak self] in
                self?.microphoneHears = false
                self?.quieterSoundController.dictationEnded()
            }
            controller.secondEar = { [weak self] in self?.secondEarSource() }
            controller.onSecondEar = { engineLog.notice("\(AppState.secondEarLine($0), privacy: .public)") }
            controller.onStateChange = { [weak self] state in
                // Capture is already launched. Nothing on its way to the
                // device depends on how long the game takes to close.
                if state == .preparing {
                    self?.gameRunner?.interrupt()
                    if self?.pendingGamePress != nil { self?.pendingGamePress = nil }
                }
                // A take said while the one before it was written: the
                // recognizer may have heard its first pieces already.
                let followed = self?.controller?.followedAnotherTake == true
                if state == .preparing {
                    if !followed { quietTake.begin() }
                    self?.secondEars.prepare()
                    self?.beginVoiceLockCapture()
                    self?.lockOriginTargetIfNeeded(self?.controller?.takeTarget)
                    self?.mediaPlaybackController.handleDictationStarted()
                }
                if state == .listening {
                    self?.noteVoiceLockMicrophone()
                }
                self?.dictationState = state
                self?.flushNoticeAfterSession(state)
                // A take that ended without saying anything leaves nothing
                // for the next one to say.
                if state == .preparing {
                    // The waiting words are in History already; a new take
                    // is the news now. Unless nobody has seen them yet, because
                    // this take was being said when they could not land.
                    self?.unseenWaitingWords = followed ? self?.waitingWords ?? self?.unseenWaitingWords : nil
                    self?.waitingWords = nil
                    self?.isRunningTakeDeleted = false
                    self?.takeNotKept = false
                    self?.lockCouldNotCompareTake = false
                    self?.takePaging = TakePaging(diskReadBytes: ProcessDiskReads.bytesRead())
                }
                if state == .idle {
                    self?.showUnseenWaitingWords()
                    self?.isEditingSelection = false
                    self?.stopRecoveryCheckpointTimer()
                    self?.controller?.releaseDeliveredWords()
                    self?.lastLivePreviewText = nil
                    self?.isRamblePaused = false
                    (self?.overlay as? any OverlayModePresenting)?.setRamblePaused(false)
                    if let self {
                        self.ramblePauseState = RamblePauseState()
                        self.reloadPendingRecoveryDrafts()
                    }
                    self?.clearFieldContext()
                    self?.clearRepoContext()
                    self?.clearLockedOriginTarget()
                    self?.mediaPlaybackController.handleDictationEnded()
                    self?.spacebarPauseInterceptor.setActive(false)
                    self?.continuingHistoryEntryID = nil
                    if self?.modelSwitchPending == true {
                        Task { await self?.refreshModelState() }
                    }
                }
                do {
                    try self?.dictationPriority.get().setActive(state != .idle)
                } catch {
                    if state == .preparing {
                        self?.notify(DictationNotice(kind: .warning,
                            message: L10n.tr("Couldn't pause background CLI transcription for dictation.")))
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
                    self?.beginRambleSessionTracking()
                    self?.captureFieldContextIfEnabled()
                    self?.refreshRepoContext(for: self?.lockedOriginTarget ?? self?.controller?.takeTarget)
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
                self?.lastNotice = notice
                if notice.recoveryAudio != nil {
                    self?.refreshRecoveredRecordingCount()
                }
                // The words reach History through `onTakeFinished` whether or
                // not they landed, so a later failure overwriting this slot
                // loses nothing.
                if let text = notice.recoverableText {
                    self?.recoveredText = text
                    if notice.wordsDidNotLand {
                        self?.wordsWait(
                            text,
                            failure: notice.insertionFailure,
                            keptNowhereElse: notice.reason == .storage,
                            // Words that could not be saved are no lesson.
                            inRamble: notice.reason != .storage && self?.isHistoryInFront() == true
                        )
                    }
                }
                // The kernel explained itself. Your own explanation on top of his words would be
                // worse than silence: the session has one reason for ending, not two.
                self?.noticeAfterSession = nil
            }
            controller.onHandsFreeChange = { [weak self] active in
                // The monitor needs to know the mode: in it, a single press means
                // “stop”, not “start a new dictation”.
                self?.hotkeyMonitor.isHandsFreeActive = active
                self?.isHandsFreeActive = active
                self?.spacebarPauseInterceptor.setActive(active)
                // The panel shows a lock: the key is up and the microphone is
                // still live, which is otherwise indistinguishable from holding.
                (self?.overlay as? any HandsFreePresenting)?
                    .setHandsFree(finishKey: active ? self?.hotkey.titleInSentence : nil)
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
                guard let self else { return }
                self.recordSuccessfulDictation(text)
                guard self.learnFromEdits else { return }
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
                return self.voiceLockTakeDeviceKey
                    ?? VoiceLockProfileStore.deviceKey(for: self.activeInputDeviceUID(self.preferredInputDeviceID))
            }
            controller.onTakeFinished = { [weak self] text, audio, target, leftOutByLock, microphone in
                guard let self else { return false }
                defer { self.lockCouldNotCompareTake = false }
                self.finishRambleSessionTracking()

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
                if text.isEmpty, self.historyRetention == .never, !self.lockCouldNotCompareTake {
                    self.continuingHistoryEntryID = nil
                    guard self.archive(
                              text: "", audio: audio, appCategory: PromptModePolicy.category(for: target),
                              voiceLockDeviceKey: voiceLockDeviceKey, untilQuit: true
                          )
                    else { return false }
                    if let sound = self.history.first.flatMap(self.historyAudioURL(for:)) {
                        try? AppPaths.excludeFromBackup(sound)
                    }
                    self.countUnrecognized()
                    guard leftOutByLock else { return true }
                    let notice = DictationNotice(
                        kind: .info,
                        message: L10n.mac("Your voice wasn’t heard. The recording stays only until you quit Ramble."),
                        wordsDidNotLand: true
                    )
                    if self.dictationState == .idle { self.notify(notice) } else { self.noticeAfterSession = notice }
                    return true
                }

                // Said before everything was deleted, so it is not kept after,
                // here or behind Copy Last. Words that did not land still wait
                // on the block.
                if !text.isEmpty, self.isRunningTakeDeleted {
                    self.continuingHistoryEntryID = nil
                    self.lastDictation = nil
                    return false
                }
                // Rolling Ramble: append onto the armed recent History take instead of creating a new one.
                if let continueID = self.continuingHistoryEntryID,
                   let existing = self.history.first(where: { $0.id == continueID }),
                   !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let duration = max(
                        DictationHistoryStore.wavDurationSeconds(at: audio) ?? 0,
                        self.controller?.lastTakeWords.last?.end ?? 0
                    )
                    let joined = self.appendSegmentToHistoryEntry(
                        existing,
                        transcript: text,
                        duration: duration,
                        audio: audio,
                        words: self.controller?.lastTakeWords ?? [],
                        voiceLockDeviceKey: leftOutByLock ? microphone : nil
                    )
                    if joined {
                        self.countDictation(text: text, audioSeconds: duration)
                        return true
                    }
                    // It could not be joined, so it is kept as a take of its own.
                }
                self.continuingHistoryEntryID = nil

                guard self.archive(
                          text: text,
                          audio: audio,
                          appCategory: PromptModePolicy.category(for: target),
                          appName: target?.localizedName,
                          language: self.keyboardLanguages().current,
                          voiceLockDeviceKey: voiceLockDeviceKey,
                          words: self.controller?.lastTakeWords
                      )
                else { return false }

                if let newest = self.history.first {
                    let duration = max(
                        newest.durationSeconds ?? 0,
                        DictationHistoryStore.wavDurationSeconds(at: audio) ?? 0,
                        self.controller?.lastTakeWords.last?.end ?? 0
                    )
                    self.countDictation(text: text, audioSeconds: duration)
                }
                // Counted, never described: a take kept with no words, once
                // History really holds it.
                if text.isEmpty { self.countUnrecognized() }
                return true
            }
            controller.historyEndsWithApp = { [weak self] in self?.historyRetention == .never }
            controller.amendTakeNotice = { [weak self] notice in
                self?.takeEndingNotice(notice) ?? notice
            }
            // Resolved again as the take ends, by the rule its key-down used.
            controller.microphoneName = { [weak self] in
                AudioInputDevices.recordingName(of: self?.preferredInputDeviceID)
            }
            controller.onDictationCompleted = { [weak self] provenance in
                guard let self else { return }
                self.rememberAsEarlierTake(self.lastDictation)
                self.lastDictation = LastDictation(
                    insertedText: provenance.finalText,
                    provenance: provenance
                )
            }
            controller.filterVoiceLockWords = { [weak self] words, samplesProvider in
                guard let self else { return .passThrough(.profileNotReady) }
                let decision = await self.evaluateVoiceLockWordsForCurrentTake(
                    words: words,
                    samplesProvider: samplesProvider
                )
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
            clipboardRestoreReporter?.onFailure { [weak self] in
                Task { @MainActor [weak self] in
                    self?.notify(
                        DictationNotice(
                            kind: .warning,
                            message: L10n.tr("The text was inserted, but the previous clipboard couldn't be restored.")
                        )
                    )
                }
            }
            self.controller = controller
        } catch {
            notify(
                DictationNotice(
                    kind: .failure,
                    message: L10n.tr("Couldn't prepare the app's working folders: %@", String(describing: error.localizedDescription)),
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
                    message: L10n.tr("Couldn’t delete audio staged by the retired agent transcription feature. Restart Ramble to retry cleanup.")
                )
            )
        }
        return notices
    }

    private func publishLegacyCleanupNotices(_ notices: [DictationNotice]) {
        for notice in notices { notify(notice) }
    }

    static func captureFailureMessage(_ error: AudioCaptureError) -> String {
        switch error {
        case .unsupportedAudioFormat(let detail):
            return L10n.tr("Couldn't handle the selected microphone's audio format: %@", String(describing: detail))
        case .microphonePermissionDenied:
            return L10n.mac("No microphone")
        case .engineUnavailable(let detail):
            return L10n.tr("The microphone stopped responding: %@", String(describing: detail))
        case .diskFull:
            return L10n.tr("Couldn't record audio: no free disk space.")
        case .writeFailed(let detail):
            return L10n.tr("Couldn't record audio: %@", String(describing: detail))
        case .notRecording:
            return L10n.tr("Recording stopped unexpectedly.")
        case .deviceDisconnected:
            return L10n.tr("The microphone or audio device was disconnected. Dictation stopped.")
        case .noAudioArriving:
            return L10n.tr("No audio is arriving from the microphone. Check that your headset is connected to this Mac.")
        }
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
                    message: L10n.tr("Couldn't prepare recording recovery: %@", String(describing: error.localizedDescription)),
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
        showRecoveredRecordings(result.recordings)
        if result.storageFaulted {
            let isNewFault = !recordingRecoveryStorageFaulted
            recordingRecoveryStorageFaulted = true
            if isNewFault {
                notify(
                    DictationNotice(
                        kind: .failure,
                        message: L10n.tr("Automatic audio recovery was turned off after a storage failure. Choose “Recovery is off: show files…” in the menu. Unclear recordings were left untouched, not deleted or imported."),
                        reason: .storage
                    )
                )
            }
            return
        }

        guard result.newlyImportedCount > 0 else { return }
        if recoveredRecordingCount == 0, historyRetention != .never {
            notify(
                DictationNotice(
                    kind: .info,
                    message: result.newlyImportedCount == 1
                        ? L10n.mac("An unfinished dictation is in your list again, with its sound.")
                        : L10n.mac(
                            "Unfinished dictations in your list again, with their sound: %@",
                            String(describing: result.newlyImportedCount)
                        )
                )
            )
            return
        }
        notify(
            DictationNotice(
                kind: .warning,
                message: result.newlyImportedCount == 1
                    ? L10n.tr(
                        "Ramble recovered %@ unfinished recording after an interrupted session. Open Recovered Recordings from the menu to review or delete the audio; retention is limited to seven days.",
                        String(describing: result.newlyImportedCount)
                    )
                    : L10n.tr(
                        "Ramble recovered %@ unfinished recordings after an interrupted session. Open Recovered Recordings from the menu to review or delete the audio; retention is limited to seven days.",
                        String(describing: result.newlyImportedCount)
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

    /// The look for unfinished recordings comes every minute and almost always
    /// finds the same ones, and each write draws whatever shows them again.
    private func showRecoveredRecordings(_ found: [URL]) {
        let recordings = takeUp(found)
        if recordings.count != recoveredRecordingCount { recoveredRecordingCount = recordings.count }
        let newest = recordings.compactMap { recording in
            try? recording.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        }.max()
        if newest != newestRecoveredRecording { newestRecoveredRecording = newest }
    }

    private func refreshRecoveredRecordingCount() {
        guard let recordingRecovery else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                self.showRecoveredRecordings(try await recordingRecovery.recordings())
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
                    message: L10n.tr("Couldn't reveal recovered recordings: %@", String(describing: error.localizedDescription)),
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
        guard let settled = try? historyStore.settle(leftovers) else { return }
        // Switched off meanwhile: a list that could not be deleted stays closed.
        guard historyRetention != .never else { return }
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
            guard let updated = try? historyStore.adopt(packed: packed), historyRetention != .never else { return }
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
            // Report to the panel without adding a journal entry while off.
            let notice = DictationNotice(kind: .failure, message: L10n.tr("Couldn’t delete the history."), reason: .storage)
            Task { await overlay.presentNotice(notice) }
        }
    }

    private func applyHistoryRetention() {
        lastHistorySweep = Date()
        reloadPendingRecoveryDrafts()
        guard let historyStore else { return }
        if historyRetention == .never {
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
        text: String,
        audio: URL,
        appCategory: ApplicationCategory,
        appName: String? = nil,
        language: String? = nil,
        voiceLockDeviceKey: String? = nil,
        words: [WordTimestamp]? = nil,
        untilQuit: Bool = false
    ) -> Bool {
        guard untilQuit || historyRetention != .never else { return false }
        guard let historyStore else { return false }
        if historyErasePending {
            eraseOnOptOut(historyStore)
            guard !historyErasePending else { return false }
        }
        do {
            history = try historyStore.record(
                text: text,
                audio: audio,
                limit: historyLimit,
                appCategory: appCategory,
                language: language,
                appName: appName,
                voiceLockDeviceKey: voiceLockDeviceKey,
                words: (words?.isEmpty == false) ? words : nil
            )
            if !untilQuit, let maxAge = historyRetention.maxAgeSeconds {
                let isSweeping = Date().timeIntervalSince(lastHistorySweep) > 3_600
                if isSweeping { lastHistorySweep = Date() }
                history = (try? historyStore.prune(olderThan: maxAge, sweeping: isSweeping)) ?? history
            }
            // This take's insertion set Copy Last a moment ago, so the entry
            // just recorded keeps its words. One an earlier failed write left
            // untied ties here too, which only lets a delete take it sooner.
            if lastDictation?.historyEntryID == nil {
                lastDictation?.historyEntryID = history.first?.id
            }
            // A failed insertion may have filled Insert Last before its entry
            // existed; tie the two now.
            if recoveredEntryID == nil, let recoveredText {
                recoveredEntryID = historyEntryID(holding: recoveredText)
            }
            if let newest = history.first {
                indexDictationInSpotlight(newest)
                if let distributed = keyboardNotifications as? DistributedNotificationCenter {
                    distributed.postNotificationName(
                        Notification.Name(LocalNotice.dictationCompleted),
                        object: newest.id.uuidString,
                        userInfo: nil,
                        deliverImmediately: true
                    )
                }
            }
            return true
        } catch {
            engineLog.error("history entry not written")
            takeNotKept = true
            return false
        }
    }

    /// What the take ends by saying. One notice per take: when History could
    /// not keep it, History's sentence joins the take's own notice, or the
    /// reason this app stopped the take, instead of hiding it or being hidden
    /// by it.
    private func takeEndingNotice(_ notice: DictationNotice?) -> DictationNotice? {
        guard takeNotKept else { return notice }
        takeNotKept = false
        let notKept = L10n.mac("This dictation couldn’t be saved.")
        guard let said = notice ?? noticeAfterSession else {
            return DictationNotice(kind: .warning, message: notKept, wordsDidNotLand: false, reason: .storage)
        }
        noticeAfterSession = nil
        return DictationNotice(
            // Words History could not keep are no longer mere info.
            kind: said.kind == .info ? .warning : said.kind,
            message: said.message + " " + notKept,
            recoverableText: said.recoverableText,
            recoveryAudio: said.recoveryAudio,
            wordsDidNotLand: said.wordsDidNotLand,
            // A paste's own reason gives way here: that the take is kept
            // nowhere else is the fact the block has to act on.
            reason: said.insertionFailure != nil ? .storage : (said.reason ?? .storage),
            insertionFailure: said.insertionFailure
        )
    }

    /// With History off, what was kept for this run of the app goes with it.
    /// A run that ends otherwise leaves it to the next launch.
    func forgetWhatStaysUntilQuit() {
        forgetDeleted()
        guard historyRetention == .never, !history.isEmpty else { return }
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
    /// A take Voice Lock left words out of stays held to the same voice.
    public func retranscribeHistoryEntry(_ entry: HistoryEntry) {
        guard !isRetranscribing else { return }
        guard let audio = historyAudioURL(for: entry) else {
            notify(DictationNotice(kind: .info, message: L10n.tr("That dictation's audio is gone.")))
            return
        }
        guard let transcriber, isEngineReady else {
            notify(DictationNotice(kind: .info, message: L10n.tr("The speech model isn't ready yet.")))
            return
        }
        isRetranscribing = true
        Task { [weak self] in
            defer { Task { @MainActor in self?.isRetranscribing = false } }
            do {
                let result = try await transcriber.transcribe(dictationURL: audio, speakerConditioning: nil)
                guard let own = await self?.wordsAllowed(in: result, of: entry, audio: audio) else { return }
                let text = self?.makePipeline(for: entry.appCategory ?? .unknown)
                    .run(ParagraphBreaks.mark(own.text, words: own.words))
                    .output.text ?? own.text
                await MainActor.run {
                    guard let self, let store = self.historyStore else { return }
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
                                ? L10n.tr("Nothing left after cleanup, so the text was kept.")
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
                    self.changeHistory { try store.replaceText(text, for: entry) }
                }
            } catch {
                await MainActor.run {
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

    /// Star an entry so retention leaves it alone, or unstar it.
    public func setHistoryEntryKept(_ isKept: Bool, for entry: HistoryEntry) {
        guard let historyStore else { return }
        changeHistory { try historyStore.setKept(isKept, for: entry) }
    }

    /// Changes History on disk and then here, or says that it could not.
    ///
    /// What was made of the words before (a shape, a translation) goes with
    /// them when they change: it no longer speaks for this take.
    private func changeHistory(
        failing message: String = L10n.tr("Couldn’t save the change."), _ change: () throws -> [HistoryEntry]
    ) {
        do {
            let changed = try change()
            let words = Dictionary(changed.map { ($0.id, $0.text) }, uniquingKeysWith: { first, _ in first })
            for old in history where words[old.id] != old.text { forgetWhatWasMade(of: old.id) }
            history = changed
        } catch {
            notify(DictationNotice(kind: .failure, message: message, reason: .storage))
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
        guard !cleanWritten.isEmpty else { return }
        if correction.always { addDictionaryWord(written: cleanWritten, heardAs: cleanSpoken) }
        writingHabits.learn(original: cleanSpoken, edited: cleanWritten)
        guard let historyStore else { return }
        // The take may have other words by now than when this one was clicked.
        guard correction.replaceAll || WordFix.stands(cleanSpoken, at: correction.wordIndex, in: entry.text) else {
            notify(DictationNotice(kind: .warning, message: L10n.tr("Couldn’t save the change.")))
            return
        }
        let updatedText = correction.replaceAll
            ? WordFix.rewriteAll(in: entry.text, spoken: cleanSpoken.isEmpty ? cleanWritten : cleanSpoken, to: cleanWritten)
            : WordFix.rewrite(in: entry.text, wordIndex: correction.wordIndex, to: cleanWritten)
        guard updatedText != entry.text else { return }
        changeHistory { try historyStore.replaceText(updatedText, for: entry) }
    }

    /// Puts the targeted word (or every matching whole word) right inside a
    /// saved recording, and teaches the dictionary the pair with `always`.
    func fixWordInRecording(recordingID: UUID, utteranceID: UUID, _ correction: WordCorrection) {
        let cleanSpoken = correction.spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanWritten = correction.written.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanWritten.isEmpty else { return }
        // The transcription writes all of its words again when it ends.
        guard !areWordsComing(for: recordingID) else {
            notify(DictationNotice(kind: .warning, message: L10n.tr("Couldn’t save the change.")))
            return
        }
        if correction.always { addDictionaryWord(written: cleanWritten, heardAs: cleanSpoken) }
        writingHabits.learn(original: cleanSpoken, edited: cleanWritten)
        guard let store = meetingStore else { return }
        var utterances = loadedTranscripts[recordingID] ?? store.transcript(for: recordingID)?.utterances ?? []
        guard !utterances.isEmpty else { return }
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
            try store.write(MeetingTranscript(utterances: utterances), for: recordingID)
        } catch {
            notify(DictationNotice(kind: .failure, message: L10n.tr("Couldn’t save the change."), reason: .storage))
            return
        }
        loadedTranscripts[recordingID] = utterances
        indexRecordingInSpotlight(recordingID)
    }

    /// The newest History entry whose words are `text`, trimmed as History
    /// trims them.
    private func historyEntryID(holding text: String) -> HistoryEntry.ID? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return history.first(where: { $0.text == trimmed })?.id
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
        changeHistory(failing: L10n.tr("Couldn’t delete the dictation.")) {
            try historyStore.delete(gone, canComeBack: true)
        }
        // All of them went, or none did.
        guard !history.contains(where: { ids.contains($0.id) }) else { return }
        var deleted = justDeleted ?? JustDeleted()
        for entry in gone {
            deleted.entries.append(entry)
            deleted.flags[entry.id] = momentFlagsByItemID[entry.id]
            deleted.chains[entry.id] = rollingChainsByHistoryID[entry.id]
            rollingChainsByHistoryID[entry.id] = nil
        }
        forgetMomentFlags(of: gone.map(\.id))
        justDeleted = deleted
        endOfUndo?.cancel()
        endOfUndo = Task { [weak self] in
            try? await Task.sleep(for: JustDeleted.lasts)
            if !Task.isCancelled { self?.forgetDeleted() }
        }
    }

    /// Undo: everything that was deleted a moment ago stands in the list again.
    /// Returns what came back.
    @discardableResult
    func putBackDeleted() -> [HistoryEntry.ID] {
        guard let historyStore, let deleted = justDeleted else { return [] }
        let ids = deleted.entries.map(\.id)
        changeHistory { try historyStore.putBack(deleted.entries) }
        // Undo can be pressed again when the disk refused.
        guard Set(ids).isSubset(of: history.map(\.id)) else { return [] }
        endOfUndo?.cancel()
        justDeleted = nil
        if !deleted.flags.isEmpty {
            momentFlagsByItemID.merge(deleted.flags) { now, _ in now }
            persistMomentFlags()
        }
        rollingChainsByHistoryID.merge(deleted.chains) { now, _ in now }
        for entry in deleted.entries { indexDictationInSpotlight(entry) }
        // Whatever else lies there came with it and has no entry.
        historyStore.forgetDeleted()
        return ids
    }

    /// The moment is over: their sound goes as well.
    func forgetDeleted() {
        guard justDeleted != nil else { return }
        endOfUndo?.cancel()
        justDeleted = nil
        historyStore?.forgetDeleted()
    }

    /// Delete every copy of what was said: History, and the two in-memory
    /// slots behind Copy Last and Insert Last. A "Delete All" that left the
    /// last dictation one click away would not be one.
    /// Whether "Delete all" has anything to delete. The list can be empty
    /// while words wait in a copy of a damaged one, or in a take cut short.
    public var canClearHistory: Bool {
        historyErasePending || !history.isEmpty || !pendingRecoveryDrafts.isEmpty || historyStore?.holdsMoreThanItsList == true
    }

    public func clearHistory() {
        guard let historyStore else { return }
        do {
            try historyStore.deleteAll()
            historyErasePending = false
        } catch {
            notify(DictationNotice(kind: .failure, message: L10n.tr("Couldn’t delete the history."), reason: .storage))
            return
        }
        forgetMomentFlags(of: history.map(\.id))
        forgetDeleted()
        history = []
        // Words of takes that were cancelled or cut off wait here for a rescue.
        // "Delete all" means them too.
        try? crashRecoveryDraftStore?.removeAll()
        reloadPendingRecoveryDrafts()
        rollingChainsByHistoryID = [:]
        shapedRambles = [:]
        translations = [:]
        shapeProblem = nil
        lastDictation = nil
        recoveredText = nil
        earlierTakes = []
        forgetRunningTake()
    }

    /// A take that is said and not filed yet was said before the deletion. One
    /// that is still being said goes on after it.
    private func forgetRunningTake() {
        isRunningTakeDeleted = dictationState == .transcribing || dictationState == .inserting
    }

    /// Put a stored transcript back on the clipboard: the words the page shows,
    /// shaped where the person had them shaped. Says whether it did.
    ///
    /// Host-only and concealed, exactly like every other copy this app makes: a
    /// transcript must not travel to another Mac through Universal Clipboard
    /// just because it came from a list rather than from a live dictation.
    @discardableResult
    public func copyHistoryEntry(_ entry: HistoryEntry) -> Bool {
        copyWords(activeText(for: entry))
    }

    @discardableResult
    func copyWords(_ words: String) -> Bool {
        do {
            try copyText(words)
            return true
        } catch {
            notify(DictationNotice(kind: .failure, message: L10n.tr("Couldn't copy the dictation."), reason: .clipboard))
            return false
        }
    }

    private func recordSuccessfulDictation(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if lastNotice?.recoverableText != nil { lastNotice = nil }
        recoveredText = nil
    }

    // MARK: - The last take

    /// The newest take's words, landed or not: the one thing "the last take"
    /// means. Words that did not land are always newer than the last ones
    /// that did, because a take that lands clears them.
    public var lastTakeText: String? {
        guard let text = recoveredText ?? lastDictation?.insertedText,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return text
    }

    /// Put the last take on the clipboard.
    ///
    /// The text as it was inserted, not the raw words: this is the "I need that
    /// again" action, and what the person saw appear is what they mean.
    public func copyLastDictation() {
        guard let text = lastTakeText else {
            notify(DictationNotice(kind: .info, message: L10n.tr("Nothing dictated yet.")))
            return
        }
        do {
            try copyText(text)
            notify(DictationNotice(kind: .info, message: L10n.tr("Copied to this Mac only.")))
        } catch {
            notify(DictationNotice(kind: .failure, message: L10n.tr("Couldn't copy the dictation."), reason: .clipboard))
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
        // While words wait, the take before them is still in the last slot.
        if recoveredText != nil { add(lastDictation?.insertedText) }
        earlierTakes.forEach { add($0.insertedText) }
        return takes
    }

    /// Paste one of the menu's takes into the app in front.
    func pasteTake(at index: Int) {
        guard index > 0 else {
            pasteLastTake()
            return
        }
        let takes = menuTakes
        guard takes.indices.contains(index), dictationState == .idle, !isRecoveryOperationActive else { return }
        paste(takes[index], isLastTake: false)
    }

    /// Put one of the menu's takes on the clipboard: Option-click.
    func copyTake(at index: Int) {
        let takes = menuTakes
        guard takes.indices.contains(index) else { return }
        do {
            try copyText(takes[index])
            notify(DictationNotice(kind: .info, message: L10n.tr("Copied to this Mac only.")))
        } catch {
            notify(DictationNotice(kind: .failure, message: L10n.tr("Couldn't copy the dictation."), reason: .clipboard))
        }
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

    /// Paste the last take into the app in front: the paste-last chord, the
    /// menu's first row, and a tap of the key while words wait.
    ///
    /// Protected typing does not change this. A paste lands while it is on,
    /// so it is always tried; only one that nobody read turns into a copy,
    /// and that is the block's business, not this function's.
    public func pasteLastTake() {
        guard dictationState == .idle, !isRecoveryOperationActive else { return }
        guard let words = lastTakeText else {
            notify(DictationNotice(kind: .info, message: L10n.tr("Nothing dictated yet.")))
            return
        }
        paste(words)
    }

    /// The block's copy: put the words on this Mac's clipboard and fade the
    /// block away calmly once the person has had a moment to see it.
    private func copyWaitingWords() {
        guard let waiting = waitingWords else { return }
        do {
            try copyText(waiting.words)
        } catch {
            notify(DictationNotice(kind: .failure, message: L10n.tr("Couldn't copy the dictation."), reason: .clipboard))
            return
        }
        waitingWords?.isCopied = true
        scheduleCopiedDismissal(after: copiedDismissDelay)
    }

    /// The words did not land: copy them straight to this Mac's clipboard so
    /// ⌘V works anywhere, and show a calm preview on the take block. When the
    /// clipboard itself cannot be written, keep the words waiting with their
    /// retry action so nothing is ever lost.
    private func wordsWait(
        _ words: String,
        failure: TextInsertionError?,
        keptNowhereElse: Bool? = nil,
        inRamble: Bool = false
    ) {
        let cause = WaitingWords.Cause(
            failure, protectedBy: typingProtection().holder, inRamble: inRamble, takes: rambleStats.totalTakes
        )
        if recoveredText != words { recoveredText = words }
        var isCopied = false
        if failure != .clipboardWriteFailed {
            do {
                try copyText(words)
                isCopied = true
            } catch {
                isCopied = false
            }
        }
        // A retry after dismissal can outlive this take's deletion flag.
        // A fresh failure still knows whether we skipped the archive.
        let omitted = keptNowhereElse == nil
            ? waitingWords?.omittedFromHistory ?? (recoveredEntryID == nil)
            : isRunningTakeDeleted || historyRetention == .never
        isWaitingHovered = false
        waitingWords = WaitingWords(
            words: words,
            cause: cause,
            isCopied: isCopied,
            // A paste tried again changes the reason, not where the words are.
            isKeptNowhereElse: keptNowhereElse ?? waitingWords?.isKeptNowhereElse ?? false,
            omittedFromHistory: omitted
        )
        if isCopied {
            scheduleCopiedDismissal(after: copiedDismissDelay)
        }
    }

    /// Nobody speaks any more: show what could not land meanwhile. Words of the
    /// take after it that wait too are the news, and these are in History.
    private func showUnseenWaitingWords() {
        guard let unseen = unseenWaitingWords, waitingWords == nil, !isTakeWaiting else { return }
        unseenWaitingWords = nil
        recoveredText = unseen.words
        waitingWords = unseen
        if unseen.isCopied { scheduleCopiedDismissal(after: copiedDismissDelay) }
    }

    private func scheduleCopiedDismissal(after delay: Duration) {
        copiedDismissal?.cancel()
        guard waitingWords?.isCopied == true, !isWaitingHovered else {
            copiedDismissal = nil
            return
        }
        copiedDismissal = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled, !self.isWaitingHovered,
                  self.waitingWords?.isCopied == true
            else { return }
            self.waitingWords = nil
        }
    }

    /// Pause auto-dismiss while the pointer rests on the copied card, and
    /// resume with a gentle tail when it leaves.
    public func setWaitingHovered(_ hovered: Bool) {
        guard isWaitingHovered != hovered else { return }
        isWaitingHovered = hovered
        guard waitingWords?.isCopied == true else { return }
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
        case .paste: pasteLastTake()
        }
    }

    /// Delete All can leave a failed paste waiting without a History entry.
    public func keepWaitingWordsForLater() {
        guard let waiting = waitingWords else { return }
        copiedDismissal?.cancel()
        copiedDismissal = nil
        isWaitingHovered = false
        waitingWords = nil
        guard !waiting.isCopied else { return }
        let saved = !waiting.omittedFromHistory && !waiting.isKeptNowhereElse
        if !saved, lastTakeShortcut == nil, !presence.showsMenuBarIcon {
            notify(DictationNotice(kind: .warning, message: L10n.mac("This dictation couldn’t be saved.")))
            return
        }
        waitingPresenter?.showOutcome(.kept(inHistory: saved, chord: lastTakeShortcut?.displayString))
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
        typingProtectionWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard let self, !Task.isCancelled else { return }
                guard !self.typingProtection().isOn else { continue }
                self.waitingWords?.cause = .typingWorksAgain
                return
            }
        }
    }

    // MARK: Key presses over waiting words

    private func keyWentDownOverWaitingWords() {
        // Copied words have nothing left to press: the key dictates again.
        guard waitingWords?.isCopied != true else {
            waitingWords = nil
            beginKeyTake()
            return
        }
        waitingPresenter?.setKeyDown(true)
        let limit = waitingTapLimit
        let target = targetApplicationSnapshot()
        waitingKeyHold = Task { [weak self] in
            try? await Task.sleep(for: limit)
            guard let self, !Task.isCancelled else { return }
            self.waitingKeyHold = nil
            self.waitingPresenter?.setKeyDown(false)
            // A hold is a new take. The waiting words are already in History.
            self.waitingWords = nil
            self.beginKeyTake { target }
        }
    }

    /// The key came up, or was tapped twice, before a hold began: a tap.
    private func keyCameUpOverWaitingWords() {
        endWaitingKeyHold()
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
        guard recoveredText != nil else { return }
        pasteLastTake()
    }

    /// - Parameter isLastTake: `false` for an earlier take from the menu.
    ///   Its landing says nothing about words that wait: those are the last
    ///   take's, and they keep waiting.
    private func paste(_ words: String, isLastTake: Bool = true) {
        // The destination is maintained ahead of the click. Querying
        // NSWorkspace synchronously here can wedge MainActor and permanently
        // lock both the paste and the dictation hotkey.
        let target = targetApplicationSnapshot()
        // The words were shaped for the app they were dictated into; the app
        // in front now may be a terminal, which never gets a paragraph break.
        // History keeps them as they were, for a paste into a prose app.
        let text = ParagraphBreaks.fit(words, to: PromptModePolicy().mode(for: target))
        let wereWaiting = isLastTake && waitingWords != nil
        let neverLanded = isLastTake && recoveredText != nil
        isRecoveryOperationActive = true
        dictationState = .inserting
        Task { [weak self] in
            guard let self else { return }
            var landed = false
            defer {
                self.dictationState = .idle
                self.isRecoveryOperationActive = false
                let press = self.pressDuringRecovery
                self.pressDuringRecovery = nil
                // Every other ending says what happened, and the press goes
                // with it, as it does after a dictation.
                if landed, let press {
                    self.beginKeyTake { press.target }
                    if press.released { self.controller?.stop() }
                }
            }
            do {
                let inserter = inserter
                let deadline = recoveryInsertionDeadline + inserter.extraTime(for: text, into: target)
                try await withTranscriptionDeadline(deadline) {
                    try await inserter.insert(text, into: target)
                }
                landed = true
                if neverLanded {
                    // The words already joined History at failure time;
                    // appending again here would duplicate them. The
                    // provenance slot is cleared too: it still holds the
                    // PREVIOUS dictation, and correction learning may not act
                    // on it once these words have landed over it.
                    // It is no longer the last take, and it is still a take
                    // the menu offers.
                    self.rememberAsEarlierTake(self.lastDictation)
                    self.lastDictation = nil
                }
                // The words stay the last take: the chord pastes them again.
                if isLastTake { self.waitingWords = nil }
                if wereWaiting {
                    self.waitingPresenter?.showOutcome(.pasted(into: target?.localizedName))
                }
            } catch is TranscriptionTimeout {
                lastNotice = DictationNotice(
                    kind: .warning,
                    message: L10n.tr("The paste couldn't be confirmed in time. Your words are waiting and may already be in place."),
                    recoverableText: words,
                    reason: .pasteFailed
                )
                wordsWait(words, failure: nil)
            } catch TextInsertionError.clipboardRestoreFailed {
                // Nothing was pasted and what the person had copied is gone:
                // both are theirs to know, and the block cannot say the second.
                notify(
                    DictationNotice(
                        kind: .warning,
                        message: L10n.tr("The previous clipboard couldn't be restored."),
                        wordsDidNotLand: false,
                        reason: .pasteClipboardFailed
                    )
                )
                wordsWait(words, failure: .clipboardRestoreFailed)
            } catch {
                lastNotice = DictationNotice(
                    kind: .warning,
                    message: L10n.tr("The words couldn't be pasted. They are waiting."),
                    recoverableText: words,
                    reason: (error as? TextInsertionError)?.failureReason ?? .pasteFailed,
                    insertionFailure: error as? TextInsertionError
                )
                wordsWait(words, failure: error as? TextInsertionError)
            }
        }
    }


    /// Subscribe to what is happening to the computer outside of us.
    ///
    /// Both subscriptions exist for the same reason: dictation should not
    /// stay on when there is nothing else to listen to.
    private func observeSystemEvents() {
        // The fade must not wake with the computer. Silence the game inside
        // the notification, before the normal sleep work is scheduled.
        let sleepToken = workspaceNotifications.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.pendingGamePress = nil
                self?.gameRunner?.interrupt()
            }
        }
        systemObservers.append((workspaceNotifications, sleepToken))
        observe(workspaceNotifications, NSWorkspace.willSleepNotification) { $0.handleSleep() }
        observe(workspaceNotifications, NSWorkspace.didWakeNotification) { $0.handleWake() }
        observe(workspaceNotifications, NSWorkspace.screensDidSleepNotification) {
            $0.audience.displaysAreAsleep = true
        }
        observe(workspaceNotifications, NSWorkspace.screensDidWakeNotification) {
            $0.audience.displaysAreAsleep = false
        }
        observe(workspaceNotifications, NSWorkspace.sessionDidResignActiveNotification) {
            $0.audience.anotherPersonIsLoggedIn = true
        }
        observe(workspaceNotifications, NSWorkspace.sessionDidBecomeActiveNotification) {
            $0.audience.anotherPersonIsLoggedIn = false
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
        observe(keyboardNotifications, Notification.Name(LocalNotice.dictionaryChanged)) { state in
            state.reloadDictionaryFromStore()
        }
        // Local `openramble listen` starts a hands-free take over Darwin
        // DistributedNotificationCenter (zero sockets).
        observe(keyboardNotifications, Notification.Name(LocalNotice.listenRequest)) { state in
            state.handleRemoteListenRequest()
        }
    }

    private func handleRemoteListenRequest() {
        guard dictationState == .idle,
              !isRecoveryOperationActive,
              waitingWords == nil,
              explainIfNotReady()
        else { return }
        controller?.begin(
            handsFree: true,
            isEnabled: isDictationReady,
            isModelReady: modelState.isReady
        )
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

    /// The computer goes to sleep.
    ///
    /// The release of a key that happened in a dream will not reach us: the system does not
    /// sends events to a sleeping machine. Without stopping, the session would remain in
    /// “listening” forever - with the microphone on and the indicator on
    /// records, and the only way out of this would be through Escape.
    private func handleSleep() {
        diagnostics.record(.systemSleeping)
        switch dictationState {
        case .listening:
            stopRecordingForSleep()
        case .preparing:
            // We haven’t had time to write anything down yet - there’s nothing to lose.
            controller?.cancel()
        case .transcribing, .inserting:
            // The next take may be open already, with nobody left to end it.
            if controller?.isNextTakeOpen == true { stopRecordingForSleep() }
        case .idle:
            break
        }
    }

    /// What was said before bed has already been written down. Let's recognize it and not throw it away.
    private func stopRecordingForSleep() {
        noticeAfterSession = DictationNotice(
            kind: .info,
            message: L10n.tr("The Mac went to sleep, so recording had to stop.")
        )
        stopCurrentRecording()
    }

    /// The computer woke up.
    ///
    /// The key was released during sleep, but there was no event about it:
    /// the monitor still considers it clamped and will swallow the next press.
    /// Restarting tracking is the only thing that erases the memory of the started gesture.
    private func handleWake() {
        diagnostics.record(.systemWoke)
        quieterSoundController.macWoke()
        hotkeyMonitor.stop()
        lastTakeShortcutMonitor?.stop()
        recordingShortcutMonitor?.stop()
        screenRecordingShortcutMonitor?.stop()
        editSelectionShortcutMonitor?.stop()
        momentFlagShortcutMonitor?.stop()
        hardwareTriggers.stopMonitoring()
        spacebarPauseInterceptor.setActive(false)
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
            guard LocalTranscriber.shouldWarmUnderVoice(afterIdle: idle), let idle else { return }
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
              transcriptionQueue == nil,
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
              transcriptionQueue == nil,
              !isRecoveryOperationActive,
              !isRecyclingEngine,
              !isPreparingEngine,
              isEngineReady,
              let transcriber
        else { return }
        engineLog.notice("engine idle unload")
        guard await transcriber.unloadIfIdle() else { return }
        secondEars.rest()
        isEngineReady = false
        // Unloading crosses an actor boundary. Record may have been pressed
        // while it was in flight, when beginTranscription still saw a warm
        // engine. Recheck the work now so that request cannot be stranded.
        let workBeganWhileUnloading = dictationState != .idle
            || meetingState != .idle
            || transcriptionQueue != nil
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

    /// Say what was waiting for the end of the session.
    ///
    /// It’s impossible to say right away: after stopping, the kernel redraws the panel
    /// under “I recognize”, and the explanation lives on the screen for a split second. And say
    /// it is necessary - otherwise it is not clear why the recording was cut off mid-sentence.
    private func flushNoticeAfterSession(_ state: DictationState) {
        guard state == .idle, let pending = noticeAfterSession else { return }
        noticeAfterSession = nil
        notify(pending)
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
        if !isTakeWaiting { recordCanceledRambleDraftIfNeeded() }
        controller?.cancel()
        notify(
            DictationNotice(
                kind: .info,
                message: L10n.tr("Dictation cancelled.")
            )
        )
    }

    private func wireHotkey() {
        hotkeyMonitor.setHotkey(hotkey)
        // The panel draws the key, so it learns which one now. It used to
        // learn only when words waited, and until then drew the default
        // Right ⌘ whatever key was set.
        waitingPresenter?.setWaiting(waitingWords, key: hotkey)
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
        hotkeyMonitor.onSpacebar = { [weak self] in
            self?.handleHandsFreeSpacebar() ?? false
        }
        spacebarPauseInterceptor.onSpacebar = { [weak self] in
            self?.handleHandsFreeSpacebar() ?? false
        }
        hardwareTriggers.isRecordingProvider = { [weak self] in
            guard let self else { return false }
            // Deliver a release or second click even before the grant arrives.
            return self.dictationState == .listening || self.dictationState == .preparing
                || self.pendingGamePress?.hardware == true
        }
        hardwareTriggers.onCommand = { [weak self] command in
            guard let self else { return }
            if case let .start(handsFree) = command {
                guard self.dictationState == .idle, !self.isRecoveryOperationActive else { return }
                self.beginKeyTake(handsFree: handsFree, hardware: true)
            } else {
                if command == .stop, self.pendingGamePress?.hardware == true { self.pendingGamePress = nil }
                self.handleHardwareTriggerCommand(command)
            }
        }
        hotkeyMonitor.onPress = { [weak self] in
            guard let self else { return }
            self.firstTapDestination = nil
            // Nothing before `begin`: the microphone start is where the first
            // word lives. A cold engine reloads once the take is listening.
            guard !self.isRecoveryOperationActive else {
                self.gameRunner?.interrupt()
                // A paste of the last take may be waiting to be
                // read: nothing appeared, so end the wait and say so now. Or
                // the text has landed and only the restore floor is left:
                // then the press starts its take once that is over.
                self.inserter.endTheReadWait()
                self.pressDuringRecovery = (self.targetApplicationSnapshot(), false)
                return
            }
            // Over waiting words the key does what the block says. Which of
            // tap and hold this is, its release decides.
            guard self.waitingWords == nil else {
                self.gameRunner?.interrupt()
                self.keyWentDownOverWaitingWords()
                return
            }
            self.beginKeyTake()
        }
        hotkeyMonitor.onRelease = { [weak self] in
            guard let self else { return }
            if let press = self.pendingGamePress, !press.hardware, !press.handsFree { self.pendingGamePress = nil }
            guard self.pressDuringRecovery == nil else {
                // Replayed with its press, so a tap stays a tap and no key
                // that is up keeps the microphone on.
                self.pressDuringRecovery?.released = true
                return
            }
            guard self.waitingKeyHold == nil else {
                self.keyCameUpOverWaitingWords()
                return
            }
            self.controller?.stop()
        }
        hotkeyMonitor.onDoubleTap = { [weak self] in
            guard let self else { return }
            // Hands-free never starts while words wait. The monitor swallowed
            // the first tap's release, so this second tap stands in for it: a
            // hold left running here would open the microphone with the key up.
            guard self.waitingKeyHold == nil else {
                self.keyCameUpOverWaitingWords()
                return
            }
            if self.waitingWords?.isCopied == true {
                self.waitingWords = nil
            }
            guard self.waitingWords == nil else { return }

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
            self.endWaitingKeyHold()
            // What is being written now is the take before this press. "Send"
            // pressed right after a dictation must not delete it, only the
            // take that the press itself began.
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
    private func beginKeyTake(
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
        controller?.begin(
            handsFree: handsFree,
            isEnabled: isDictationReady,
            isModelReady: modelState.isReady,
            destination: destination
        )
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
        notify(DictationNotice(kind: .warning, message: reason))
        return false
    }

    /// Show the message to the person.
    ///
    /// Through an overlay, and not just the `lastNotice` field: no window can do it
    /// shows, and messages like “dictation is now in progress” were not received at all.
    func notify(_ notice: DictationNotice) {
        lastNotice = notice
        Task { await overlay.presentNotice(notice) }
    }

    // MARK: - Recordings

    /// The global recording shortcut: start if idle, stop if running.
    /// Pause stays an explicit control — a shortcut that paused would need a
    /// third press to finish, and nobody would remember which state they were in.
    private func handleRecordingShortcut() {
        switch meetingState {
        case .idle:
            startRecording()
        case .recording, .paused:
            stopRecording()
        case .starting, .stopping:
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
        case .recording, .paused:
            stopRecording()
        case .starting, .stopping:
            break
        }
    }

    // MARK: - Screen recording

    /// Open the per-take screen recorder panel and refresh the display list.
    /// The panel is intentionally not a Settings page: screen and camera are
    /// privacy choices that should be visible at the moment Record is pressed.
    public func prepareScreenRecording() {
        guard meetingState == .idle else { return }
        screenSetupIssue = nil
        screenRecordingRestartRequired = false
        screenRecordingSettingsOpened = false
        refreshScreenRecordingPermissions()
        isScreenRecordingSetupPresented = true
        if defaults.data(forKey: Self.screenRecordingOptionsKey) == nil {
            // The screen flow follows the current meeting-audio choice on its
            // first presentation. Once the person changes it, preserve that
            // choice instead of silently turning Mac audio back on.
            screenRecordingOptions.systemAudioEnabled = systemAudioMode == .enabled
        }
        Task { await refreshScreenDisplays() }
    }

    public func dismissScreenRecordingSetup() {
        guard meetingState == .idle else { return }
        isScreenRecordingSetupPresented = false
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
        guard meetingState == .idle, let meetingStore else { return }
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
            notify(DictationNotice(kind: .warning, message: message))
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
            notify(DictationNotice(kind: .failure, message: L10n.tr("Couldn't start screen recording: %@", String(describing: error.localizedDescription)), reason: .recordingStart))
            return
        }

        let screen = makeScreenRecordingCapture(
            directory,
            options,
            { [weak self] message in
                Task { @MainActor [weak self] in self?.screenRecordingFailed(message) }
            },
            { [weak self] updated in
                guard let self else { return }
                self.screenRecordingOptions = updated
                self.liveRecording?.screenOptions = updated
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
                try await screen.prepare()
                guard let self else { return }
                let capture = self.makeScreenMeetingCapture(
                    directory,
                    options.microphoneEnabled ? self.preferredInputDeviceID : nil,
                    options.microphoneEnabled,
                    options.systemAudioEnabled,
                    screen.audioSink,
                    { [weak self] levels in Task { @MainActor in self?.liveLevels = levels } },
                    { [weak self] segment in Task { @MainActor in self?.segmentReady(segment) } },
                    { [weak self] failure in Task { @MainActor in self?.recordingFailed(failure) } }
                )
                self.meetingCapture = capture
                try await screen.start()
                try await capture.start()
                await MainActor.run {
                    self.liveRecording = metadata
                    self.liveRecording?.screenOptions = options
                    self.liveRecording?.displayName = screen.displayName
                    self.liveDuration = 0
                    self.liveRecordingStartedAt = .now
                    self.meetingState = .recording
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
                    self.meetingState = .idle
                    self.liveCaptureHealth = .notRequested
                    self.liveMicrophoneHealth = .idle
                    self.abandonTranscription()
                    try? FileManager.default.removeItem(at: directory)
                    if let permissionMessage = self.screenPermissionMessage(for: error) {
                        let issue = ScreenRecordingSetupIssue.from(error)
                        self.screenSetupIssue = issue
                        if issue == .screenPermission,
                           self.screenRecordingSettingsOpened {
                            self.screenRecordingRestartRequired = true
                        }
                        self.isScreenRecordingSetupPresented = true
                        self.refreshScreenRecordingPermissions()
                        self.notify(DictationNotice(kind: .warning, message: permissionMessage))
                    } else {
                        self.notify(DictationNotice(kind: .failure, message: L10n.tr("Couldn't start screen recording: %@", String(describing: error.localizedDescription)), reason: .recordingStart))
                    }
                }
            }
        }
    }

    public func setRecordingCameraEnabled(_ enabled: Bool) {
        guard meetingState == .recording || meetingState == .paused, let screen = screenRecordingCapture else { return }
        guard !isCameraChanging, screenRecordingOptions.cameraEnabled != enabled else { return }
        let previous = screenRecordingOptions.cameraEnabled
        isCameraChanging = true
        diagnostics.record(.cameraChanging)
        Task { [weak self] in
            do {
                try await screen.updateCameraEnabled(enabled)
            } catch {
                await MainActor.run {
                    guard let self else { return }
                    self.screenRecordingOptions.cameraEnabled = previous
                    self.notify(DictationNotice(kind: .warning, message: L10n.tr("Couldn't change the camera during this recording.")))
                    self.isCameraChanging = false
                    self.diagnostics.record(.cameraFailed, errorCode: (error as NSError).code)
                }
                return
            }
            await MainActor.run {
                guard let self else { return }
                self.screenRecordingOptions.cameraEnabled = enabled
                self.isCameraChanging = false
                self.diagnostics.record(.cameraChanged)
            }
        }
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
        guard screenCameraPermission == .notDetermined else { return }
        Task { @MainActor [weak self] in
            _ = await Permissions.requestCamera()
            self?.refreshScreenRecordingPermissions()
        }
    }

    public func openScreenRecordingSettings() {
        screenRecordingSettingsOpened = true
        Permissions.openScreenRecordingSettings()
    }

    public func openCameraSettings() {
        Permissions.openCameraSettings()
    }

    public func openMicrophoneSettings() {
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

    private func screenRecordingFailed(_ message: String) {
        diagnostics.record(.recordingFailed)
        guard meetingState == .recording || meetingState == .paused else { return }
        notify(DictationNotice(kind: .warning, message: L10n.tr("Screen recording stopped: %@", String(describing: message))))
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
        case .recording: stopRecording()
        case .starting: pendingRelease = .stopping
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
        guard meetingState == .idle, let meetingStore else { return }
        gameRunner?.interrupt()
        guard microphoneGranted else {
            notify(DictationNotice(kind: .warning, message: L10n.tr("Allow the microphone to record.")))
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
            notify(DictationNotice(kind: .failure, message: L10n.tr("Couldn't start recording: %@", String(describing: error.localizedDescription)), reason: .recordingStart))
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
                Task { @MainActor in self?.segmentReady(segment) }
            },
            { [weak self] failure in
                Task { @MainActor in self?.recordingFailed(failure) }
            }
        )
        meetingCapture = capture
        meetingState = .starting
        showStillRecording(nil)
        recordingCut = nil
        systemAudioStartFailure = nil
        microphoneStartFailure = nil
        lastAnnouncedHealth = nil
        lastAnnouncedMicrophoneHealth = nil
        lastProbeAt = .now
        silentSystemProbeAt = nil
        liveCaptureHealth = includingSystemAudio ? .verifying : .notRequested
        liveMicrophoneHealth = .verifying
        beginTranscription(for: metadata.id, directory: directory, filterSolo: solo && isVoiceLockActive)
        Task { [weak self] in
            do {
                try await capture.start()
                await MainActor.run {
                    guard let self else { return }
                    self.liveRecording = metadata
                    self.liveDuration = 0
                    self.liveRecordingStartedAt = .now
                    self.meetingState = .recording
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
                    self.meetingState = .idle
                    self.liveCaptureHealth = .notRequested
                    self.liveMicrophoneHealth = .idle
                    self.abandonTranscription()
                    // Nothing was recorded: the directory prepared for it is
                    // not a recording anyone wants back.
                    try? FileManager.default.removeItem(at: directory)
                    self.notify(DictationNotice(kind: .failure, message: Self.recordingStartFailureMessage(error), reason: .recordingStart))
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
        if let cutFrames { recordingCut = (live.id, cutFrames) }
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
                    self.announcer.announce(L10n.mac("Saved in Ramble."), urgent: false)
                } catch {
                    self.notify(DictationNotice(
                        kind: .failure,
                        message: L10n.tr("The recording ended but couldn't be filed: %@", String(describing: error.localizedDescription)),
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
                if self.terminationPending {
                    self.terminationPending = false
                    NSApplication.shared.reply(toApplicationShouldTerminate: true)
                }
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
                metadata.screenOptions = await MainActor.run { self?.screenRecordingOptions }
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
                        message: L10n.tr("The recording ended but couldn't be filed: %@", String(describing: error.localizedDescription)),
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
                if self.terminationPending {
                    self.terminationPending = false
                    NSApplication.shared.reply(toApplicationShouldTerminate: true)
                }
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
                    self?.notify(DictationNotice(kind: .failure, message: L10n.tr("Couldn't pause the recording."), reason: .recordingPause))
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
                    try await screen.resume()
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
                    self?.notify(DictationNotice(kind: .failure, message: Self.recordingStartFailureMessage(error), reason: .recordingResume))
                }
            }
        }
    }

    /// Whether ⌘Q has to wait. A recording that is only starting or only
    /// stopping is left to the launch-time recovery: the file is on disk
    /// either way.
    public var isRecordingInProgress: Bool {
        meetingState == .recording || meetingState == .paused
    }

    /// Called by the app delegate after the person chose to stop and quit;
    /// the reply to AppKit is sent when the recording has been filed.
    public func stopRecordingBeforeTermination() {
        terminationPending = true
        stopRecording()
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
                message = L10n.mac("Couldn't add “%@” to history.", name)
            }
            self?.notify(DictationNotice(kind: .failure, message: message, reason: .recordingImport))
        }
        self.importer = importer
        // Whatever a quit interrupted. It waits here until its model is ready.
        importer.resume(recordings)
    }

    /// Whether the words of a recording are being written now, or will be when
    /// its turn comes. Until then nothing else may change them: it would be
    /// written over.
    func areWordsComing(for id: UUID) -> Bool {
        id == transcribingRecordingID || RecordingsPlaceholder.importing(id, activity: importActivity) != nil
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
        if let id = transcribingRecordingID, gone.contains(id) { abandonTranscription() }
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
        id == transcribingRecordingID ? liveTranscript : (loadedTranscripts[id] ?? [])
    }

    public func loadTranscript(_ id: UUID) {
        // A file being transcribed is shown from memory, piece by piece.
        guard id != transcribingRecordingID, id != importActivity.transcribing, let meetingStore else { return }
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
        return MeetingTranscriptFormatter.plainText(
            utterances,
            speakers: !(recording?.isImported ?? false),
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
            notify(DictationNotice(kind: .failure, message: L10n.tr("Couldn't copy for AI agent."), reason: .clipboard))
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
        notify(DictationNotice(kind: .info, message: L10n.mac("It is no longer in Ramble.")))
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
        recoveredText = trimmed
        do {
            try HostOnlyPasteboard().copyHostOnly(trimmed)
            let chord = lastTakeShortcut?.displayString ?? KeyCombination.controlCommandV.displayString
            notify(DictationNotice(
                kind: .info,
                message: L10n.tr("Dictation received from iPhone and copied. Press %@ to paste.", chord)
            ))
        } catch {
            notify(DictationNotice(
                kind: .info,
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
                message: L10n.tr("Finish setup before editing selected text by voice.")
            ))
            return
        }
        guard intelligence.isAvailable else {
            notify(DictationNotice(
                kind: .warning,
                message: L10n.tr("On-device Apple Intelligence is not available on this Mac.")
            ))
            return
        }
        guard let selected = focusedFieldReader.selectedText(), !selected.isEmpty else {
            let chord = editSelectionShortcut?.displayString ?? KeyCombination.controlCommandE.displayString
            notify(DictationNotice(
                kind: .info,
                message: L10n.tr("Select text first, then press %@ and say how to edit it.", chord)
            ))
            return
        }
        let intelligence = self.intelligence
        isEditingSelection = true
        controller?.transformBeforeInsert = { [weak self] instruction, _ in
            (self?.overlay as? any LivePreviewPresenting)?.setLivePreview(L10n.tr("Editing selection on this Mac"))
            return try await intelligence.rewrite(text: selected, instruction: instruction)
        }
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
        guard let queue = transcriptionQueue else { return }
        isTranscriptionPaused = false
        Task { await queue.resume() }
    }

    /// A piece of a voice note Voice Lock had to compare and could not.
    private struct VoiceNotCompared: Error {}

    private func markPieceNotCompared() { hasPiecesNobodyCompared = true }

    private func beginTranscription(for id: UUID, directory: URL, filterSolo: Bool = false) {
        guard let meetingStore else { return }
        closedUtterances = []
        utteranceAssembler = MeetingUtteranceAssembler()
        liveTranscript = []
        transcriptBacklogSeconds = 0
        isTranscriptionPaused = false
        hasPiecesNobodyCompared = false
        transcriptWriteFailureReported = false
        transcribingRecordingID = id
        let incompleteAudio = directory.appending(path: MeetingWriter.audioFileName, directoryHint: .notDirectory)
        let transcriber = self.transcriber
        // Fillers go, as in dictation; "scratch that" stays, because in a
        // meeting it is something a person said about their own words.
        let pipeline = makePipeline(spokenCorrections: false)
        let arbiter = engineArbiter
        transcriptionQueue = MeetingTranscriptionQueue(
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
            decode: { [weak self] samples in
                guard let transcriber else { throw ASREngineError.modelsNotLoaded }
                let result = try await transcriber.transcribe(
                    samples: samples,
                    shouldYield: { arbiter.isDictationActiveNow }
                )
                if filterSolo {
                    guard let self else { return "" }
                    // Switched off while the note runs: from here on everyone
                    // is written.
                    guard await self.isVoiceLockActive else { return pipeline.run(result.text).output.text }
                    let decision = await self.evaluateVoiceLockWordsForCurrentTake(
                        words: result.words, samplesProvider: { samples }
                    )
                    switch decision {
                    case .passThrough(.speakerMatched): break
                    case let .keepSubset(indices):
                        let words = indices.compactMap { result.words.indices.contains($0) ? result.words[$0].text : nil }
                        return pipeline.run(words.joined(separator: " ")).output.text
                    case .unavailable, .passThrough(.similarityUnavailable):
                        await self.markPieceNotCompared()
                        throw VoiceNotCompared()
                    case .suppressAll, .passThrough: return ""
                    }
                }
                // The same dictionary and typography as dictation; the
                // trailing command a dictation may end with is not a thing a
                // meeting says.
                return pipeline.run(result.text).output.text
            },
            awaitTurn: { await arbiter.awaitMeetingTurn() },
            emit: { [weak self] segment, outcome in
                await MainActor.run { self?.segmentDecoded(segment, outcome) }
            },
            shouldRetry: { error in
                if let asr = error as? ASREngineError {
                    return asr == .cancelled || asr == .modelsNotLoaded
                }
                return error is CancellationError
            }
        )
        // The engine is wanted now and stays until this is done.
        shouldStayUnloadedUntilUse = false
        prepareEngineIfIdleAndCold()
        rescheduleIdleUnload()
    }

    private func abandonTranscription() {
        transcriptionQueue = nil
        transcribingRecordingID = nil
        liveTranscript = []
        transcriptBacklogSeconds = 0
        isTranscriptionPaused = false
        rescheduleIdleUnload()
    }

    private func isPastCut(_ segment: MeetingSegmentRef) -> Bool {
        guard let cut = recordingCut, cut.id == transcribingRecordingID else { return false }
        return segment.startFrame >= cut.frames
    }

    private func segmentReady(_ segment: MeetingSegmentRef) {
        guard let queue = transcriptionQueue, !isPastCut(segment) else { return }
        transcriptBacklogSeconds += Double(segment.frameCount) / Double(MeetingWriter.sampleRate)
        Task { await queue.submit(segment) }
    }

    private func segmentDecoded(_ segment: MeetingSegmentRef, _ outcome: MeetingTranscriptionQueue.Outcome) {
        let rate = Double(MeetingWriter.sampleRate)
        transcriptBacklogSeconds = max(0, transcriptBacklogSeconds - Double(segment.frameCount) / rate)
        guard !isPastCut(segment) else { return }
        let start = Double(segment.startFrame) / rate
        let end = Double(segment.endFrame) / rate
        let piece: MeetingUtteranceAssembler.Segment
        switch outcome {
        case let .decoded(text):
            piece = .init(channel: segment.channel, start: start, end: end, text: text)
        case .failed:
            piece = .init(channel: segment.channel, start: start, end: end, text: "", isFailed: true)
        }
        closedUtterances += utteranceAssembler.append(piece)
        publishLiveTranscript()
        if let queue = transcriptionQueue {
            Task { [weak self] in
                let paused = await queue.isPaused
                await MainActor.run { self?.isTranscriptionPaused = paused }
            }
        }
    }

    private func publishLiveTranscript() {
        liveTranscript = closedUtterances + (utteranceAssembler.pending.map { [$0] } ?? [])
        guard let id = transcribingRecordingID, let meetingStore else { return }
        do {
            try meetingStore.write(
                MeetingTranscript(utterances: liveTranscript),
                for: id,
                incomplete: !meetingStore.isPublished(id)
            )
        } catch {
            // Text that cannot be written is text that would be lost at quit.
            // Said once; the audio is still being recorded regardless.
            guard !transcriptWriteFailureReported else { return }
            transcriptWriteFailureReported = true
            notify(DictationNotice(kind: .warning, message: L10n.tr("The transcript can't be saved. The recording continues.")))
        }
    }

    /// After the recording is filed: let the backlog drain, close the last
    /// paragraph, and say on disk how it went.
    private func finishTranscription(for id: UUID) {
        guard let queue = transcriptionQueue, let meetingStore else { return }
        Task { [weak self] in
            await queue.drain()
            var paused = await queue.isPaused
            guard let self, self.transcribingRecordingID == id else { return }
            // Not whole: its sound stays, and the person can have everyone in
            // it written once Voice Lock is off (`canTranscribeAgain`).
            paused = paused || self.hasPiecesNobodyCompared
            self.closedUtterances += self.utteranceAssembler.flush()
            self.publishLiveTranscript()
            if var metadata = meetingStore.metadata(for: id) {
                metadata.transcriptionState = paused ? .partial : .complete
                try? meetingStore.write(metadata)
            }
            self.transcriptionQueue = nil
            self.transcribingRecordingID = nil
            self.isTranscriptionPaused = false
            self.transcriptBacklogSeconds = 0
            self.evaluateVoiceUpgradeOffer()
            self.reloadRecordings()
            self.indexRecordingInSpotlight(id)
            if !paused {
                self.notifyRecordingCompleted(id)
                await self.compactAudioIfPossible(for: id, store: meetingStore)
                self.reloadRecordings()
            }
            self.rescheduleIdleUnload()
        }
    }

    /// Announces a finished local recording on this Mac only (zero network),
    /// so local AI bridges or automations can react immediately without polling.
    private func notifyRecordingCompleted(_ id: UUID) {
        meetingStore?.markCompleted(id)
        let name = Notification.Name(LocalNotice.recordingCompleted)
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
                ? L10n.tr("Your microphone isn't being captured (%@). The other side is still being recorded.", String(describing: Self.describe(reason)))
                : L10n.tr("The microphone stopped (%@).", String(describing: Self.describe(reason)))
            notify(DictationNotice(kind: .warning, message: message))
        case let .systemAudio(reason):
            systemAudioStartFailure = Self.describe(reason)
            notify(DictationNotice(
                kind: .warning,
                message: L10n.tr("The other side isn't being recorded (%@). Only your microphone is.", String(describing: Self.describe(reason)))
            ))
        case .notIdle, .notRecording, .cannotCreateDirectory:
            notify(DictationNotice(kind: .failure, message: L10n.tr("Recording failed: %@", String(describing: failure)), reason: .recordingFailed))
        }
    }

    private static func describe(_ reason: MeetingSourceFailure) -> String {
        switch reason {
        case let .unavailable(message), let .startFailed(message), let .conversionFailed(message):
            return message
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
            return L10n.tr("Couldn't record the other side: %@.", String(describing: describe(reason)))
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
                message: L10n.tr("Recording stopped: this Mac ran out of space. Everything up to that moment was kept.")
            )
        case .writeFailed:
            return DictationNotice(
                kind: .warning,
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
        let nextMicrophone = MicrophoneHealth.make(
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
        let reader = permissions
        Self.permissionQueue.async { [weak self, awaitingGameGrant = gamePermissionTask != nil && !microphoneGranted] in
            let accessibility = reader.accessibilityGranted
            let microphone = reader.microphoneGranted
            let refused = !microphone && reader.microphoneRefused
            Task { @MainActor [weak self] in
                guard let self else { return }
                // A grant can land between the two microphone reads. Confirm a loss before ending the take.
                if awaitingGameGrant, !microphone, microphoneGranted {
                    pollPermissions()
                    return
                }
                applyPermissionSnapshot(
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
                        message: L10n.tr("Dictation is off: grant %@ in System Settings.", String(describing: missingAccess))
                    )
                )
            }
        } else if previousAccessibility, !accessibility {
            endNextTakeWithoutItsKey()
            if dictationState == .preparing || dictationState == .listening {
                controller?.preserveActiveRecording(
                    reason: L10n.tr("Accessibility access was revoked. Dictation stopped; open System Settings.")
                )
            } else {
                notify(
                    DictationNotice(
                        kind: .failure,
                        message: L10n.tr("Accessibility access was revoked. Open System Settings."),
                        reason: .accessibilityRevoked
                    )
                )
            }
        } else if previousMicrophone, !microphone {
            endNextTakeWithoutItsKey()
            if dictationState == .preparing || dictationState == .listening {
                controller?.preserveActiveRecording(
                    reason: L10n.tr("Microphone access was revoked. Dictation stopped; open System Settings.")
                )
            } else {
                notify(
                    DictationNotice(
                        kind: .failure,
                        message: L10n.tr("Microphone access was revoked. The app may need a relaunch."),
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
                activateApplication()
            } else {
                openMicrophoneSettingsPane()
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
    private var isRecognitionInProgress: Bool {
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
                isDiarizationStoreBusy = false
                latestSpeaker = await diarizationStore.currentState()
                diarizationModelState = latestSpeaker
                if latestSpeaker.isReady {
                    await speakerDiarizer.unload()
                    warmVoiceLockModelIfNeeded()
                }
            }

            if (!mainLatest.isReady || engineRejectedModels), !installCancelRequested {
                let speakerOffset: Int64 = needsSpeaker ? self.diarizationModelBytes : 0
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
        let finalSpeaker = await diarizationStore.currentState()
        diarizationModelState = finalSpeaker
        isDiarizationStoreBusy = false
        isInstalling = false
        if finalSpeaker.isReady {
            await speakerDiarizer.unload()
        }
        publishRemainingDownload(main: mainLatest, speaker: finalSpeaker)
        // "Your voice" may have been switched while this download ran.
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
            }
            diarizationModelState = await diarizationStore.currentState()
            isDiarizationStoreBusy = false
            if voiceLockEnabled {
                warmVoiceLockModelIfNeeded()
            }
        }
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
            notify(DictationNotice(
                kind: .info,
                message: L10n.mac("Ramble needs its speech model first. It is in Settings.")
            ))
            return
        }
        guard let store = meetingStore,
              let metadata = store.metadata(for: id),
              store.transcript(for: id)?.utterances.isEmpty == false,
              let audioURL = store.audioURL(for: id) else { return }

        let isDualChannelMeeting = metadata.isMeeting && !metadata.isImported && store.rawAudioURL(for: id) != nil
        let rawWAV = store.rawAudioURL(for: id)
        let channelLayout = metadata.channelLayout
        let diarizer = speakerDiarizer

        diarizingRecordingID = id
        Task { [weak self] in
            defer {
                self?.diarizingRecordingID = nil
                Task { await diarizer.releaseRecordingModels() }
            }
            do {
                let samples: [Float]
                let channelsToDiarize: Set<MeetingChannel>
                if isDualChannelMeeting, let rawWAV {
                    let reader = MeetingPCMWindowReader(url: rawWAV, channelLayout: channelLayout)
                    let fileBytes = (try? FileManager.default.attributesOfItem(atPath: rawWAV.path)[.size] as? Int) ?? 0
                    let frameCount = max(0, (fileBytes - MeetingPCMWindowReader.headerBytes) / (channelLayout.count * 2))
                    if frameCount > 0 {
                        samples = try reader.read(channel: .system, startFrame: 0, frameCount: frameCount)
                        channelsToDiarize = [.system]
                    } else {
                        samples = try AudioFileReader().samples(from: audioURL)
                        channelsToDiarize = [.microphone, .system]
                    }
                } else {
                    samples = try AudioFileReader().samples(from: audioURL)
                    channelsToDiarize = [.microphone, .system]
                }

                let result = try await diarizer.diarize(samples: samples, modelDirectory: modelDir)
                try self?.keepVoices(result, of: id, in: channelsToDiarize)
            } catch {
                self?.notify(DictationNotice(
                    kind: .failure,
                    message: L10n.tr("Couldn't identify speakers: %@", error.localizedDescription)
                ))
            }
        }
    }

    /// Writes into a recording who said what.
    ///
    /// Telling the voices apart takes a while. A word may have been put right
    /// meanwhile, so the transcript is read here, and its words stay as they
    /// are now: each gets the voice that was heard at its time.
    func keepVoices(_ result: DiarizationResult, of id: UUID, in channels: Set<MeetingChannel>) throws {
        guard let store = meetingStore, var metadata = store.metadata(for: id),
              var transcript = store.transcript(for: id) else { return }
        transcript.utterances = SpeakerClustering.assignSpeakers(
            to: transcript.utterances, segments: result.segments, channelsToDiarize: channels
        )
        try store.write(transcript, for: id)

        let matched = SpeakerClustering.matchVoiceprints(centroids: result.centroids, voiceprints: voiceprints)
        for (speakerID, name) in matched where metadata.speakerNames[speakerID] == nil {
            metadata.speakerNames[speakerID] = name
        }
        metadata.speakerEmbeddings = result.centroids
        try store.write(metadata)

        recordings = store.list()
        loadedTranscripts[id] = transcript.utterances
        indexRecordingInSpotlight(id)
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

    /// Removes all locally learned Voice Lock profiles in one click.
    public func resetVoiceLockProfile() {
        gameRunner?.leave()
        gameRunner = nil
        stopVoiceLockTeaching()
        forgetLesson()
        voiceLockEnabled = false
        invalidateVoiceLockEnrollment()
        try? voiceLockStore?.clear()
        voiceLockProfiles = [:]
        voiceLockProfile = nil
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
              !visit.withVoice.isEmpty, lessonSound == lesson
        else { return }
        cafeVisit = visit
    }

    /// Both texts of one lesson. `nil` where there is no voice to follow.
    func cafe(around lesson: [Float]) async -> CafeVisit? {
        let language = L10n.shared.language
        let mix = await Task.detached(priority: .userInitiated) {
            VoiceInACafe.mix(lesson: lesson, cafe: CafeSound.recording(for: language))
        }.value
        if !isEngineReady { await warmUpEngine() }
        guard let mix, let transcriber, isEngineReady, transcriber.hasSpeakerConditioning,
              let voice = await prepareSpeakerConditioningForCurrentTake(samples: mix)
        else { return nil }
        let pipeline = makePipeline(for: ApplicationCategory.unknown)
        func write(_ voice: SpeakerConditioning?) async -> String? {
            let heard = try? await transcriber.transcribeTimed(
                samples: mix, speakerConditioning: voice, marks: true, shouldYield: { false }
            )
            return heard.map { pipeline.run($0.text).output.text }
        }
        guard let own = await write(voice), let all = await write(nil) else { return nil }
        return CafeVisit(withVoice: own, without: all, sound: mix)
    }

    /// The page of the lesson is left, or the voice is taught anew or deleted.
    func forgetLesson() {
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

    /// The runner for "Reed aloud", present only while a door may be shown.
    var game: GameRunner? {
        let language = L10n.shared.language
        guard canPlayGame else {
            if let existing = gameRunner {
                existing.leave()
                gameRunner = nil
            }
            return nil
        }
        if let existing = gameRunner, existing.language == language {
            return existing
        }
        gameRunner?.leave()
        nonisolated(unsafe) let defaults = self.defaults
        let inputDevice = self.inputDevice
        let protectedInputDevice = self.protectedInputDevice
        let activeInputDeviceUID = self.activeInputDeviceUID
        let microphoneFactory = self.makeGameMicrophone
        let runner = GameRunner(
            language: language,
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
        controller?.begin(
            handsFree: press.handsFree, isEnabled: isDictationReady,
            isModelReady: modelState.isReady, destination: { press.target }
        )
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

    /// Learns the voice from the dictations this Mac already keeps, so that
    /// nobody has to read aloud. Runs only once the person has asked for Voice
    /// Lock, and changes nothing where the dictations do not agree on one voice:
    /// then the line is there to be read. Pressing Start ends it.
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
        voiceLockTeachingTask = Task(priority: .userInitiated) { @MainActor [weak self] in
            // Not a task of its own, so that ending this one ends the reading.
            let takes = await Self.takes(of: sounds, gate: gate, voiceOf: voiceOf)
            // Start was pressed, or the page is closed.
            guard !Task.isCancelled, let self else { return }
            self.voiceLockTeachingTask = nil
            guard !self.knowsVoice,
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
            guard gate.isCleanEnrollmentCandidate(stats: stats), let voice = await voiceOf(start) else { continue }
            takes.append(OwnerVoiceTake(embedding: voice, stats: stats))
        }
        return takes
    }

    /// The newest dictations with sound. One that Voice Lock cut words out of
    /// had somebody else in it.
    func soundsOfTheOwner() -> [URL] {
        guard let historyStore else { return [] }
        return Array(
            history.lazy
                .filter { !$0.text.isEmpty && $0.voiceLockDeviceKey == nil }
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
                self.voiceLockEnabled = true
                self.voiceLockTeachingState = .completed
                return
            }
            let deviceUID = self.activeInputDeviceUID(self.preferredInputDeviceID)
            // A kept voice that cannot be read stays until the new one is whole.
            let fresh = fresh || self.voiceLockStore?.isUnreadable == true
            var taught = fresh ? nil : self.voiceLockProfiles[VoiceLockProfileStore.deviceKey(for: deviceUID)]

            let required = self.voiceLockGate.requiredEnrolledSeconds
            var enrolled = taught?.enrolledSeconds ?? 0
            var promptIndex = 0
            var feedback: VoiceLockTeachingFeedback?

            let ring = VoiceLockTeachingRing()
            let source = MicrophoneAudioSource(preferredInputDeviceID: self.preferredInputDeviceID)
            do {
                try source.start(
                    onBlock: { block in ring.append(block.samples) },
                    onFailure: { _ in }
                )
            } catch {
                self.voiceLockTeachingState = .listening(
                    enrolledSeconds: enrolled,
                    requiredSeconds: required,
                    level: 0,
                    promptIndex: promptIndex,
                    feedback: .microphoneMissing
                )
                return
            }
            self.voiceLockTeachingSource = source
            defer {
                source.stop()
                if self.voiceLockTeachingSource === source {
                    self.voiceLockTeachingSource = nil
                }
            }

            var lastVoicedAt = Date()
            var piece = VoiceLockLessonPiece()
            // What counted, for the café.
            var read: [Float] = []

            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(60))
                guard !Task.isCancelled else { break }

                let level = ring.level()
                if level > 0.08 {
                    lastVoicedAt = Date()
                    if feedback == .silence { feedback = nil }
                } else if Date().timeIntervalSince(lastVoicedAt) >= 6.0 {
                    feedback = .silence
                    ring.clear()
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
                let stats = await Task.detached(priority: .userInitiated) {
                    VoiceLockGate.analyzeAudio(samples: chunk)
                }.value
                guard !Task.isCancelled else { break }

                if let rejection = gate.diagnoseEnrollmentCandidate(stats: stats) {
                    switch rejection {
                    case .tooShort:
                        // A breath between two lines: what was said before it
                        // still counts.
                        if piece.isKeptWithTooLittleVoice() { ring.putBack(chunk) }
                        continue
                    case .tooQuiet: feedback = .tooQuiet
                    case .tooNoisy: feedback = .tooNoisy
                    case .anotherVoice: feedback = .anotherVoice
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
                    let ready = updated.isReady(requiredSeconds: required)
                    if ready || !fresh, !self.saveVoice(updated) {
                        self.voiceLockTeachingState = .listening(
                            enrolledSeconds: enrolled,
                            requiredSeconds: required,
                            level: 0,
                            promptIndex: promptIndex,
                            feedback: .notSaved
                        )
                        return
                    }
                    taught = updated
                    enrolled = updated.enrolledSeconds
                    read += chunk
                    feedback = nil
                    promptIndex = (promptIndex + 1) % 4
                    if ready {
                        self.voiceLockEnabled = true
                        self.lessonSound = read
                        self.voiceLockTeachingState = .completed
                        return
                    }
                case let .failure(reason):
                    switch reason {
                    case .tooShort: break
                    case .tooQuiet: feedback = .tooQuiet
                    case .tooNoisy: feedback = .tooNoisy
                    case .anotherVoice: feedback = .anotherVoice
                    }
                }
            }
        }
    }

    /// A voice that is taught to the end is the only one. Until then its
    /// beginning is kept beside whatever else there is. What is not on the disk
    /// is not known: it would be gone after a restart, with the lock still on.
    @discardableResult
    private func saveVoice(_ profile: VoiceLockProfile) -> Bool {
        let key = VoiceLockProfileStore.deviceKey(for: profile.enrolledDeviceUID)
        do {
            if profile.isReady(requiredSeconds: voiceLockGate.requiredEnrolledSeconds) {
                try voiceLockStore?.replaceAll(with: profile)
                voiceLockProfiles = [key: profile]
            } else {
                try voiceLockStore?.save(profile)
                voiceLockProfiles[key] = profile
            }
        } catch {
            return false
        }
        voiceLockProfile = profile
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
    /// they are not to be seen. The engine is then asked for nothing more than
    /// the take needs.
    private func liveWordsSource(heardBy quietTake: QuietTake) -> LiveWords.Source? {
        guard let transcriber, showsLivePreview, livePreviewCover == nil else { return nil }
        return LiveWords.Source(looks: LiveWordsPace.current) { samples in
            try await transcriber.transcribeTimed(
                samples: quietTake.raisedForALook(samples),
                speakerConditioning: nil,
                marks: false,
                shouldYield: { false }
            )
        }
    }

    private func beginVoiceLockCapture() {
        voiceLockTakeGeneration = voiceLockEnabled ? voiceLockResetGeneration : nil
        voiceLockTakeDeviceKey = nil
    }

    private func noteVoiceLockMicrophone() {
        guard voiceLockEnabled, voiceLockTakeDeviceKey == nil else { return }
        voiceLockTakeDeviceKey = VoiceLockProfileStore.deviceKey(for: activeInputDeviceUID(preferredInputDeviceID))
    }

    private func invalidateVoiceLockEnrollment() {
        voiceLockResetGeneration &+= 1
        voiceLockEnrollmentTask?.cancel()
        voiceLockEnrollmentTask = nil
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

    private func prepareSpeakerConditioningForCurrentTake(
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
        guard let profile = voiceLockProfiles[key],
              profile.isReady(requiredSeconds: voiceLockGate.requiredEnrolledSeconds),
              profile.enrolledDeviceUID == deviceUID else {
            return nil
        }
        let diarizer = speakerDiarizer
        return await diarizer.speakerConditioning(
            samples: samples,
            profile: profile,
            modelDirectory: modelDir
        )
    }

    private func evaluateVoiceLockWordsForCurrentTake(
        words: [ASRResult.Word],
        samplesProvider: @Sendable () async -> [Float]?
    ) async -> VoiceLockWordFilterResult {
        // Opt-in only: zero overhead when disabled.
        guard voiceLockEnabled else { return .passThrough(.profileNotReady) }
        // Fail-open when optional 14 MB speaker model is not installed yet.
        guard diarizationModelState.isReady, let modelDir = diarizationModelDirectory else {
            return .passThrough(.similarityUnavailable)
        }
        let generation = voiceLockTakeGeneration
        guard let audio = await samplesProvider(), !audio.isEmpty else {
            return .passThrough(.similarityUnavailable)
        }

        let deviceUID = activeInputDeviceUID(preferredInputDeviceID)
        let gate = voiceLockGate

        let stats = await Task.detached(priority: .userInitiated) {
            VoiceLockGate.analyzeAudio(samples: audio)
        }.value

        guard let profile = VoiceLockReference.choose(
            from: voiceLockProfiles, key: VoiceLockProfileStore.deviceKey(for: deviceUID),
            requiredSeconds: gate.requiredEnrolledSeconds
        ) else {
            // No voice is known yet: the first clean takes teach it.
            if voiceLockEnabled, let generation, generation == voiceLockResetGeneration,
               gate.isCleanEnrollmentCandidate(stats: stats) {
                scheduleBackgroundVoiceLockEnrollment(
                    audio: audio, stats: stats, deviceUID: deviceUID, modelDirectory: modelDir, generation: generation
                )
            }
            return .passThrough(.profileNotReady)
        }
        // The voice is compared on the terms of the microphone that taught it.
        if gate.precheckFailOpen(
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
        if !words.isEmpty,
           let scanned = await diarizer.voiceScan(
               samples: audio,
               against: known.embedding,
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
            against: known.embedding,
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

    func scheduleBackgroundVoiceLockEnrollment(
        audio: [Float],
        stats: VoiceLockAudioStats,
        deviceUID: String?,
        modelDirectory: URL,
        generation: UInt64
    ) {
        let previousTask = voiceLockEnrollmentTask
        let diarizer = speakerDiarizer
        let gate = voiceLockGate

        voiceLockEnrollmentTask = Task { [weak self] in
            await previousTask?.value
            guard !Task.isCancelled else { return }
            let embedding = await diarizer.voiceEmbedding(
                samples: audio,
                modelDirectory: modelDirectory
            )
            guard !Task.isCancelled, let embedding else { return }
            await MainActor.run { [weak self] in
                guard let self,
                      self.voiceLockEnabled, !self.knowsVoice, self.voiceLockStore?.isUnreadable != true,
                      self.voiceLockResetGeneration == generation else { return }
                guard let updated = gate.enroll(
                    profile: self.voiceLockProfiles[VoiceLockProfileStore.deviceKey(for: deviceUID)],
                    embedding: embedding,
                    stats: stats,
                    activeDeviceUID: deviceUID
                ) else { return }
                self.saveVoice(updated)
            }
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
        let task = Task { @MainActor [weak self] in
            guard let self else { return EngineWarmupOutcome.skipped }
            return await self.performEngineWarmup()
        }
        engineWarmupTask = task
        let outcome = await task.value
        if engineWarmupTaskRevision == revision {
            engineWarmupTask = nil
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
        if engineWarmupRetryTask == nil {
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
                        message: L10n.tr("The model didn't load. An explicit repair will redownload ")
                            + L10n.tr("%@ MB.", String(describing: remainingDownloadMegabytes)),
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

    /// Peak level from the microphone — feeds the waveform in the panel.
    ///
    /// There is deliberately no "no sound detected" watcher here: pausing to
    /// think before a phrase is normal speech, not an error, and a hint built
    /// on a two-second timer fired on every such pause. A dead input is still
    /// honestly visible — by the flat waveform during recording and by the
    /// final "Nothing was recognized" at the end.
    func registerInputLevel(_ peak: Float, at now: ContinuousClock.Instant = .now) {
        (overlay as? RecordingFeedbackPresenting)?.updateInputLevel(peak)

        // Only hands-free, and only while actually listening (not paused). A held key
        // means the person has not finished; a paused ramble is deliberately waiting
        // for Spacebar resume and must not be ended by silence.
        guard stopsOnSilence, isHandsFreeActive, !isRamblePaused, dictationState == .listening else {
            silence.reset()
            return
        }
        if silence.observe(peak: peak, at: now) {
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
                    message: L10n.tr("Could not update the login item: %@", String(describing: error.localizedDescription))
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
    /// paragraph breaks; terminals get verbatim text and may honour a spoken
    /// "Send it."; an unknown app is treated as verbatim. Meetings have no app:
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
                allowPressReturnCommand: category == .terminal,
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
            target: target,
            category: category,
            toneProfile: toneProfile,
            repoSnapshot: activeRepoContext,
            formatShellIdioms: !RetiredSwitch.formatSpokenShellIdioms.isOff(in: defaults),
            sendItPolicy: sendItPolicy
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
            addReplacement(spoken: proposal.spoken, written: proposal.written)
        }
        if !proposals.isEmpty {
            notify(
                DictationNotice(
                    kind: .info,
                    message: proposals.count == 1
                        ? L10n.tr("Learned 1 replacement from your edit.")
                        : L10n.tr("Learned %@ replacements from your edit.", String(describing: proposals.count))
                )
            )
        }
        return proposals.count
    }

    public func addReplacement(spoken: String, written: String) {
        let spoken = spoken.trimmingCharacters(in: .whitespaces)
        let written = written.trimmingCharacters(in: .whitespaces)
        guard !spoken.isEmpty, !written.isEmpty else { return }
        updateReplacements(replacements + [DictionaryReplacement(spoken: spoken, written: written)])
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
                        message: L10n.tr("Voice snippets weren't saved: %@", String(describing: error.localizedDescription)),
                        reason: .dictionary
                    )
                )
                return
            }
            snippets = updated
            devices?.touched()
            return
        }
        notify(DictationNotice(kind: .warning, message: problem.message))
    }

    /// Merge a dictionary file (replacements and optional voice snippets).
    ///
    /// Imports never destroy: existing entries are edited in place when the
    /// file knows the same phrase, everything else is appended. The outcome is
    /// always named — including "nothing changed".
    public func importDictionary(from data: Data) {
        guard dictionaryProblem == nil else {
            notify(DictationNotice(kind: .warning, message: dictionaryProblem?.message ?? ""))
            return
        }
        let bundle: DictionaryTransfer.BundleContent
        do {
            bundle = try DictionaryTransfer.readBundle(data)
        } catch {
            notify(
                DictationNotice(
                    kind: .failure,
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
        let mergedWords = DictionaryTransfer.merge(existing: replacements, imported: bundle.replacements)
        let mergedSnippets = DictionaryTransfer.mergeSnippets(existing: snippets, imported: bundle.snippets)
        let totalAdded = mergedWords.added + mergedSnippets.added
        let totalUpdated = mergedWords.updated + mergedSnippets.updated
        guard totalAdded > 0 || totalUpdated > 0 else {
            notify(
                DictationNotice(
                    kind: .info,
                    message: L10n.tr("Nothing to import. Every phrase in the file is already in the dictionary.")
                )
            )
            return
        }
        if mergedWords.added > 0 || mergedWords.updated > 0 {
            updateReplacements(mergedWords.replacements)
            guard replacements == mergedWords.replacements else { return }
        }
        if (mergedSnippets.added > 0 || mergedSnippets.updated > 0), snippetsProblem == nil {
            updateSnippets(mergedSnippets.snippets)
        }
        notify(
            DictationNotice(
                kind: .info,
                message: importSummary(added: totalAdded, updated: totalUpdated)
            )
        )
    }

    /// The file dialogs live in the view; their failures surface through the
    /// same channel as every other notice.
    public func reportDictionaryFileProblem(_ message: String) {
        notify(DictationNotice(kind: .failure, message: message, reason: .dictionary))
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

        notify(DictationNotice(kind: .warning, message: problem.message))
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
private final class VoiceLockTeachingRing: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [Float] = []
    private var currentLevel: Float = 0

    func append(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        var sumSq: Float = 0
        for s in samples { sumSq += s * s }
        let rms = sqrt(sumSq / Float(samples.count))
        let scaled = min(1, max(0, rms * 5.2))
        lock.withLock {
            pending.append(contentsOf: samples)
            currentLevel = scaled
        }
    }

    func level() -> Float {
        lock.withLock { currentLevel }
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

    func clear() {
        lock.withLock { pending.removeAll(keepingCapacity: true) }
    }
}
