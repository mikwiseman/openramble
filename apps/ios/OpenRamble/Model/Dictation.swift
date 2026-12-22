import AVFoundation
import DictationCore
import Foundation
import LocalASR
import Observation
import OpenRambleKit
import UIKit

/// Recording a take and turning it into words.
///
/// One take records at a time; any number can be written behind it, one after
/// another. A take is in the store from the moment recording starts, so the
/// app being ended mid-sentence leaves its audio behind to be written on the
/// next launch rather than losing it.
///
/// While a take records, `LiveWriting` hears the same audio and puts the words
/// on the page as they are spoken, so when the take stops most of it is
/// already written.
@MainActor
@Observable
final class Dictation {
    enum Phase: Equatable {
        case idle
        case starting
        case recording(since: Date)
        case paused(elapsed: TimeInterval)
    }

    enum Notice: Hashable {
        case copied
        case microphoneDenied
        case discardUndo
        case message(String)
        /// "Still recording?" with Keep going and Stop.
        case stillRecording
        /// A take that stopped itself after a silence; Continue goes on.
        case quietStop(Take.ID)
    }

    private(set) var phase: Phase = .idle
    /// The voice's loudness, newest last, sampled twenty times a second.
    private(set) var levels: [Float] = Array(repeating: 0, count: Dictation.levelCount)
    /// Takes whose words are being written right now.
    private(set) var writing: Set<Take.ID> = []
    /// Progress (0...1) for long files being written chunk by chunk.
    private(set) var progress: [Take.ID: Double] = [:]
    private(set) var notice: Notice?
    /// Changes each time a take's words arrive, for the haptic.
    private(set) var wordsArrived = 0
    enum KeepDictations: String, CaseIterable, Identifiable, Sendable {
        case forever
        case thirtyDays = "30d"
        case sevenDays = "7d"
        case twentyFourHours = "24h"
        case never

        var id: Self { self }

        var title: String {
            switch self {
            case .forever: String(localized: "Forever")
            case .thirtyDays: String(localized: "30 days")
            case .sevenDays: String(localized: "7 days")
            case .twentyFourHours: String(localized: "24 hours")
            case .never: String(localized: "Never")
            }
        }

        var maxAgeSeconds: TimeInterval? {
            switch self {
            case .forever: nil
            case .thirtyDays: 30 * 86_400
            case .sevenDays: 7 * 86_400
            case .twentyFourHours: 86_400
            case .never: 0
            }
        }
    }

    /// The take whose words arrived last, which the history marks as kept.
    private(set) var lastWritten: Take.ID?
    /// The most recently completed take shown alone on the Stage until dismissed or left.
    private(set) var stageResult: Take?
    /// Whether the result on the stage was spoken in Ghost Mode.
    private(set) var stageIsGhost = false
    /// The sound of a Ghost Mode take whose words could not be written, kept
    /// so it can be tried again. It lives exactly as long as that result does.
    private var stageSound: HeldSound?
    private struct HeldSound {
        let url: URL
        /// The microphone it was spoken into, for Voice Lock.
        let deviceUID: String?
    }
    /// Most recent non-suppressed dictation text & time, kept in memory so the Stage
    /// "Last dictation · Copy" chip works cleanly even when retention is Never.
    private(set) var lastDictationSummary: (recordedAt: Date, text: String)?
    /// The existing take currently being extended with a new recording.
    private(set) var continuingID: Take.ID?
    private(set) var isModelOpen = false
    /// The page being written while the person speaks.
    private(set) var live: LiveWriting?
    /// What the page showed when a take stopped, or words recognized so far
    /// from a long audio file, before its final words arrive.
    private(set) var drafts: [Take.ID: String] = [:]
    /// Whether the person can see the page. Without a reader a running take
    /// is still written piece by piece, and nothing is recognized just to be shown.
    var hasReader = false {
        didSet {
            live?.hasReader = hasReader
            updateIdleTimer()
            if hasReader, !oldValue, isModelOpen {
                Task { await writeUnfinished() }
            }
        }
    }

    /// Pluggable on-device speaker embedding backend for main-app Voice Lock.
    /// Wired to `DiarizationSetup` (`wespeaker_v2.mlmodelc`) in production and
    /// injectable in tests; intentionally absent from the Keyboard Extension.
    struct VoiceLockBackend: Sendable {
        let isModelReady: @MainActor @Sendable () -> Bool
        let warmModel: @MainActor @Sendable () -> Void
        let voiceEmbedding: @Sendable ([Float]) async -> [Float]?
        let voiceSimilarity: @Sendable ([Float], [Float]) async -> (whole: Float, maxSubWindow: Float)?
        let voiceScan: (@Sendable ([Float], [Float]) async -> VoiceLockSpeakerScan?)?
        let voiceFDDT: (@Sendable ([Float], [Float]) async -> [Float]?)?

        init(
            isModelReady: @escaping @MainActor @Sendable () -> Bool,
            warmModel: @escaping @MainActor @Sendable () -> Void,
            voiceEmbedding: @escaping @Sendable ([Float]) async -> [Float]?,
            voiceSimilarity: @escaping @Sendable ([Float], [Float]) async -> (whole: Float, maxSubWindow: Float)?,
            voiceScan: (@Sendable ([Float], [Float]) async -> VoiceLockSpeakerScan?)? = nil,
            voiceFDDT: (@Sendable ([Float], [Float]) async -> [Float]?)? = nil
        ) {
            self.isModelReady = isModelReady
            self.warmModel = warmModel
            self.voiceEmbedding = voiceEmbedding
            self.voiceSimilarity = voiceSimilarity
            self.voiceScan = voiceScan
            self.voiceFDDT = voiceFDDT
        }
    }

    /// Copy each take's words when they arrive, so they are ready to paste.
    var copiesEachTake: Bool {
        didSet { defaults.set(copiesEachTake, forKey: Self.copiesKey) }
    }

    /// Applies the enrolled speaker's filter to live words, finished
    /// microphone takes, and additions before they reach other surfaces.
    var voiceLockEnabled: Bool {
        didSet {
            defaults.set(voiceLockEnabled, forKey: Self.voiceLockKey)
            syncKeyboardSnapshot()
            if voiceLockEnabled {
                voiceLockBackend?.warmModel()
            } else {
                invalidateVoiceLockEnrollment()
            }
        }
    }

    /// Locally learned 256-float Voice Lock profiles keyed by microphone UID (~1 KB each, never synced).
    private(set) var voiceLockProfiles: [String: VoiceLockProfile] = [:]

    /// Most recently updated Voice Lock profile (kept for callers observing profile presence).
    private(set) var voiceLockProfile: VoiceLockProfile?

    /// Why an active Voice Lock teaching chunk was rejected.
    enum VoiceLockTeachingFeedback: Sendable, Equatable {
        case tooQuiet
        case tooNoisy
        case anotherVoice
        case silence
        case interrupted
        case microphoneMissing
        case modelUnavailable
        case saveFailed
    }

    /// Active Voice Lock teaching session state (used in Settings and First Run).
    enum VoiceLockTeachingState: Sendable, Equatable {
        case idle
        case starting
        case failed(VoiceLockTeachingFeedback)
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

    /// Current teaching state for the active Voice Lock teaching UI.
    private(set) var voiceLockTeachingState: VoiceLockTeachingState = .idle

    /// Active input route UID reported by the recorder.
    var activeInputDeviceUID: String? { recorder.activeInputDeviceUID }

    /// Active Voice Lock profile for the current input microphone, if any.
    var voiceLockProfileForActiveDevice: VoiceLockProfile? {
        // AVAudioSession can expose no route between recordings. Use the
        // last learned profile for idle UI only. Actual recognition always
        // looks up the exact microphone captured with the take.
        if recorder.activeInputDeviceUID == nil, phase == .idle, voiceLockTeachingTask == nil { return voiceLockProfile }
        return voiceLockProfile(forDeviceUID: recorder.activeInputDeviceUID)
    }

    /// True when Voice Lock is enabled, speaker weights are ready, and the current
    /// microphone has a completed 12-second voice profile.
    var isVoiceLockActiveForCurrentMicrophone: Bool {
        guard voiceLockEnabled,
              voiceLockBackend?.isModelReady() == true,
              let profile = voiceLockProfileForActiveDevice else {
            return false
        }
        return profile.isReady(requiredSeconds: voiceLockGate.requiredEnrolledSeconds)
    }

    /// Friendly display name of the active microphone.
    var activeMicrophoneDisplayName: String {
        if recorder.activeInputDeviceUID == nil, voiceLockProfile != nil { return "" }
        if let portName = AVAudioSession.sharedInstance().currentRoute.inputs.first?.portName,
           !portName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return portName
        }
        return String(localized: "\(DeviceName.current) microphone")
    }

    /// The Voice Lock profile for a given microphone UID, if learned.
    func voiceLockProfile(forDeviceUID deviceUID: String?) -> VoiceLockProfile? {
        voiceLockProfiles[VoiceLockProfileStore.deviceKey(for: deviceUID)]
    }

    /// Whether recent dictations may appear as chips on the custom keyboard.
    /// Off by default so earlier dictations never appear in other apps.
    var showRecentDictationsOnKeyboard: Bool {
        didSet {
            defaults.set(showRecentDictationsOnKeyboard, forKey: Self.keyboardRecentKey)
            syncKeyboardSnapshot()
        }
    }

    /// Cover dictated text in History until the person chooses to read it.
    var coverHistoryText: Bool {
        didSet {
            defaults.set(coverHistoryText, forKey: Self.coverHistoryKey)
            syncKeyboardSnapshot()
        }
    }

    /// Show this dictation's words on the Stage while speaking (on by default on phones).
    var showWordsWhileTalking: Bool {
        didSet { defaults.set(showWordsWhileTalking, forKey: Self.showWordsKey) }
    }

    /// How long finished dictations stay in History.
    var keepDictations: KeepDictations {
        didSet {
            defaults.set(keepDictations.rawValue, forKey: Self.keepDictationsKey)
            applyRetention()
        }
    }

    /// Opt-in on-device CoreSpotlight indexing for takes on this iPhone.
    var spotlightIndexingEnabled: Bool {
        didSet {
            defaults.set(spotlightIndexingEnabled, forKey: Self.spotlightKey)
            spotlight.rebuild(takesForSpotlight)
        }
    }

    /// Take ID requested from an iOS Spotlight search tap.
    var pendingSpotlightTakeID: Take.ID?

    // MARK: - Roadmap settings & live state

    /// Prefers the iPhone's built-in microphone over AirPods Bluetooth HFP
    /// (preserves stereo A2DP output and eliminates headset wind noise).
    var preferBuiltInMicOverAirPods: Bool {
        didSet {
            defaults.set(preferBuiltInMicOverAirPods, forKey: Self.preferBuiltInMicKey)
            recorder.preferBuiltInMicOverAirPods = preferBuiltInMicOverAirPods
        }
    }

    /// Ducks background audio while dictating and restores it cleanly on stop.
    var duckBackgroundAudio: Bool {
        didSet {
            defaults.set(duckBackgroundAudio, forKey: Self.duckBackgroundAudioKey)
            recorder.duckBackgroundAudio = duckBackgroundAudio
        }
    }

    /// True Whisper Mode: lowers quiet-speech VAD floor and applies safe
    /// adaptive whisper gain (`WhisperCalibration.whisper`).
    var whisperModeEnabled: Bool {
        didSet {
            defaults.set(whisperModeEnabled, forKey: Self.whisperModeKey)
        }
    }

    /// RAM-only Ghost Mode: writes zero bytes to TakeStore, Crash Recovery,
    /// Markdown Vault, Spotlight, or Stats. Intentionally not persisted.
    var ghostModeEnabled: Bool = false {
        didSet {
            if ghostModeEnabled {
                persistedBytesInGhostSession = 0
            }
        }
    }

    var ghostModePolicy: GhostModePolicy {
        GhostModePolicy(isEnabled: ghostModeEnabled)
    }

    /// Auto-export completed takes to a user-chosen local Markdown vault folder.
    var markdownVaultAutoExportEnabled: Bool {
        didSet { defaults.set(markdownVaultAutoExportEnabled, forKey: MarkdownVaultExporter.enabledKey) }
    }

    var markdownVaultLayout: MarkdownVaultLayout {
        didSet { defaults.set(markdownVaultLayout.rawValue, forKey: MarkdownVaultExporter.layoutKey) }
    }

    var markdownVaultUseObsidianWikilinks: Bool {
        didSet { defaults.set(markdownVaultUseObsidianWikilinks, forKey: MarkdownVaultExporter.wikilinksKey) }
    }

    /// The folder the person chose. Nil until then, and nothing is exported.
    private(set) var markdownVaultFolderName: String?

    var markdownVaultConfig: MarkdownVaultConfig {
        MarkdownVaultConfig(
            layout: markdownVaultLayout,
            includeFrontmatter: true,
            useObsidianWikilinks: markdownVaultUseObsidianWikilinks
        )
    }

    /// Pure pause/resume state machine tracking active speech duration.
    private(set) var pauseState = RamblePauseState()
    var pauseCount: Int { pauseState.pauseSpans.count }
    var isPaused: Bool {
        if case .paused = phase { return true }
        return false
    }

    /// Timestamped Moment Flags dropped during the active recording.
    private(set) var activeMomentFlags: [MomentFlag] = []
    /// Incremented whenever a Moment Flag is dropped (drives haptic feedback).
    private(set) var flagDroppedCount = 0

    /// Strictly local crash-recovery draft index for interrupted rambles.
    let crashRecoveryStore: CrashRecoveryDraftStore
    /// Dictations the app was closed in the middle of, found at launch.
    private var interrupted: Set<Take.ID> = []
    /// The newest of them, for Home to open once.
    var interruptedToOpen: Take.ID?

    /// Strictly numeric local dictation stats store (zero words ever stored).
    let statsStore: RambleStatsStore
    private(set) var statsSnapshot: RambleStatsSnapshot

    static let rollingPolicy = RollingRamblePolicy(
        continuationWindow: RollingRamblePolicy.defaultContinuationWindow,
        joinStyle: .paragraph
    )
    /// Loudness that counts as sound in True Whisper Mode, in decibels: under
    /// a whisper close to the microphone, over the hiss of the microphone.
    static let whisperQuietThreshold: Float = -62
    static let preferBuiltInMicKey = "preferBuiltInMicOverAirPods"
    static let duckBackgroundAudioKey = "duckBackgroundAudio"
    static let whisperModeKey = "whisperModeEnabled"

    private var activeGhostTake: Take?
    private var activeGhostAudioURL: URL?
    private var persistedBytesInGhostSession: Int = 0
    private var continuationBaseDuration: TimeInterval = 0
    private var pendingFlagsByTake: [Take.ID: [MomentFlag]] = [:]

    let store: TakeStore
    private let writer: Writer
    private let recorder: any VoiceRecording
    private let liveActivity: LiveActivityController?
    private let spotlight: SpotlightShelf
    /// Copies of takes that older versions left inside the app.
    private let oldVault: URL
    private let defaults: UserDefaults
    private var current: Take?
    private var listening: Task<Void, Never>?
    private var polish = Polish()
    private var metering: Task<Void, Never>?
    /// Asks "Still recording?" after two quiet minutes and stops a take
    /// nobody answers for. Runs while a take records.
    private var quietWatch: LongRecordingWatch?
    /// Where a take that stopped itself is cut, in seconds of its recording.
    private var quietCut: TimeInterval?
    /// The last second of the take the watch looked at.
    private var quietLastLook: TimeInterval = 0
    /// Off in tests, which drive the watch's clock by hand.
    var watchesQuietWhileRecording = true
    /// Loudness that counts as sound: -48 dB, under a voice across a room,
    /// over a quiet room. Low on purpose; cutting words is the worse mistake.
    static let quietThreshold: Float = -48

    /// Whether a second whose loudest moment was `decibels` had a voice in it.
    static func hears(_ decibels: Float, whispering: Bool) -> Bool {
        decibels >= (whispering ? whisperQuietThreshold : quietThreshold)
    }

    private var noticeToken = 0
    private var activeWrites: [Take.ID: Task<Writer.Words, any Error>] = [:]
    private var backgroundPaused: Set<Take.ID> = []
    private var writeTail: Task<Void, Never>?
    private var drainingShared = false
    @ObservationIgnored private var pendingKeyboardImport: Task<Void, Never>?
    /// A pending handoff from an older keyboard.
    private var keyboardTake: (id: Take.ID, field: UUID?)?
    private var cachedSnippets: [VoiceSnippet] = []
    /// The folder shared with the keyboard. Nil is the App Group's own.
    private let keyboardContainer: URL?
    private let autoCopy: @MainActor (String) -> Void
    private let voiceLockGate = VoiceLockGate()
    private let voiceLockStore: VoiceLockProfileStore
    private let voiceLockBackend: VoiceLockBackend?
    private var voiceLockCaptureNumber: UInt64 = 0
    private var voiceLockRevokedThrough: UInt64 = 0
    private var voiceLockLastEnrolled: UInt64 = 0
    private var voiceLockEnrollmentTask: Task<Void, Never>?
    private var voiceLockTeachingTask: Task<Void, Never>?
    private var takeDeviceUIDs: [Take.ID: String] = [:]

    static let levelCount = 56
    static let copiesKey = "copiesEachTake"
    static let voiceLockKey = "voiceLockEnabled"
    static let keyboardRecentKey = "showRecentDictationsOnKeyboard"
    static let coverHistoryKey = "coverHistoryText"
    static let showWordsKey = "showWordsWhileTalking"
    static let keepDictationsKey = "keepDictations"
    static let spotlightKey = "spotlightIndexingEnabled"
    /// Shorter than this is a tap, not a take.
    static let shortestTake: TimeInterval = 0.5

    init(
        store: TakeStore,
        writer: Writer,
        recorder: any VoiceRecording,
        liveActivity: LiveActivityController? = LiveActivityController(),
        defaults: UserDefaults = .standard,
        keyboardContainer: URL? = nil,
        voiceLockStore: VoiceLockProfileStore? = nil,
        voiceLockBackend: VoiceLockBackend? = nil,
        spotlight: SpotlightShelf = SpotlightShelf(),
        oldVault: URL = MarkdownVaultExporter.oldVault,
        autoCopy: @escaping @MainActor (String) -> Void = { Clipboard.copy($0) }
    ) {
        self.keyboardContainer = keyboardContainer
        self.autoCopy = autoCopy
        self.store = store
        self.writer = writer
        self.recorder = recorder
        self.liveActivity = liveActivity
        self.defaults = defaults
        self.spotlight = spotlight
        self.oldVault = oldVault
        let resolvedStore = voiceLockStore ?? VoiceLockProfileStore(
            fileURL: store.root.appending(path: "voice-lock-profile.json", directoryHint: .notDirectory)
        )
        self.voiceLockStore = resolvedStore
        self.voiceLockBackend = voiceLockBackend
        self.crashRecoveryStore = CrashRecoveryDraftStore(
            indexURL: store.root.appending(path: "crash-recovery.json", directoryHint: .notDirectory)
        )
        self.statsStore = RambleStatsStore(
            fileURL: store.root.appending(path: "ramble-stats.json", directoryHint: .notDirectory)
        )
        self.statsSnapshot = statsStore.load()
        copiesEachTake = defaults.object(forKey: Self.copiesKey) as? Bool ?? true
        voiceLockEnabled = defaults.bool(forKey: Self.voiceLockKey)
        showRecentDictationsOnKeyboard = defaults.bool(forKey: Self.keyboardRecentKey)
        coverHistoryText = defaults.bool(forKey: Self.coverHistoryKey)
        showWordsWhileTalking = defaults.object(forKey: Self.showWordsKey) as? Bool ?? true
        keepDictations = KeepDictations(
            rawValue: defaults.string(forKey: Self.keepDictationsKey) ?? ""
        ) ?? .forever
        preferBuiltInMicOverAirPods = defaults.object(forKey: Self.preferBuiltInMicKey) as? Bool ?? true
        duckBackgroundAudio = defaults.object(forKey: Self.duckBackgroundAudioKey) as? Bool ?? true
        whisperModeEnabled = defaults.bool(forKey: Self.whisperModeKey)
        markdownVaultAutoExportEnabled = defaults.bool(forKey: MarkdownVaultExporter.enabledKey)
        markdownVaultLayout = MarkdownVaultLayout(
            rawValue: defaults.string(forKey: MarkdownVaultExporter.layoutKey) ?? ""
        ) ?? .oneFilePerTake
        markdownVaultUseObsidianWikilinks = defaults.bool(forKey: MarkdownVaultExporter.wikilinksKey)
        markdownVaultFolderName = defaults.string(forKey: MarkdownVaultExporter.folderNameKey)
        voiceLockProfiles = resolvedStore.loadAll()
        voiceLockProfile = resolvedStore.load()
        spotlightIndexingEnabled = defaults.bool(forKey: Self.spotlightKey)
        recorder.preferBuiltInMicOverAirPods = preferBuiltInMicOverAirPods
        recorder.duckBackgroundAudio = duckBackgroundAudio
        self.recorder.onInterruption = { [weak self] in
            if let self, self.voiceLockTeachingTask != nil {
                self.interruptTeaching()
            } else {
                Task { await self?.finish() }
            }
        }
        applyRetention()
        takeUpInterrupted()
        store.onChange = { [weak self] in self?.takesChanged() }
        if spotlightIndexingEnabled { spotlight.rebuild(takesForSpotlight) }
    }

    private func takesChanged() {
        if spotlightIndexingEnabled { spotlight.follow(takesForSpotlight) }
    }

    /// Waits until Spotlight has been filled again (tests).
    func spotlightSettled() async { await spotlight.settle() }

    /// The takes Spotlight may show. Under "Never" there are none, not even
    /// the one that is about to be deleted.
    private var takesForSpotlight: [Take] {
        spotlightIndexingEnabled && keepDictations != .never ? store.takes : []
    }

    func clearStageResult() {
        if let stageSound { try? FileManager.default.removeItem(at: stageSound.url) }
        stageSound = nil
        stageResult = nil
        stageIsGhost = false
    }

    /// Puts a result on the stage: words that are kept nowhere else, or the
    /// reason there are none.
    private func stage(_ take: Take, ghost: Bool, sound: HeldSound? = nil) {
        clearStageResult()
        stageResult = take
        stageIsGhost = ghost
        stageSound = sound
    }

    func applyRetention(now: Date = .now) {
        if keepDictations == .never {
            let completed = store.takes.filter { $0.state != .writing && $0.id != current?.id }
            for take in completed { store.delete(take.id) }
            try? crashRecoveryStore.removeAll()
            syncKeyboardSnapshot()
            return
        }
        if let maxAge = keepDictations.maxAgeSeconds {
            prune(olderThan: maxAge, now: now)
            syncKeyboardSnapshot()
        }
    }

    /// Removes the takes that are past their time, and what was saved of them
    /// in case the app was closed. A draft holds the same words.
    private func prune(olderThan maxAge: TimeInterval, now: Date = .now) {
        for id in store.prune(olderThan: maxAge, now: now) { try? crashRecoveryStore.remove(id: id) }
        try? crashRecoveryStore.prune(olderThan: now.addingTimeInterval(-maxAge))
    }

    func deleteAllTakes() {
        clearStageResult()
        lastWritten = nil
        lastDictationSummary = nil
        store.deleteAll()
        // Words of takes that were cut off wait here for a rescue, and copies
        // of older ones may still be inside the app: "Delete all" means them too.
        try? crashRecoveryStore.removeAll()
        MarkdownVaultExporter.deleteOldVault(oldVault)
        spotlight.rebuild([])
        syncKeyboardSnapshot()
    }

    /// Deletes all locally learned Voice Lock profiles immediately.
    func resetVoiceLockProfile() {
        stopVoiceLockTeaching()
        voiceLockEnabled = false
        try? voiceLockStore.clear()
        voiceLockProfiles = [:]
        voiceLockProfile = nil
    }

    private func interruptTeaching() {
        guard let task = voiceLockTeachingTask, !task.isCancelled else { return }
        task.cancel()
        voiceLockTeachingState = .failed(.interrupted)
    }

    func stopVoiceLockTeaching() {
        voiceLockTeachingTask?.cancel()
        voiceLockTeachingState = .idle
    }

    func resetVoiceLockTeachingUI() {
        stopVoiceLockTeaching()
    }

    private enum TeachingError: Error {
        case unavailable
        case saveFailed
    }

    /// Save progress between visits. A replacement stays in memory until it
    /// qualifies, so closing "Teach again" cannot destroy a working profile.
    func learnVoice(
        _ samples: [Float], deviceUID: String?, previous: VoiceLockProfile?, replacing: Bool
    ) async throws -> VoiceLockProfile {
        guard let backend = voiceLockBackend, backend.isModelReady() else { throw TeachingError.unavailable }
        let stats = await Task.detached(priority: .userInitiated) {
            VoiceLockGate.analyzeAudio(samples: samples)
        }.value
        try Task.checkCancellation()
        if let reason = voiceLockGate.diagnoseEnrollmentCandidate(stats: stats) { throw reason }
        guard let embedding = await backend.voiceEmbedding(samples) else { throw TeachingError.unavailable }
        try Task.checkCancellation()
        let updated = try voiceLockGate.enrollChecked(
            profile: previous, embedding: embedding, stats: stats, activeDeviceUID: deviceUID
        ).get()
        let ready = updated.isReady(requiredSeconds: voiceLockGate.requiredEnrolledSeconds)
        if ready || !replacing {
            do { try voiceLockStore.save(updated) } catch { throw TeachingError.saveFailed }
            voiceLockProfiles[VoiceLockProfileStore.deviceKey(for: deviceUID)] = updated
            voiceLockProfile = updated
            if ready { voiceLockEnabled = true }
        }
        return updated
    }

    func startVoiceLockTeaching(fresh: Bool = false) {
        guard phase == .idle, voiceLockTeachingTask == nil else { return }
        invalidateVoiceLockEnrollment()
        voiceLockTeachingState = .starting
        voiceLockTeachingTask = Task { @MainActor [weak self] in
            guard let self else { return }
            // Own the recorder through discard, including cancellation while
            // waiting for permission. A second capture must never reuse its tap.
            defer { self.voiceLockTeachingTask = nil }
            guard !Task.isCancelled else { return }
            let url = FileManager.default.temporaryDirectory
                .appending(path: "\(Self.lessonSoundPrefix)\(UUID().uuidString).wav")
            defer { try? FileManager.default.removeItem(at: url) }
            do {
                let stream = try await self.recorder.start(to: url)
                defer { self.recorder.discard() }
                try Task.checkCancellation()
                try await self.teach(from: stream, fresh: fresh)
            } catch {
                guard !Task.isCancelled else { return }
                switch error {
                case RecordingError.microphoneDenied: self.voiceLockTeachingState = .microphoneDenied
                case TeachingError.unavailable: self.voiceLockTeachingState = .failed(.modelUnavailable)
                case TeachingError.saveFailed: self.voiceLockTeachingState = .failed(.saveFailed)
                default: self.voiceLockTeachingState = .failed(.microphoneMissing)
                }
            }
        }
    }

    private func teach(from stream: AsyncStream<[Float]>, fresh: Bool) async throws {
        let uid = recorder.activeInputDeviceUID
        let required = voiceLockGate.requiredEnrolledSeconds
        var profile = fresh ? nil : voiceLockProfile(forDeviceUID: uid)
        if let profile, profile.isReady(requiredSeconds: required) {
            voiceLockEnabled = true
            voiceLockTeachingState = .completed
            return
        }
        var prompt = profile?.sampleCount ?? 0
        var feedback: VoiceLockTeachingFeedback?
        var pending: [Float] = []
        let window = 56_000 // 3.5 s of mono 16 kHz audio
        var nextCheck = window
        var rejected = 0
        func update() {
            voiceLockTeachingState = .listening(
                enrolledSeconds: min(required, profile?.enrolledSeconds ?? 0),
                requiredSeconds: required, level: recorder.level(), promptIndex: prompt % 4, feedback: feedback
            )
        }
        update()
        for await buffer in stream {
            try Task.checkCancellation()
            guard recorder.activeInputDeviceUID == uid else {
                voiceLockTeachingState = .failed(.interrupted)
                return
            }
            pending.append(contentsOf: buffer)
            update()
            guard pending.count >= nextCheck else { continue }
            prompt += 1
            do {
                profile = try await learnVoice(pending, deviceUID: uid, previous: profile, replacing: fresh)
                if profile?.isReady(requiredSeconds: required) == true {
                    voiceLockTeachingState = .completed
                    return
                }
                rejected = 0
                feedback = nil
            } catch let reason as VoiceLockEnrollmentRejection {
                switch reason {
                case .tooShort:
                    // A pause between lines must not throw away either half.
                    if nextCheck == window {
                        nextCheck += window
                        update()
                        continue
                    }
                    feedback = .silence
                case .tooQuiet: feedback = .tooQuiet
                case .tooNoisy: feedback = .tooNoisy
                case .anotherVoice: feedback = .anotherVoice
                }
                rejected += 1
                if rejected >= 3, let feedback {
                    voiceLockTeachingState = .failed(feedback)
                    return
                }
            }
            nextCheck = window
            pending.removeAll(keepingCapacity: true)
            update()
        }
        if !Task.isCancelled { voiceLockTeachingState = .failed(.interrupted) }
    }

    // Only the first write of a newly started recording may teach Voice Lock.
    private func beginVoiceLockCapture() {
        voiceLockCaptureNumber += 1
        if !voiceLockEnabled { voiceLockRevokedThrough = voiceLockCaptureNumber }
    }

    private func invalidateVoiceLockEnrollment() {
        voiceLockRevokedThrough = voiceLockCaptureNumber
        voiceLockEnrollmentTask?.cancel()
        voiceLockEnrollmentTask = nil
    }

    /// Waits for any in-flight background Voice Lock enrollment to settle (tests).
    func waitForVoiceLockEnrollment() async {
        await voiceLockEnrollmentTask?.value
    }

    var isRecording: Bool {
        if case .recording = phase { return true }
        return false
    }

    /// Whether a take can start without asking for the microphone first.
    var canRecordUnasked: Bool { recorder.isAllowed }

    /// The take being recorded, which the list does not show yet.
    var recordingID: Take.ID? { current?.id }

    /// The page a dictation that is going on, or paused, is on.
    enum LivePage: Equatable {
        case recorder
        /// The take that is being continued.
        case take(Take.ID)
    }

    var livePage: LivePage? {
        guard phase != .idle else { return nil }
        return continuingID.map(LivePage.take) ?? .recorder
    }

    /// Whether a specific take is currently being extended with live audio.
    func isRecordingContinuation(of id: Take.ID) -> Bool {
        phase != .idle && continuingID == id
    }

    /// Whether a specific take has a continuation segment currently being written.
    func isWritingContinuation(of id: Take.ID) -> Bool {
        (writing.contains(id) || (phase == .idle && continuingID == id)) && store.take(id)?.pendingContinuation != nil
    }

    /// Whether new audio can be appended to this take right now.
    func canContinue(_ take: Take) -> Bool {
        guard ghostModePolicy.allowsHistoryStoreWrite, phase == .idle, !writing.contains(take.id),
              take.pendingContinuation == nil, take.voiceLockSuppressed != true, continuingID != take.id else {
            return false
        }
        return take.state == .written || take.state == .silent
    }

    // MARK: - The model

    @discardableResult
    func modelBecameReady(at directory: URL) async -> Bool {
        do {
            try await writer.prepare(modelDirectory: directory)
            isModelOpen = true
            syncKeyboardSnapshot()
            await writeUnfinished()
            return true
        } catch {
            // An engine can reject the replacement after dropping its old
            // handle. Invalidate the cached directory before reopening it.
            isModelOpen = false
            syncKeyboardSnapshot()
            await writer.unload()
            return false
        }
    }

    func modelWasRemoved() async {
        isModelOpen = false
        syncKeyboardSnapshot()
        for task in activeWrites.values { task.cancel() }
        activeWrites.removeAll()
        await writer.unload()
    }

    /// Updates whether the recognizer may use Metal GPU (allowed only while
    /// active in the foreground; background takes run on NEON CPU).
    func handleApplicationState(active: Bool) {
        writer.setGPUEnabledImmediately(active)
        // iOS keeps the app in memory for days: what expired meanwhile goes now.
        if active, phase == .idle, writing.isEmpty, keepDictations.maxAgeSeconds != nil { applyRetention() }
    }

    /// Cuts off Metal immediately, waits for any in-flight GPU chunk to finish
    /// under a background task assertion, and releases temporary scratch
    /// buffers before iOS suspends the process.
    func handleBackgrounded() {
        interruptTeaching()
        writer.setGPUEnabledImmediately(false)
        let allowance = BackgroundAllowance(name: "Release recognizer memory") {}
        Task { [writer] in
            await writer.trimMemory()
            allowance.end()
        }
    }

    /// Releases temporary CPU/GPU scratch buffers and positional caches on iOS
    /// memory warnings while keeping the memory-mapped model open.
    func handleMemoryWarning() {
        Task { [writer] in
            await writer.trimMemory()
        }
    }

    /// Applies the iPhone CPU thread policy for Low Power Mode and thermal state.
    func applyComputePolicy(lowPowerMode: Bool, thermalState: ProcessInfo.ThermalState) {
        let limit = MobileComputePolicy.cpuThreadLimit(lowPowerMode: lowPowerMode, thermalState: thermalState)
        Task { [writer] in
            await writer.setActiveCPUThreads(limit)
        }
    }

    /// The person's own words and voice snippets changed: the cleanup applies
    /// them from now on, and the engine leans toward dictionary spellings.
    func learn(_ replacements: [DictionaryReplacement], snippets: [VoiceSnippet] = []) {
        cachedSnippets = snippets
        polish = Polish(replacements: replacements, snippets: snippets)
        let terms = polish.vocabulary
        Task { await writer.know(terms) }
        syncKeyboardSnapshot()
        // The keyboard writes words down itself, so it is given the same book.
        if let file = try? DictionaryTransfer.export(replacements, snippets: snippets) {
            KeyboardBridge.saveWords(file, container: keyboardContainer)
        }
    }

    /// Starts recording when invoked from the OpenRamble iOS Dictation Keyboard.
    /// When the take finishes writing, its text is staged in the shared App Group
    /// container so switching back inserts it at the active cursor.
    func startForKeyboard(field: UUID? = nil) async {
        // Opening the keyboard link cannot claim a take already in progress.
        guard phase == .idle else { return }
        await start()
        if continuingID == nil, let id = current?.id { keyboardTake = (id, field) }
    }

    func syncKeyboardSnapshot() {
        let showsRecent = showRecentDictationsOnKeyboard && !coverHistoryText
        let recent: [KeyboardBridge.RecentTake] = if showsRecent {
            store.takes
                .filter { $0.hasWords && $0.voiceLockSuppressed != true }
                .suffix(6)
                .reversed()
                .map { KeyboardBridge.RecentTake(id: $0.id, text: $0.text, recordedAt: $0.recordedAt) }
        } else {
            []
        }
        let snippets = cachedSnippets.map {
            KeyboardBridge.Snippet(id: $0.id, trigger: $0.trigger, expansion: $0.expansion)
        }
        KeyboardBridge.saveSnapshot(
            KeyboardBridge.Snapshot(
                recentTakes: recent,
                snippets: snippets,
                isModelReady: isModelOpen,
                showsRecentTakes: showsRecent,
                requiresHostDictation: voiceLockEnabled,
                appearance: defaults.string(forKey: RambleAppearance.key)
            ),
            container: keyboardContainer
        )
    }

    // MARK: - Recording

    // A lifted finger or second tap can arrive before microphone permission
    // or the audio route is ready. Consume the stop on this start only.
    private var stopOnStart = false
    private var pauseOnStart = false
    private(set) var holding = false
    private var holdHint: Task<Void, Never>?

    private func clearHoldHint() {
        holdHint?.cancel()
        holdHint = nil
        holding = false
    }
    private var press = PressRule()
    private(set) var heldTakeID: Take.ID?

    var heldTake: Take? {
        guard ghostModePolicy.allowsHistoryStoreWrite, let heldTakeID, let take = store.take(heldTakeID),
              take.voiceLockSuppressed != true, keepDictations != .never else { return nil }
        return take
    }

    func endHoldSession() {
        heldTakeID = nil
    }

    /// A short tap latches the microphone. A hold saves on release and
    /// leaves this take selected for the next press, until Done or Stop.
    func recordPress(down: Bool, at now: ContinuousClock.Instant = .now) async {
        let standing: PressRule.Standing = phase == .idle ? .idle : .listening
        let order = down ? press.down(while: standing, at: now) : press.up(at: now)
        clearHoldHint()
        switch order {
        case .start:
            holdHint = Task { [weak self] in
                try? await Task.sleep(for: PressRule.hold)
                guard !Task.isCancelled, let self, self.phase != .idle else { return }
                self.holding = true
            }
            if let take = heldTake {
                guard canContinue(take) else { return }
                await continueRecording(take.id)
            } else {
                await start()
            }
        case .finish:
            if down { endHoldSession() }
            else if phase == .starting { pauseOnStart = true }
            else if let id = recordingID { heldTakeID = id }
            await finish()
        case nil: break
        }
    }

    func cancelPress() async {
        guard press != PressRule() else { return }
        press = PressRule()
        await finish()
    }

    func toggle() async {
        switch phase {
        case .idle: await start()
        case .recording, .starting, .paused: await finish()
        }
    }

    /// Pauses an active recording without ending the take or closing its audio file.
    func pauseRecording(at now: Date = .now) {
        guard case .recording = phase else { return }
        guard pauseState.pause(at: now) else { return }
        recorder.setPaused(true)
        let elapsed = continuationBaseDuration + pauseState.activeSpeechDuration(asOf: now)
        phase = .paused(elapsed: elapsed)
        liveActivity?.paused(duration: elapsed)
        levels = Array(repeating: 0, count: Self.levelCount)
        if notice == .stillRecording { notice = nil }
        saveCrashRecoveryCheckpoint(at: now)
    }

    /// Resumes a paused recording seamlessly onto the same take.
    func resumeRecording(at now: Date = .now) {
        guard case let .paused(elapsed) = phase else { return }
        guard pauseState.resume(at: now) else { return }
        recorder.setPaused(false)
        let since = now.addingTimeInterval(-max(0, elapsed))
        phase = .recording(since: since)
        liveActivity?.listening(since: since)
        saveCrashRecoveryCheckpoint(at: now)
    }

    func togglePauseRecording(at now: Date = .now) {
        switch phase {
        case .recording: pauseRecording(at: now)
        case .paused: resumeRecording(at: now)
        case .idle, .starting: break
        }
    }

    /// Drops a timestamped Moment Flag during an active or paused recording.
    @discardableResult
    func dropMomentFlag(label: String? = nil, at now: Date = .now) -> MomentFlag? {
        guard isRecording || isPaused else { return nil }
        let offset = max(0, continuationBaseDuration + pauseState.activeSpeechDuration(asOf: now))
        let flag = MomentFlag(offsetSeconds: offset, label: label, createdAt: now)
        activeMomentFlags.append(flag)
        flagDroppedCount += 1
        return flag
    }

    /// Adds a Moment Flag to an already-saved take (e.g. during playback review).
    @discardableResult
    func addMomentFlag(to takeID: Take.ID, at offset: TimeInterval, label: String? = nil) -> MomentFlag? {
        guard var take = store.take(takeID) else { return nil }
        var timeline = MomentFlagTimeline(flags: take.momentFlags ?? [])
        let flag = timeline.addFlag(at: offset, label: label)
        take.momentFlags = timeline.flags
        store.update(take)
        return flag
    }

    func removeMomentFlag(_ flagID: UUID, from takeID: Take.ID) {
        guard var take = store.take(takeID) else { return }
        var timeline = MomentFlagTimeline(flags: take.momentFlags ?? [])
        timeline.remove(id: flagID)
        take.momentFlags = timeline.flags.isEmpty ? nil : timeline.flags
        store.update(take)
    }

    /// Adds a manual hybrid-meeting note bullet to a saved take.
    func addManualNote(_ text: String, at offset: TimeInterval? = nil, to takeID: Take.ID) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var take = store.take(takeID) else { return }
        var notes = take.manualNotes ?? []
        notes.append(ManualNoteBullet(text: trimmed, offsetSeconds: offset))
        take.manualNotes = notes
        store.update(take)
    }

    func removeManualNote(_ noteID: UUID, from takeID: Take.ID) {
        guard var take = store.take(takeID) else { return }
        var notes = take.manualNotes ?? []
        notes.removeAll { $0.id == noteID }
        take.manualNotes = notes.isEmpty ? nil : notes
        store.update(take)
    }

    /// Pins or unpins a detected spoken reminder on a saved take (local only).
    func togglePinnedReminder(_ reminder: SpokenReminder, on takeID: Take.ID) {
        guard var take = store.take(takeID) else { return }
        var pinned = take.pinnedReminders ?? []
        if let index = pinned.firstIndex(where: { $0.title.lowercased() == reminder.title.lowercased() }) {
            pinned.remove(at: index)
        } else {
            var copy = reminder
            copy.isPinned = true
            pinned.append(copy)
        }
        take.pinnedReminders = pinned.isEmpty ? nil : pinned
        store.update(take)
    }

    // MARK: - Rolling Ramble (45-minute continuation window)

    func rollingChain(for take: Take) -> RollingRambleChain {
        if let segments = take.segments, !segments.isEmpty {
            return RollingRambleChain(
                rambleID: take.rambleID ?? take.id,
                segments: segments,
                joinStyle: .paragraph
            )
        }
        let initial = RambleSegment(
            id: take.id,
            index: 0,
            createdAt: take.recordedAt,
            duration: take.duration,
            transcript: take.text,
            audioRelativePath: take.audioFileName
        )
        return RollingRambleChain(
            rambleID: take.rambleID ?? take.id,
            segments: [initial],
            joinStyle: .paragraph
        )
    }

    func canContinueRolling(_ take: Take, at now: Date = .now) -> Bool {
        guard canContinue(take) else { return false }
        return Self.rollingPolicy.canContinue(rollingChain(for: take), at: now)
    }

    func latestContinuableTake(at now: Date = .now) -> Take? {
        store.takes.last { canContinueRolling($0, at: now) }
    }

    /// Continues the latest take within the 45-minute rolling window, or starts fresh.
    func continueLastTake(at now: Date = .now) async {
        if let target = latestContinuableTake(at: now) {
            await continueRecording(target.id)
        } else {
            await start()
        }
    }

    // MARK: - Two-Layer Shape It

    @discardableResult
    func shapeTake(
        _ id: Take.ID,
        recipe: ShapeRecipe,
        intelligence: (any OnDeviceIntelligenceServicing)? = OnDeviceIntelligence()
    ) async -> ShapedRamble? {
        guard let take = store.take(id), take.hasWords else { return nil }
        let shaped = await RambleShaper.shape(take.text, recipe: recipe, intelligence: intelligence)
        // Deleted, continued or edited meanwhile: this shape is of other words.
        guard var latest = store.take(id), latest.text == take.text else { return shaped }
        // `latest.text` stays strictly untouched Clean Verbatim.
        latest.shapedText = shaped.shaped
        latest.shapeRecipeID = recipe.recipeID
        store.update(latest)
        return shaped
    }

    func revertShape(_ id: Take.ID) {
        guard var take = store.take(id) else { return }
        take.shapedText = nil
        take.shapeRecipeID = nil
        store.update(take)
    }

    // MARK: - Crash Recovery, Stats, Vault, Ghost Audit, Watch Intake

    /// Takes up what an earlier run of the app was recording when it was
    /// closed. The sound is on disk; the words are written when the model
    /// opens, and Home opens the newest of them.
    private func takeUpInterrupted() {
        for draft in crashRecoveryStore.pendingRecoveryDrafts() {
            let id = draft.id
            if let take = store.take(id) {
                guard take.state == .writing || take.pendingContinuation != nil else {
                    dismissCrashDraft(id)
                    continue
                }
                if let sound = store.pendingAudioURL(for: take) ?? store.audioURL(for: take) {
                    try? WaveFileWriter.mend(sound)
                }
            } else if let name = draft.audioRelativePath,
                      FileManager.default.fileExists(atPath: store.audioFolder.appending(path: name).path) {
                try? WaveFileWriter.mend(store.audioFolder.appending(path: name))
                store.insert(Take(id: id, recordedAt: draft.startedAt, duration: 0, state: .writing, audioFileName: name))
            } else if !draft.isEmpty, !draft.partialTranscript.isEmpty {
                // The sound is gone; the words heard until then are not.
                store.insert(Take(
                    id: id, recordedAt: draft.startedAt, duration: draft.activeSpeechDuration,
                    text: draft.partialTranscript, state: .written
                ))
                dismissCrashDraft(id)
            } else {
                dismissCrashDraft(id)
                continue
            }
            interrupted.insert(id)
        }
        interruptedToOpen = store.takes.last { interrupted.contains($0.id) }?.id
    }

    /// Whether the app was closed while this was recorded, until the person
    /// has read so.
    func wasInterrupted(_ id: Take.ID) -> Bool { interrupted.contains(id) }

    func dismissInterrupted(_ id: Take.ID) { interrupted.remove(id) }

    /// Drops what was saved in case the app was closed: the take is written,
    /// or the person does not want it.
    func dismissCrashDraft(_ id: UUID) {
        try? crashRecoveryStore.remove(id: id)
    }

    func resetStats() {
        try? statsStore.reset()
        statsSnapshot = statsStore.load()
    }

    func ghostPersistenceAudit() -> PersistenceAuditStatus {
        ghostModePolicy.auditStatus(persistedBytesDuringSession: persistedBytesInGhostSession)
    }

    @discardableResult
    func setMarkdownVaultFolder(_ url: URL) throws -> Bool {
        try MarkdownVaultExporter.saveFolderBookmark(for: url, defaults: defaults)
        markdownVaultFolderName = defaults.string(forKey: MarkdownVaultExporter.folderNameKey)
        return MarkdownVaultExporter.moveOldVault(oldVault, to: url)
    }

    /// Whether there is a folder to export to: chosen, and still there.
    var hasMarkdownVaultFolder: Bool {
        MarkdownVaultExporter.resolveSavedFolder(defaults: defaults) != nil
    }

    @discardableResult
    func exportAllTakesToMarkdownVault() -> Int {
        guard ghostModePolicy.allowsMarkdownVaultWrite else { return 0 }
        var exported = 0
        for take in store.takes where take.hasWords && take.voiceLockSuppressed != true {
            if (try? MarkdownVaultExporter.exportToConfiguredFolder(
                take: take,
                config: markdownVaultConfig,
                ghostMode: ghostModePolicy,
                defaults: defaults
            )) != nil {
                exported += 1
            }
        }
        return exported
    }

    @discardableResult
    func importVoiceLockProfile(_ profile: VoiceLockProfile) -> Bool {
        let key = VoiceLockProfileStore.deviceKey(for: profile.enrolledDeviceUID)
        guard voiceLockProfiles[key] == nil else { return false }
        guard (try? voiceLockStore.save(profile)) != nil else { return false }
        voiceLockProfiles[key] = profile
        voiceLockProfile = profile
        return true
    }

    /// Imports an offline audio clip transferred from Apple Watch via WatchConnectivity.
    @discardableResult
    func importWatchClip(at fileURL: URL, metadata: WatchTransferMetadata) async -> Take? {
        guard ghostModePolicy.allowsHistoryStoreWrite else {
            return nil
        }
        if let existing = store.take(metadata.clipID) {
            return existing
        }
        let audioFolder = store.audioFolder
        let stagedName: String
        do {
            stagedName = try await Self.stageImportedFile(from: fileURL, id: metadata.clipID, into: audioFolder)
        } catch {
            show(.message(String(localized: "That file could not be opened. \(error.localizedDescription)")), for: 3.5)
            return nil
        }
        var take = Take(
            id: metadata.clipID,
            recordedAt: metadata.recordedAt,
            duration: metadata.durationSeconds,
            state: .writing,
            audioFileName: stagedName,
            source: .microphone
        )
        if !metadata.flaggedOffsets.isEmpty {
            take.momentFlags = metadata.flaggedOffsets
                .sorted()
                .map { MomentFlag(offsetSeconds: $0, createdAt: metadata.recordedAt.addingTimeInterval($0)) }
        }
        store.insert(take)
        guard isModelOpen else {
            return store.take(take.id)
        }
        await write(take.id, copies: false)
        return store.take(take.id)
    }

    private func saveCrashRecoveryCheckpoint(at now: Date = .now) {
        guard ghostModePolicy.allowsCrashRecoveryDraftWrite,
              keepDictations != .never,
              let take = current,
              activeGhostTake == nil else { return }
        let draft = CrashRecoveryDraft(
            id: take.id,
            rambleID: take.rambleID ?? take.id,
            startedAt: take.recordedAt,
            lastCheckpointAt: now,
            activeSpeechDuration: continuationBaseDuration + pauseState.activeSpeechDuration(asOf: now),
            pauseSpans: pauseState.pauseSpans,
            audioRelativePath: take.audioFileName,
            partialTranscript: live?.text ?? "",
            status: .inProgress
        )
        try? crashRecoveryStore.saveCheckpoint(draft, ghostMode: ghostModePolicy)
    }

    private func recordStatsIfAllowed(for take: Take) {
        guard take.hasWords, take.voiceLockSuppressed != true else { return }
        let words = RambleTakeMetrics.countWords(in: take.text)
        guard words > 0 else { return }
        let metrics = RambleTakeMetrics(
            wordCount: words,
            audioSeconds: take.duration,
            wasNoisyVoiceLockRescue: take.voiceLockPartialFiltered == true,
            recordedAt: take.recordedAt
        )
        if let updated = try? statsStore.record(metrics, ghostMode: ghostModePolicy) {
            statsSnapshot = updated
        }
    }

    private func autoExportToMarkdownVaultIfEnabled(for take: Take) {
        guard markdownVaultAutoExportEnabled,
              ghostModePolicy.allowsMarkdownVaultWrite,
              take.hasWords,
              take.voiceLockSuppressed != true else { return }
        _ = try? MarkdownVaultExporter.exportToConfiguredFolder(
            take: take,
            config: markdownVaultConfig,
            ghostMode: ghostModePolicy,
            defaults: defaults
        )
    }

    func start() async {
        guard phase == .idle, voiceLockTeachingTask == nil else { return }
        beginVoiceLockCapture()
        stopOnStart = false
        pauseOnStart = false
        phase = .starting
        continuingID = nil
        endHoldSession()
        let isGhost = ghostModeEnabled
        let draft = Take(duration: 0, state: .writing)
        let url = isGhost
            ? FileManager.default.temporaryDirectory.appending(path: "\(Self.ghostSoundPrefix)\(draft.id.uuidString).wav")
            : store.newAudioURL(for: draft.id)
        let heard: AsyncStream<[Float]>
        do {
            recorder.setPaused(false)
            heard = try await recorder.start(to: url)
        } catch RecordingError.microphoneDenied {
            phase = .idle
            show(.microphoneDenied, for: nil)
            return
        } catch {
            phase = .idle
            show(.message(String(localized: "The microphone did not start: \(Self.describe(error))")))
            return
        }
        var take = draft
        take.voiceLockDeviceKey = captureVoiceLockKey
        finalizePendingDiscard()
        activeMomentFlags = []
        continuationBaseDuration = 0
        if isGhost {
            activeGhostTake = take
            activeGhostAudioURL = url
            current = take
        } else {
            activeGhostTake = nil
            activeGhostAudioURL = nil
            take.audioFileName = url.lastPathComponent
            store.insert(take)
            current = take
        }
        if let uid = recorder.activeInputDeviceUID {
            takeDeviceUIDs[take.id] = uid
        }
        let since = Date.now
        pauseState.start(sessionID: take.id, at: since)
        phase = .recording(since: since)
        clearStageResult()
        notice = nil
        liveActivity?.listening(since: since)
        saveCrashRecoveryCheckpoint(at: since)
        startMetering()
        Task { await writer.warmUp() }
        let activeDeviceUID = recorder.activeInputDeviceUID
        let whisperEnabled = whisperModeEnabled
        let live = LiveWriting(
            listen: { [weak self, writer] samples, shouldYield in
                let prepared = WhisperAudioPreprocessor.apply(samples, enabled: whisperEnabled).samples
                let speakerCond: SpeakerConditioning?
                if writer.hasSpeakerConditioning, let self {
                    speakerCond = await self.prepareSpeakerConditioning(
                        samples: prepared,
                        deviceUID: activeDeviceUID
                    )
                } else {
                    speakerCond = nil
                }
                return try await writer.hear(
                    prepared,
                    speakerConditioning: speakerCond,
                    shouldYield: shouldYield
                )
            },
            polish: polish,
            rule: LiveTake(parameters: whisperEnabled ? .whisper : LiveTake.Parameters())
        )
        checkLiveSpeaker(live, deviceUID: activeDeviceUID)
        live.hasReader = hasReader
        self.live = live
        listening = Task {
            for await samples in heard { live.hear(samples) }
        }
        if stopOnStart {
            if pauseOnStart { heldTakeID = recordingID }
            await finish()
        }
    }

    /// Records more audio onto the end of an existing take. Existing words and
    /// audio stay untouched until the new part finishes, so discarding or
    /// cancelling leaves the original take intact.
    func continueRecording(_ id: Take.ID) async {
        guard ghostModePolicy.allowsHistoryStoreWrite, phase == .idle, voiceLockTeachingTask == nil,
              let existing = store.take(id), canContinue(existing) else { return }
        beginVoiceLockCapture()
        stopOnStart = false
        pauseOnStart = false
        continuingID = id
        phase = .starting
        activeGhostTake = nil
        activeGhostAudioURL = nil
        let partName = "\(id.uuidString)-part-\(UUID().uuidString).wav"
        let partURL = store.audioFolder.appending(path: partName)
        let heard: AsyncStream<[Float]>
        do {
            recorder.setPaused(false)
            heard = try await recorder.start(to: partURL)
        } catch RecordingError.microphoneDenied {
            continuingID = nil
            phase = .idle
            show(.microphoneDenied, for: nil)
            return
        } catch {
            continuingID = nil
            phase = .idle
            show(.message(String(localized: "The microphone did not start: \(Self.describe(error))")))
            return
        }
        // Permission and route setup can outlive the original recording.
        guard var updated = store.take(id), updated.pendingContinuation == nil,
              updated.state == .written || updated.state == .silent, continuingID == id else {
            recorder.discard()
            continuingID = nil
            phase = .idle
            return
        }
        updated.pendingContinuation = Take.PendingContinuation(
            audioFileName: partName,
            baseText: updated.text,
            baseDuration: updated.duration,
            voiceLockDeviceKey: captureVoiceLockKey
        )
        store.update(updated)
        current = updated
        activeMomentFlags = []
        continuationBaseDuration = max(0, updated.duration)
        if let uid = recorder.activeInputDeviceUID {
            takeDeviceUIDs[id] = uid
        }
        let now = Date.now
        pauseState.start(sessionID: updated.id, at: now)
        let since = now.addingTimeInterval(-max(0, updated.duration))
        phase = .recording(since: since)
        clearStageResult()
        notice = nil
        liveActivity?.listening(since: since)
        saveCrashRecoveryCheckpoint(at: now)
        startMetering()
        Task { await writer.warmUp() }
        let activeDeviceUID = recorder.activeInputDeviceUID
        let whisperEnabled = whisperModeEnabled
        let live = LiveWriting(
            listen: { [weak self, writer] samples, shouldYield in
                let prepared = WhisperAudioPreprocessor.apply(samples, enabled: whisperEnabled).samples
                let speakerCond: SpeakerConditioning?
                if writer.hasSpeakerConditioning, let self {
                    speakerCond = await self.prepareSpeakerConditioning(
                        samples: prepared,
                        deviceUID: activeDeviceUID
                    )
                } else {
                    speakerCond = nil
                }
                return try await writer.hear(
                    prepared,
                    speakerConditioning: speakerCond,
                    shouldYield: shouldYield
                )
            },
            polish: polish,
            rule: LiveTake(parameters: whisperEnabled ? .whisper : LiveTake.Parameters())
        )
        checkLiveSpeaker(live, deviceUID: activeDeviceUID)
        live.hasReader = hasReader
        self.live = live
        listening = Task {
            for await samples in heard { live.hear(samples) }
        }
        if stopOnStart {
            if pauseOnStart { heldTakeID = recordingID }
            await finish()
        }
    }

    func finish() async {
        clearHoldHint()
        if phase == .starting { stopOnStart = true; return }
        press = PressRule()
        let activeCapture: Bool
        switch phase {
        case .recording, .paused: activeCapture = true
        case .idle, .starting: activeCapture = false
        }
        guard activeCapture, var take = current else { return }
        recorder.setPaused(false)
        _ = pauseState.finish(at: .now)
        let capturedFlags = activeMomentFlags
        activeMomentFlags = []
        continuationBaseDuration = 0

        if let uid = recorder.activeInputDeviceUID {
            if hasEnrolledVoice && takeDeviceUIDs[take.id] != uid {
                takeDeviceUIDs[take.id] = nil
            } else {
                takeDeviceUIDs[take.id] = uid
            }
        }

        // Ghost Mode: RAM-only transcription, zero bytes persisted to TakeStore/Crash/Stats/Vault.
        if activeGhostTake?.id == take.id, let ghostURL = activeGhostAudioURL {
            activeGhostTake = nil
            activeGhostAudioURL = nil
            stopMetering()
            let segmentDuration = recorder.stop()
            let stoppedAt = ContinuousClock.now
            let live = live
            let listening = listening
            self.live = nil
            self.listening = nil
            current = nil
            phase = .idle
            let sound = HeldSound(url: ghostURL, deviceUID: takeDeviceUIDs.removeValue(forKey: take.id))
            guard segmentDuration >= Self.shortestTake else {
                try? FileManager.default.removeItem(at: ghostURL)
                live?.cancel()
                liveActivity?.cancel()
                show(.message(String(localized: "Recording too short. Try again.")))
                return
            }
            await listening?.value
            let heard = await live?.finish()
            take.duration = segmentDuration
            if !capturedFlags.isEmpty { take.momentFlags = capturedFlags }
            await writeGhost(take, sound: sound, since: stoppedAt, heard: heard)
            return
        }

        let isContinuation = continuingID == take.id && take.pendingContinuation != nil
        stopMetering()
        let capture = voiceLockCaptureNumber
        var segmentDuration = recorder.stop()
        if let cut = quietCut {
            // Stopped after a silence nobody answered for: keep the take up
            // to a moment after its last sound.
            quietCut = nil
            let file = isContinuation
                ? take.pendingContinuation.map { store.audioFolder.appending(path: $0.audioFileName) }
                : store.audioURL(for: take)
            if let file, cut < segmentDuration, let kept = try? WaveFileWriter.cut(file, keepingSeconds: cut) {
                segmentDuration = kept
            }
        }
        let stoppedAt = ContinuousClock.now
        let live = live
        let listening = listening
        self.live = nil
        self.listening = nil
        current = nil
        phase = .idle
        try? crashRecoveryStore.markCleanFinish(id: take.id)
        guard segmentDuration >= Self.shortestTake else {
            live?.cancel()
            if isContinuation {
                clearPendingContinuation(for: take.id, removeFile: true)
                continuingID = nil
            } else {
                store.delete(take.id)
            }
            takeDeviceUIDs.removeValue(forKey: take.id)
            liveActivity?.cancel()
            show(.message(String(localized: "Recording too short. Try again.")))
            return
        }
        if isContinuation {
            if !capturedFlags.isEmpty {
                pendingFlagsByTake[take.id] = capturedFlags
            }
            let baseDuration = take.pendingContinuation?.baseDuration ?? take.duration
            liveActivity?.writing(duration: baseDuration + segmentDuration)
            await listening?.value
            if let shown = live?.text, !shown.isEmpty { drafts[take.id] = shown }
            let heard = await live?.finish()
            await finishContinuation(take.id, since: stoppedAt, heard: heard, capture: capture)
            if continuingID == take.id { continuingID = nil }
        } else {
            take.duration = segmentDuration
            if !capturedFlags.isEmpty {
                take.momentFlags = capturedFlags
            }
            store.update(take)
            liveActivity?.writing(duration: take.duration)
            // The recorder has stopped, so its stream ends: wait until the page
            // has heard all of it, then ask for the last words.
            await listening?.value
            if let shown = live?.text, !shown.isEmpty { drafts[take.id] = shown }
            let heard = await live?.finish()
            await write(take.id, since: stoppedAt, heard: heard, capture: capture)
        }
    }

    /// Writes a Ghost Mode take. Its words go to the stage and nowhere else,
    /// and its sound is deleted, unless the words could not be written: then
    /// both wait there for another try. Voice Lock filters them like any
    /// other words, and learns nothing from them.
    private func writeGhost(
        _ take: Take, sound: HeldSound, since stoppedAt: ContinuousClock.Instant, heard: LiveWriting.Heard?
    ) async {
        var take = take
        let work = recognition(of: sound.url, heard: heard, duration: take.duration, deviceUID: sound.deviceUID)
        let background = BackgroundAllowance(name: "Writing a take") { work.cancel() }
        defer { background.end() }
        let verdict: Verdict
        var nothingHeard = false
        do {
            let words = try await work.value
            nothingHeard = words.text.isEmpty && !words.usedSpeakerConditioning
            verdict = await acceptedWords(
                words, audio: sound.url, deviceUID: sound.deviceUID, capture: nil,
                locked: take.voiceLockDeviceKey != nil
            )
        } catch {
            verdict = .refused(Self.describe(error))
        }
        if case let .refused(reason?) = verdict {
            take.state = .failed(reason)
            if isPastStage(take) {
                try? FileManager.default.removeItem(at: sound.url)
                show(.message(reason), for: 4)
            } else {
                stage(take, ghost: true, sound: sound)
            }
            liveActivity?.failed(duration: take.duration)
            return
        }
        try? FileManager.default.removeItem(at: sound.url)
        if stageResult?.id == take.id { clearStageResult() }
        guard case let .accepted(text, _) = verdict else {
            // No recording is left in History to say why there are no words.
            show(.message(nothingHeard
                ? String(localized: "No words were heard in this recording.")
                : String(localized: "That was not your voice. Nothing was written.")), for: 3)
            if phase == .idle { liveActivity?.cancel() }
            return
        }
        take.text = text
        take.state = take.text.isEmpty ? .silent : .written
        take.writtenIn = Self.seconds(stoppedAt.duration(to: .now))
        if take.hasWords {
            if copiesEachTake {
                autoCopy(take.text)
                show(.copied)
            }
            wordsArrived += 1
            if !isPastStage(take) { stage(take, ghost: true) }
            lastDictationSummary = (take.recordedAt, take.text)
        } else {
            show(.message(String(localized: "No words were heard in this recording.")), for: 3)
        }
        liveActivity?.written(wordCount: Self.wordCount(take.text), copied: copiesEachTake && take.hasWords, duration: take.duration)
    }

    /// Whether a later take's result is on the stage already. An earlier one
    /// that was slower to write does not push it off.
    private func isPastStage(_ take: Take) -> Bool {
        stageResult.map { $0.recordedAt > take.recordedAt } ?? false
    }

    /// Tries once more to write the Ghost Mode take on the stage.
    func retryGhost() async {
        guard var take = stageResult, case .failed = take.state, let sound = stageSound else { return }
        // The sound is the writing's now: nothing that clears the stage may
        // delete it from under the engine.
        stageSound = nil
        take.state = .writing
        stage(take, ghost: true)
        await writeGhost(take, sound: sound, since: .now, heard: nil)
    }

    /// Sound left in the temporary folder by an app that was closed before it
    /// could delete it: a Ghost Mode take, a recording held behind Undo, a
    /// lesson for Voice Lock. Only at launch, when nothing is recorded.
    static func removeLeftSound(in folder: URL = FileManager.default.temporaryDirectory) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let prefixes = [ghostSoundPrefix, discardedSoundPrefix, lessonSoundPrefix]
        for name in names where prefixes.contains(where: name.hasPrefix) {
            try? FileManager.default.removeItem(at: folder.appending(path: name))
        }
    }

    private static let ghostSoundPrefix = "ghost-"
    private static let discardedSoundPrefix = "ramble-discard-"
    private static let lessonSoundPrefix = "openramble-teach-"

    private struct PendingDiscard {
        let take: Take
        let heldAudioURL: URL
        let originalAudioName: String
        let deviceUID: String?
    }

    private var pendingDiscard: PendingDiscard?
    private var discardHoldTask: Task<Void, Never>?
    /// How long a discarded recording is held behind Undo before deleting.
    var discardHoldDuration: Duration = .seconds(5)

    /// Stops recording and throws the take away, holding non-continuation audio
    /// behind Undo for five seconds before permanent deletion.
    func discard() {
        guard (isRecording || isPaused), let take = current else { return }
        clearHoldHint()
        press = PressRule()
        recorder.setPaused(false)
        _ = pauseState.cancel(at: .now)
        activeMomentFlags = []
        continuationBaseDuration = 0
        let isContinuation = continuingID == take.id
        stopMetering()
        live?.cancel()
        live = nil
        listening = nil
        current = nil
        continuingID = nil
        phase = .idle
        liveActivity?.cancel()
        if activeGhostTake?.id == take.id {
            let ghostURL = activeGhostAudioURL
            activeGhostTake = nil
            activeGhostAudioURL = nil
            recorder.discard()
            if let ghostURL { try? FileManager.default.removeItem(at: ghostURL) }
            takeDeviceUIDs.removeValue(forKey: take.id)
            return
        }
        try? crashRecoveryStore.remove(id: take.id)
        if isContinuation {
            recorder.discard()
            clearPendingContinuation(for: take.id, removeFile: true)
            takeDeviceUIDs.removeValue(forKey: take.id)
            return
        }
        finalizePendingDiscard()
        let duration = recorder.stop()
        let deviceUID = takeDeviceUIDs.removeValue(forKey: take.id)
        let originalURL = store.audioURL(for: take)
        let audioName = take.audioFileName
        var heldURL: URL?
        if let originalURL, FileManager.default.fileExists(atPath: originalURL.path),
           audioName != nil, duration >= Self.shortestTake {
            let tempURL = FileManager.default.temporaryDirectory
                .appending(path: "\(Self.discardedSoundPrefix)\(UUID().uuidString).wav")
            if (try? FileManager.default.moveItem(at: originalURL, to: tempURL)) != nil {
                heldURL = tempURL
            }
        }
        store.delete(take.id)
        if let heldURL, let audioName {
            var heldTake = take
            heldTake.duration = duration
            heldTake.state = .writing
            pendingDiscard = PendingDiscard(
                take: heldTake,
                heldAudioURL: heldURL,
                originalAudioName: audioName,
                deviceUID: deviceUID
            )
            show(.discardUndo, for: 5.0)
            let wait = discardHoldDuration
            discardHoldTask = Task { [weak self] in
                try? await Task.sleep(for: wait)
                guard !Task.isCancelled else { return }
                self?.finalizePendingDiscard()
            }
        }
    }

    /// Restores a recently discarded recording during the Undo window and writes it.
    func undoDiscard() {
        guard let held = pendingDiscard else { return }
        pendingDiscard = nil
        discardHoldTask?.cancel()
        discardHoldTask = nil
        dismissNotice()
        let dest = store.audioFolder.appending(path: held.originalAudioName)
        guard FileManager.default.fileExists(atPath: held.heldAudioURL.path),
              (try? FileManager.default.moveItem(at: held.heldAudioURL, to: dest)) != nil else {
            try? FileManager.default.removeItem(at: held.heldAudioURL)
            return
        }
        var restored = held.take
        restored.audioFileName = held.originalAudioName
        store.insert(restored)
        if let uid = held.deviceUID {
            takeDeviceUIDs[restored.id] = uid
        }
        Task { await write(restored.id, since: .now) }
    }

    func finalizePendingDiscard() {
        discardHoldTask?.cancel()
        discardHoldTask = nil
        if let held = pendingDiscard {
            try? FileManager.default.removeItem(at: held.heldAudioURL)
            pendingDiscard = nil
        }
    }

    /// Deletes a take, cancelling any in-flight transcription for it first.
    func delete(_ id: Take.ID) {
        if stageResult?.id == id { clearStageResult() }
        if heldTakeID == id { endHoldSession() }
        activeWrites[id]?.cancel()
        activeWrites[id] = nil
        backgroundPaused.remove(id)
        progress[id] = nil
        drafts[id] = nil
        if continuingID == id { continuingID = nil }
        store.delete(id)
        dismissCrashDraft(id)
    }

    /// Retries writing and merging a continuation segment kept on disk.
    func retryContinuation(_ id: Take.ID) async {
        guard continuingID != id else { return }
        await finishContinuation(id)
    }

    /// Throws away an unmerged continuation segment while keeping the original take.
    func discardPendingContinuation(_ id: Take.ID) {
        guard !writing.contains(id), current?.id != id, continuingID != id else { return }
        clearPendingContinuation(for: id, removeFile: true)
    }

    private func clearPendingContinuation(for id: Take.ID, removeFile: Bool) {
        guard var saved = store.take(id), let pending = saved.pendingContinuation else { return }
        if removeFile {
            try? FileManager.default.removeItem(at: store.audioFolder.appending(path: pending.audioFileName))
        }
        saved.pendingContinuation = nil
        store.update(saved)
        dismissCrashDraft(id)
    }

    // MARK: - Writing

    /// Writes a take's words: after recording, for a file, or after a
    /// failure. `heard` is what the page heard while the take was spoken;
    /// without it the take's file is recognized whole.
    func write(
        _ id: Take.ID, since stoppedAt: ContinuousClock.Instant = .now, heard: LiveWriting.Heard? = nil,
        copies: Bool = true, capture: UInt64? = nil
    ) async {
        guard store.take(id) != nil, !writing.contains(id) else { return }
        if heard != nil {
            await performWrite(id, since: stoppedAt, heard: heard, copies: copies, capture: capture)
            return
        }
        // Serialize file writes so multiple big files run one after another
        // instead of competing for the engine and memory.
        let previous = writeTail
        let job = Task { @MainActor [weak self] in
            await previous?.value
            guard let self else { return }
            await self.performWrite(id, since: stoppedAt, heard: nil, copies: copies, capture: capture)
        }
        writeTail = job
        await job.value
    }

    private func performWrite(
        _ id: Take.ID,
        since stoppedAt: ContinuousClock.Instant,
        heard: LiveWriting.Heard?,
        copies: Bool,
        capture: UInt64?
    ) async {
        defer {
            drafts[id] = nil
            progress[id] = nil
            activeWrites[id] = nil
            backgroundPaused.remove(id)
            updateIdleTimer()
        }
        guard var take = store.take(id), !writing.contains(id), take.voiceLockSuppressed != true,
              take.pendingContinuation == nil else { return }
        let before = take
        guard let audio = store.audioURL(for: take) else {
            take.state = .failed(String(localized: "The recording is missing."))
            store.update(take)
            liveActivity?.failed(duration: take.duration)
            return
        }
        writing.insert(id)
        updateIdleTimer()
        defer {
            writing.remove(id)
            updateIdleTimer()
        }
        take.state = .writing
        store.update(take)

        // Writing finishes if the person switches away briefly; if a long file
        // outlives iOS's background allowance, pause cleanly rather than letting
        // the system terminate the app, and resume on return to the foreground.
        let background = BackgroundAllowance(name: "Writing a take") { [weak self] in
            Task { @MainActor [weak self] in
                self?.pauseForBackground(id)
            }
        }
        defer { background.end() }

        let lockedKey = take.voiceLockDeviceKey
        let recordedDeviceUID = takeDeviceUIDs.removeValue(forKey: id) ?? (capture == nil ? lockedKey : nil)
        let onProgress: @Sendable (FileTranscriptionProgress) -> Void = { [weak self] update in
            Task { @MainActor [weak self] in
                self?.applyProgress(update, to: id)
            }
        }
        let work = recognition(
            of: audio, heard: heard, duration: take.duration, deviceUID: recordedDeviceUID,
            isMicrophone: take.source == .microphone && take.fromKeyboard != true, onProgress: onProgress
        )
        activeWrites[id] = work

        do {
            let words = try await work.value
            // Finish the decision before exposing a written take to the keyboard.
            guard store.take(id) != nil else { return }
            let microphone = lockedKey != nil || (take.source == .microphone && take.fromKeyboard != true)
            let verdict: Verdict
            if microphone {
                verdict = await acceptedWords(
                    words, audio: audio, deviceUID: recordedDeviceUID, capture: capture, locked: lockedKey != nil
                )
            } else {
                verdict = .accepted(words.text, words.heard)
            }
            if case let .refused(reason?) = verdict { show(.message(reason), for: 3) }
            guard var current = store.take(id) else { return }
            dismissCrashDraft(id)
            guard case let .accepted(finalText, finalHeard) = verdict else {
                // The lock can miss its own person, so a new recording keeps
                // its sound and none of the words. A rewrite must leave the
                // saved text, audio and timestamps exactly as they were.
                if before.state == .writing && !before.hasWords {
                    current.state = .silent
                    current.voiceLockDeviceKey = current.voiceLockDeviceKey ?? lockedKey ?? VoiceLockProfileStore.deviceKey(for: recordedDeviceUID)
                    if current.duration == 0 { current.duration = words.audioDuration }
                    store.update(current)
                    if keepDictations == .never { store.delete(id) }
                } else {
                    store.update(before)
                }
                if keyboardTake?.id == id { keyboardTake = nil }
                if heldTakeID == id { endHoldSession() }
                syncKeyboardSnapshot()
                if phase == .idle { liveActivity?.cancel() }
                return
            }
            current.text = finalText
            current.state = finalText.isEmpty ? .silent : .written
            if current.duration == 0 { current.duration = words.audioDuration }
            current.writtenIn = Self.seconds(stoppedAt.duration(to: .now))
            store.update(current)
            store.setTimes(finalHeard, for: current.id)
            syncKeyboardSnapshot()
            let forKeyboard = keyboardTake?.id == id && current.hasWords
            let keyboardField = keyboardTake?.field
            if keyboardTake?.id == id { keyboardTake = nil }
            if forKeyboard {
                KeyboardBridge.writePendingInsertion(current.text, container: keyboardContainer, field: keyboardField)
            }
            let copied = copies && current.hasWords && copiesEachTake && current.source == .microphone
                && current.fromKeyboard != true
            if copied {
                autoCopy(current.text)
            }
            if forKeyboard {
                show(.message(String(localized: "Done. Go back to your app; the text is on the keyboard.")))
            } else if copied {
                show(.copied)
            }
            if current.hasWords {
                wordsArrived += 1
                lastWritten = current.id
                if keepDictations == .never { stage(current, ghost: false) }
                lastDictationSummary = (current.recordedAt, current.text)
                // A take written again was counted the first time.
                if before.writtenIn == nil || before.text.isEmpty { recordStatsIfAllowed(for: current) }
                autoExportToMarkdownVaultIfEnabled(for: current)
            } else if capture == voiceLockCaptureNumber, phase == .idle {
                show(.message(String(localized: "No words were heard in this recording.")), for: 3)
            }
            if keepDictations == .never {
                store.delete(current.id)
            } else if let maxAge = keepDictations.maxAgeSeconds {
                prune(olderThan: maxAge)
            }
            syncKeyboardSnapshot()
            liveActivity?.written(wordCount: Self.wordCount(current.text), copied: copied, duration: current.duration)
        } catch {
            // If deleted mid-write or paused because iOS background time ran out,
            // keep the take quiet (.writing) so returning to the app resumes it.
            guard var current = store.take(id) else { return }
            if backgroundPaused.contains(id) {
                current.state = .writing
                store.update(current)
                return
            }
            let message = Self.describe(error)
            current.state = .failed(message)
            store.update(current)
            if capture == voiceLockCaptureNumber, phase == .idle {
                show(.message(message), for: 4)
            }
            liveActivity?.failed(duration: current.duration)
        }
    }

    private func pauseForBackground(_ id: Take.ID) {
        guard writing.contains(id) else { return }
        backgroundPaused.insert(id)
        activeWrites[id]?.cancel()
    }

    /// The words of a sound: cleaned from what the page heard while it was
    /// spoken, or recognized whole. New recordings, additions and Ghost Mode
    /// all begin here and go on to `acceptedWords`.
    private func recognition(
        of audio: URL, heard: LiveWriting.Heard?, duration: TimeInterval, deviceUID: String?,
        isMicrophone: Bool = true, onProgress: @escaping @Sendable (FileTranscriptionProgress) -> Void = { _ in }
    ) -> Task<Writer.Words, any Error> {
        let polish = polish
        let writer = writer
        return Task {
            if let heard {
                return Writer.Words(
                    text: await Task.detached { polish(heard.text, words: heard.words) }.value,
                    heard: heard.words.map(TimedWord.init),
                    audioDuration: duration,
                    usedSpeakerConditioning: heard.usedSpeakerConditioning
                )
            }
            let conditioning = isMicrophone && writer.hasSpeakerConditioning
                ? await prepareSpeakerConditioning(audioURL: audio, deviceUID: deviceUID) : nil
            try Task.checkCancellation()
            return try await writer.write(
                fileURL: audio, polish: polish, speakerConditioning: conditioning, onProgress: onProgress
            )
        }
    }

    private enum Verdict {
        case accepted(String, [TimedWord])
        /// None of the words are the owner's, or, with the reason, the lock
        /// had no way to tell.
        case refused(String?)
    }

    /// One decision for new recordings, additions and Ghost Mode. Only the
    /// owner's words and their matching timestamps may reach the person,
    /// History or the keyboard.
    private func acceptedWords(
        _ words: Writer.Words, audio: URL, deviceUID: String?, capture: UInt64?, locked: Bool
    ) async -> Verdict {
        let all = Verdict.accepted(words.text, words.heard)
        let requiresMatch = locked || hasEnrolledVoice
        guard requiresMatch || voiceLockEnabled else { return all }
        if words.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return requiresMatch || words.usedSpeakerConditioning ? .refused(nil) : all
        }
        let result = await evaluateVoiceLockWords(
            audioURL: audio, words: words.heard, deviceUID: deviceUID, capture: capture
        )
        switch result {
        case .suppressAll:
            return .refused(nil)
        case .passThrough(let reason):
            guard requiresMatch && reason != .speakerMatched else { return all }
            if reason == .microphoneChanged || reason == .profileNotReady {
                return .refused(String(localized: "Teach Voice Lock this microphone before dictating."))
            } else if reason == .similarityUnavailable {
                return .refused(String(localized: "Voice Lock is unavailable. Check Voice Lock in Settings."))
            }
            return .refused(nil)
        case .keepSubset(let indices):
            let kept = indices.compactMap { words.heard.indices.contains($0) ? words.heard[$0] : nil }
            let raw = kept.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }.joined(separator: " ")
            guard !raw.isEmpty else { return .refused(nil) }
            let polish = polish
            let timed = kept.map { ASRResult.Word(text: $0.text, start: $0.start, end: $0.end) }
            let clean = await Task.detached(priority: .userInitiated) { polish(raw, words: timed) }.value
            return clean.isEmpty ? .refused(nil) : .accepted(clean, kept)
        }
    }

    private func applyProgress(_ update: FileTranscriptionProgress, to id: Take.ID) {
        guard writing.contains(id) else { return }
        if update.fraction > 0 {
            progress[id] = update.fraction
        }
        if update.audioDuration > 0, var take = store.take(id), take.duration == 0 {
            take.duration = update.audioDuration
            store.update(take)
        }
        if !update.text.isEmpty, let take = store.take(id),
           take.voiceLockDeviceKey == nil, take.pendingContinuation?.voiceLockDeviceKey == nil,
           !(voiceLockEnabled && (take.source == .microphone || take.pendingContinuation != nil)) {
            drafts[id] = update.text
        }
    }

    /// Recognizes a take's recording once more: its words came out wrong, or
    /// the person has taught the app a word since. The new words replace the
    /// old ones, edits included, which is why the page asks first. The
    /// clipboard is left alone. If it fails, the take keeps the words it had.
    func writeAgain(_ id: Take.ID) async {
        guard let before = store.take(id), before.state != .writing, before.pendingContinuation == nil else { return }
        await write(id, copies: false)
        guard before.state == .written, case .failed = store.take(id)?.state else { return }
        store.update(before)
        show(.message(String(localized: "The dictation could not be written again. Its words are as they were.")), for: 3)
    }

    /// Opens an audio or video file the person chose or shared and writes it
    /// like a take. Returns the take as it ended, written or queued.
    @discardableResult
    func open(file: URL) async -> Take? {
        let takeID = UUID()
        let audioFolder = store.audioFolder
        let stagedName: String
        do {
            stagedName = try await Self.stageImportedFile(from: file, id: takeID, into: audioFolder)
        } catch {
            show(.message(String(localized: "That file could not be opened. \(Self.describe(error))")), for: 3.5)
            return nil
        }
        let take = Take(id: takeID, duration: 0, state: .writing, audioFileName: stagedName, source: .file)
        store.insert(take)
        // A file shared on cold launch can arrive before the model finishes
        // opening. Leave it queued as `.writing` so `modelBecameReady` picks
        // it up automatically instead of failing immediately.
        guard isModelOpen else {
            return store.take(take.id)
        }
        await write(take.id)
        return store.take(take.id)
    }

    /// Imports every audio or video file left by the Share Extension in the
    /// shared App Group container.
    func importPendingSharedFiles(container: URL? = nil) async {
        guard !drainingShared else { return }
        drainingShared = true
        defer { drainingShared = false }
        let pending = SharedImports.listPending(container: container)
        for url in pending {
            _ = await open(file: url)
        }
    }

    /// Brings in the takes spoken into the dictation keyboard since the app
    /// was last open. One the keyboard wrote arrives with its words and their
    /// times; one it could not finish is written here, like any take whose
    /// writing was interrupted. The clipboard is left alone: these words
    /// already went where the person was typing.
    func importKeyboardTakes() async {
        pendingKeyboardImport?.cancel()
        await collectKeyboardTakes()
        guard let folder = KeyboardTakes.folder(container: keyboardContainer),
              KeyboardTakes.hasUnfinishedAudio(in: folder) else { return }
        // The keyboard can still be writing its note when History becomes
        // active. Pick it up promptly, or recover a file after it settles.
        pendingKeyboardImport = Task { [weak self] in
            for delay in [Duration.milliseconds(450), .seconds(KeyboardTakes.settled)] {
                do { try await Task.sleep(for: delay) } catch { return }
                guard !Task.isCancelled else { return }
                await self?.collectKeyboardTakes()
                if !KeyboardTakes.hasUnfinishedAudio(in: folder) { break }
            }
        }
    }

    private func collectKeyboardTakes() async {
        guard let folder = KeyboardTakes.folder(container: keyboardContainer) else { return }
        KeyboardTakes.removeLateNotes(in: folder)
        var unwritten: [Take.ID] = []
        for waiting in KeyboardTakes.waiting(in: folder) {
            guard store.take(waiting.id) == nil else {
                KeyboardTakes.remove(waiting.id, in: folder)
                continue
            }
            let audio = store.newAudioURL(for: waiting.id)
            try? FileManager.default.removeItem(at: audio)
            // A recording that cannot be moved stays where it is, for next time.
            guard (try? FileManager.default.moveItem(at: waiting.audio, to: audio)) != nil else { continue }
            KeyboardTakes.remove(waiting.id, in: folder)
            var take = Take(
                id: waiting.id, recordedAt: waiting.recordedAt, duration: waiting.note?.duration ?? 0,
                audioFileName: audio.lastPathComponent
            )
            take.fromKeyboard = true
            guard let note = waiting.note else {
                // The keyboard was ended before it could finish the file.
                try? WaveFileWriter.mend(audio)
                store.insert(take)
                unwritten.append(take.id)
                continue
            }
            take.text = note.text
            take.state = note.text.isEmpty ? .silent : .written
            take.writtenIn = note.writtenIn
            store.insert(take)
            store.setTimes(note.heard, for: take.id)
        }
        syncKeyboardSnapshot()
        // Without the model they wait as `.writing`, and are written when it opens.
        guard isModelOpen else { return }
        for id in unwritten { await write(id) }
    }

    func reportFilePickerFailure(_ error: any Error) {
        show(.message(String(localized: "That file could not be opened. \(Self.describe(error))")), for: 3.5)
    }

    func copy(_ take: Take) {
        guard take.hasWords, take.voiceLockSuppressed != true else { return }
        Clipboard.copy(take.text)
        show(.copied)
    }

    /// Writes a pending continuation segment, appends its audio to the take,
    /// joins the new words onto the existing text, and shifts word timestamps.
    func finishContinuation(
        _ id: Take.ID,
        since stoppedAt: ContinuousClock.Instant = .now,
        heard: LiveWriting.Heard? = nil,
        copies: Bool = true, capture: UInt64? = nil
    ) async {
        guard store.take(id)?.pendingContinuation != nil, !writing.contains(id), current?.id != id else { return }
        if heard != nil {
            await performContinuationWrite(id, since: stoppedAt, heard: heard, copies: copies, capture: capture)
            return
        }
        let previous = writeTail
        let job = Task { @MainActor [weak self] in
            await previous?.value
            guard let self else { return }
            await self.performContinuationWrite(id, since: stoppedAt, heard: nil, copies: copies, capture: capture)
        }
        writeTail = job
        await job.value
    }

    private func performContinuationWrite(
        _ id: Take.ID,
        since stoppedAt: ContinuousClock.Instant,
        heard: LiveWriting.Heard?,
        copies: Bool,
        capture: UInt64?
    ) async {
        defer {
            drafts[id] = nil
            progress[id] = nil
            activeWrites[id] = nil
            backgroundPaused.remove(id)
            updateIdleTimer()
        }
        guard let take = store.take(id), take.pendingContinuation != nil, take.voiceLockSuppressed != true, !writing.contains(id) else { return }
        guard let partURL = store.pendingAudioURL(for: take) else {
            clearPendingContinuation(for: id, removeFile: false)
            liveActivity?.failed(duration: take.duration)
            show(.message(String(localized: "The new recording is missing.")), for: 3)
            return
        }
        writing.insert(id)
        updateIdleTimer()
        defer {
            writing.remove(id)
            updateIdleTimer()
        }

        let background = BackgroundAllowance(name: "Continuing a take") { [weak self] in
            Task { @MainActor [weak self] in
                self?.pauseForBackground(id)
            }
        }
        defer { background.end() }

        let lockedKey = take.pendingContinuation?.voiceLockDeviceKey
        let recordedDeviceUID = takeDeviceUIDs.removeValue(forKey: id) ?? (capture == nil ? lockedKey : nil)
        let onProgress: @Sendable (FileTranscriptionProgress) -> Void = { [weak self] update in
            Task { @MainActor [weak self] in
                self?.applyProgress(update, to: id)
            }
        }
        let work = recognition(
            of: partURL, heard: heard, duration: 0, deviceUID: recordedDeviceUID, onProgress: onProgress
        )
        activeWrites[id] = work

        do {
            let added = try await work.value
            let verdict = await acceptedWords(
                added, audio: partURL, deviceUID: recordedDeviceUID, capture: capture, locked: lockedKey != nil
            )
            if case let .refused(reason?) = verdict { show(.message(reason), for: 3) }
            guard case let .accepted(accepted, addedHeard) = verdict else {
                // The addition's sound stays as a recording of its own. If
                // that cannot be saved, it stays the addition it was.
                guard var latest = store.take(id), latest.pendingContinuation == take.pendingContinuation else { return }
                if keepDictations == .never {
                    clearPendingContinuation(for: id, removeFile: true)
                } else {
                    var part = Take(duration: added.audioDuration, state: .silent, audioFileName: partURL.lastPathComponent)
                    part.voiceLockDeviceKey = lockedKey ?? VoiceLockProfileStore.deviceKey(for: recordedDeviceUID)
                    latest.pendingContinuation = nil
                    try store.commitContinuation(latest, separating: part)
                    dismissCrashDraft(id)
                }
                if phase == .idle { liveActivity?.cancel() }
                return
            }
            let trimmedAdded = accepted.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedAdded.isEmpty else {
                clearPendingContinuation(for: id, removeFile: true)
                liveActivity?.cancel()
                show(.message(String(localized: "Nothing new heard.")))
                return
            }

            // Write to a new file. Keep both inputs until the index commits,
            // so a failed save or interrupted merge can be retried exactly once.
            guard store.take(id)?.pendingContinuation == take.pendingContinuation else { return }
            let baseAudioURL = store.audioURL(for: take)
            if take.audioFileName != nil && baseAudioURL == nil { throw CocoaError(.fileNoSuchFile) }
            let mergedURL = store.audioFolder.appending(path: "\(id.uuidString)-\(UUID().uuidString).wav")
            var committed = false
            defer { if !committed { try? FileManager.default.removeItem(at: mergedURL) } }
            let merge = try await Task.detached(priority: .userInitiated) {
                try WaveFileMerger.append(baseURL: baseAudioURL, segmentURL: partURL, to: mergedURL)
            }.value
            try FileManager.default.setAttributes([
                .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication,
            ], ofItemAtPath: mergedURL.path)
            guard var latest = store.take(id), latest.pendingContinuation == take.pendingContinuation else { return }
            let existingText = latest.text
            let existingTimes = store.times(for: id)
            let joined = TakeContinuation.joinText(existing: existingText, addition: trimmedAdded)
            let mergedTimes = TakeContinuation.mergeTimes(
                existing: existingTimes,
                existingText: existingText,
                addition: addedHeard,
                offset: merge.segmentOffset
            )

            let existingChain = rollingChain(for: latest)
            let segmentDuration = max(0, merge.totalDuration - merge.segmentOffset)
            let now = Date.now
            let updatedChain = existingChain.appending(
                createdAt: now.addingTimeInterval(-segmentDuration),
                duration: segmentDuration,
                transcript: trimmedAdded,
                audioRelativePath: mergedURL.lastPathComponent
            )

            latest.text = joined
            latest.duration = merge.totalDuration
            latest.audioFileName = mergedURL.lastPathComponent
            latest.state = joined.isEmpty ? .silent : .written
            latest.voiceLockDeviceKey = latest.voiceLockDeviceKey ?? lockedKey
            latest.pendingContinuation = nil
            latest.speakerSegments = nil
            latest.writtenIn = Self.seconds(stoppedAt.duration(to: .now))
            latest.rambleID = updatedChain.rambleID
            latest.segments = updatedChain.segments
            latest.lastAppendedAt = now
            if let droppedFlags = pendingFlagsByTake.removeValue(forKey: id), !droppedFlags.isEmpty {
                var timeline = MomentFlagTimeline(flags: latest.momentFlags ?? [])
                for flag in droppedFlags {
                    // `flag.offsetSeconds` already includes base duration; keep chronological order.
                    timeline.addFlag(at: max(0, flag.offsetSeconds), label: flag.label, createdAt: flag.createdAt)
                }
                latest.momentFlags = timeline.flags
            }
            try store.commitContinuation(latest)
            committed = true
            dismissCrashDraft(id)
            store.setTimes(mergedTimes, for: latest.id)
            if let baseAudioURL { try? FileManager.default.removeItem(at: baseAudioURL) }
            try? FileManager.default.removeItem(at: partURL)

            syncKeyboardSnapshot()
            let copied = copies && latest.hasWords && copiesEachTake
            if copied {
                autoCopy(latest.text)
                show(.copied)
            }
            wordsArrived += 1
            if latest.hasWords && latest.voiceLockSuppressed != true {
                lastWritten = latest.id
                lastDictationSummary = (latest.recordedAt, latest.text)
                recordStatsIfAllowed(for: Take(
                    recordedAt: now, duration: segmentDuration, text: trimmedAdded, state: .written
                ))
                autoExportToMarkdownVaultIfEnabled(for: latest)
            }
            liveActivity?.written(wordCount: Self.wordCount(latest.text), copied: copied, duration: latest.duration)
        } catch {
            guard let current = store.take(id) else { return }
            if backgroundPaused.contains(id) {
                return
            }
            liveActivity?.failed(duration: current.duration)
            show(.message(String(localized: "The new part could not be written. \(Self.describe(error))")), for: 3.5)
        }
    }

    private func writeUnfinished() async {
        for take in store.unfinished where take.id != current?.id && take.id != continuingID && !writing.contains(take.id) {
            if take.pendingContinuation != nil {
                await finishContinuation(take.id, copies: !interrupted.contains(take.id))
            } else {
                // What was said before the app was closed does not replace
                // what is on the clipboard now.
                await write(take.id, copies: !interrupted.contains(take.id))
            }
        }
    }

    // MARK: - Voice Lock (main app only)

    private func prepareSpeakerConditioning(
        samples: [Float],
        deviceUID: String?
    ) async -> SpeakerConditioning? {
        guard !samples.isEmpty,
              voiceLockEnabled,
              let backend = voiceLockBackend,
              backend.isModelReady(),
              let fddtFn = backend.voiceFDDT,
              let profile = voiceLockProfile(forDeviceUID: deviceUID),
              profile.isReady(requiredSeconds: voiceLockGate.requiredEnrolledSeconds),
              profile.enrolledDeviceUID == deviceUID else {
            return nil
        }
        let embedding = profile.embedding
        guard let fddt = await fddtFn(samples, embedding) else { return nil }
        return SpeakerConditioning(ownerEmbedding: embedding, fddt: fddt)
    }

    private func prepareSpeakerConditioning(
        audioURL: URL,
        deviceUID: String?
    ) async -> SpeakerConditioning? {
        guard voiceLockEnabled,
              let backend = voiceLockBackend,
              backend.isModelReady(),
              backend.voiceFDDT != nil,
              let profile = voiceLockProfile(forDeviceUID: deviceUID),
              profile.isReady(requiredSeconds: voiceLockGate.requiredEnrolledSeconds),
              profile.enrolledDeviceUID == deviceUID else {
            return nil
        }
        let samples: [Float]
        do {
            samples = try await Task.detached(priority: .userInitiated) {
                try AudioFileReader().samples(from: audioURL)
            }.value
        } catch {
            return nil
        }
        guard !samples.isEmpty else { return nil }
        return await prepareSpeakerConditioning(samples: samples, deviceUID: deviceUID)
    }

    private var captureVoiceLockKey: String? {
        hasEnrolledVoice ? VoiceLockProfileStore.deviceKey(for: recorder.activeInputDeviceUID) : nil
    }

    private var hasEnrolledVoice: Bool {
        voiceLockEnabled && voiceLockProfiles.values.contains { $0.isReady }
    }

    private func checkLiveSpeaker(_ live: LiveWriting, deviceUID: String?) {
        guard hasEnrolledVoice else { return }
        live.previewCheck = { [weak self] samples, words in
            guard let self, self.recorder.activeInputDeviceUID == deviceUID,
                  let backend = self.voiceLockBackend, backend.isModelReady(),
                  self.voiceLockProfile(forDeviceUID: deviceUID)?.isReady == true else { return false }
            let times = words.map { TimedWord(text: $0.text, start: $0.start, end: $0.end) }
            let verdict = await self.checkSpeaker(samples, words: times, deviceUID: deviceUID,
                                                 backend: backend, capture: nil)
            // A mixed preview can change at the next recognition pass. Publish
            // only the filtered final words when the whole piece isn't a match.
            return verdict == .passThrough(.speakerMatched) && self.recorder.activeInputDeviceUID == deviceUID
        }
    }

    private func evaluateVoiceLockWords(
        audioURL: URL, words: [TimedWord], deviceUID: String?, capture: UInt64?
    ) async -> VoiceLockWordFilterResult {
        guard let backend = voiceLockBackend, backend.isModelReady() else {
            return .passThrough(.similarityUnavailable)
        }
        let samples: [Float]
        do {
            samples = try await Task.detached(priority: .userInitiated) {
                try AudioFileReader().samples(from: audioURL)
            }.value
        } catch {
            return .passThrough(.similarityUnavailable)
        }
        guard !samples.isEmpty else { return .passThrough(.similarityUnavailable) }

        return await checkSpeaker(samples, words: words, deviceUID: deviceUID, backend: backend, capture: capture)
    }

    private func checkSpeaker(
        _ samples: [Float], words: [TimedWord], deviceUID: String?, backend: VoiceLockBackend, capture: UInt64?
    ) async -> VoiceLockWordFilterResult {
        let key = VoiceLockProfileStore.deviceKey(for: deviceUID)
        let currentProfile = voiceLockProfiles[key]
        let hadOtherDeviceProfile = currentProfile == nil && !voiceLockProfiles.isEmpty
        let gate = voiceLockGate
        let stats = await Task.detached(priority: .userInitiated) {
            VoiceLockGate.analyzeAudio(samples: samples)
        }.value

        let failOpenReason: VoiceLockKeepReason? = if hadOtherDeviceProfile {
            .microphoneChanged
        } else {
            gate.precheckFailOpen(
                stats: stats,
                activeDeviceUID: deviceUID,
                profile: currentProfile
            )
        }
        if let failOpenReason {
            // A new route must be taught explicitly. A nearby voice must
            // never become the enrolled owner simply by switching microphones.
            if !hasEnrolledVoice, voiceLockEnabled, let capture, capture > voiceLockRevokedThrough,
               (failOpenReason == .profileNotReady || failOpenReason == .microphoneChanged),
               gate.isCleanEnrollmentCandidate(stats: stats) {
                scheduleBackgroundVoiceLockEnrollment(
                    audio: samples,
                    stats: stats,
                    deviceUID: deviceUID,
                    backend: backend,
                    capture: capture
                )
            }
            return .passThrough(failOpenReason)
        }

        guard let enrolledEmbedding = currentProfile?.embedding else {
            return .passThrough(.profileNotReady)
        }

        if !words.isEmpty,
           let scanFn = backend.voiceScan,
           let scanned = await scanFn(samples, enrolledEmbedding) {
            let timedWords = words.map {
                VoiceLockTimedWord(
                    startSeconds: max(0.0, $0.start),
                    endSeconds: max(max(0.0, $0.start), $0.end)
                )
            }
            return gate.viterbiFilterWords(
                enabled: true,
                stats: stats,
                activeDeviceUID: deviceUID,
                profile: currentProfile,
                words: timedWords,
                wholeSimilarity: scanned.wholeSimilarity,
                stepSimilarities: scanned.stepSimilarities
            )
        }

        let similarity = await backend.voiceSimilarity(samples, enrolledEmbedding)
        switch gate.evaluate(
            stats: stats,
            wholeSimilarity: similarity?.whole,
            maxSubWindowSimilarity: similarity?.maxSubWindow,
            activeDeviceUID: deviceUID,
            profile: currentProfile
        ) {
        case let .keep(reason):
            return .passThrough(reason)
        case let .suppressStranger(score):
            return .suppressAll(score: score)
        }
    }

    private func scheduleBackgroundVoiceLockEnrollment(
        audio: [Float],
        stats: VoiceLockAudioStats,
        deviceUID: String?,
        backend: VoiceLockBackend,
        capture: UInt64
    ) {
        let previousTask = voiceLockEnrollmentTask
        let gate = voiceLockGate

        voiceLockEnrollmentTask = Task { [weak self] in
            await previousTask?.value
            guard !Task.isCancelled else { return }
            let embedding = await backend.voiceEmbedding(audio)
            guard !Task.isCancelled, let embedding else { return }
            await MainActor.run { [weak self] in
                guard let self,
                      self.voiceLockEnabled,
                      capture > self.voiceLockRevokedThrough else { return }
                let key = VoiceLockProfileStore.deviceKey(for: deviceUID)
                let existing = self.voiceLockProfiles[key]
                guard let updated = gate.enroll(
                    profile: existing,
                    embedding: embedding,
                    stats: stats,
                    activeDeviceUID: deviceUID
                ) else { return }
                if (try? self.voiceLockStore.save(updated)) != nil {
                    self.voiceLockLastEnrolled = max(self.voiceLockLastEnrolled, capture)
                    self.voiceLockProfiles[key] = updated
                    self.voiceLockProfile = updated
                }
            }
        }
    }

    // MARK: - Helpers

    /// Coordinates reading an external file off the main thread so iCloud Drive
    /// and File Provider items materialize cleanly without freezing the UI.
    /// Files already copied into our Inbox or PendingImports are moved in O(1)
    /// rather than duplicated on disk.
    private nonisolated static func stageImportedFile(
        from source: URL,
        id: Take.ID,
        into audioFolder: URL
    ) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }

            let manager = FileManager.default
            let shouldMove = Self.isOwnedTemporaryLocation(source)
            var coordinatorError: NSError?
            var fileError: Error?
            var destinationName = ""

            let coordinator = NSFileCoordinator()
            coordinator.coordinate(readingItemAt: source, options: [], error: &coordinatorError) { coordinated in
                let ext = SharedImports.inferExtension(for: coordinated, preferred: source.pathExtension)
                let destination = audioFolder.appending(path: "\(id.uuidString).\(ext)")
                do {
                    try? manager.removeItem(at: destination)
                    if shouldMove && coordinated.standardizedFileURL == source.standardizedFileURL {
                        try manager.moveItem(at: coordinated, to: destination)
                    } else {
                        try manager.copyItem(at: coordinated, to: destination)
                        if shouldMove { try? manager.removeItem(at: source) }
                    }
                    try? manager.setAttributes([
                        .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication,
                    ], ofItemAtPath: destination.path)
                    destinationName = destination.lastPathComponent
                } catch {
                    fileError = error
                }
            }
            if let fileError { throw fileError }
            if let coordinatorError { throw coordinatorError }
            guard !destinationName.isEmpty else { throw CocoaError(.fileReadUnknown) }
            return destinationName
        }.value
    }

    private nonisolated static func isOwnedTemporaryLocation(_ url: URL) -> Bool {
        let components = url.standardizedFileURL.pathComponents
        if let inboxIndex = components.lastIndex(of: "Inbox"),
           inboxIndex > 0,
           components[inboxIndex - 1] == "Documents" {
            return true
        }
        if components.contains(SharedImports.pendingFolderName) {
            return true
        }
        return false
    }

    private func updateIdleTimer() {
        // Keep the screen awake while a long file is being transcribed in the
        // foreground so auto-lock does not interrupt a 1-hour import.
        UIApplication.shared.isIdleTimerDisabled = hasReader && !writing.isEmpty
    }

    private func startMetering() {
        metering?.cancel()
        quietWatch = LongRecordingWatch()
        quietCut = nil
        quietLastLook = 0
        metering = Task { [weak self] in
            let began = ContinuousClock.now
            var loudest: Float = -.infinity
            var ticks = 0
            while !Task.isCancelled {
                guard let self else { return }
                if self.isPaused {
                    try? await Task.sleep(for: .milliseconds(50))
                    continue
                }
                if self.hasEnrolledVoice, let id = self.recordingID,
                   let uid = self.recorder.activeInputDeviceUID, self.takeDeviceUIDs[id] != uid {
                    await self.finish()
                    self.show(.message(String(localized: "Microphone changed. Check Voice Lock.")))
                    return
                }
                var levels = self.levels
                levels.removeFirst()
                levels.append(self.recorder.level())
                self.levels = levels
                loudest = max(loudest, self.recorder.decibels())
                ticks += 1
                if ticks % 200 == 0 {
                    self.saveCrashRecoveryCheckpoint()
                }
                if ticks % 600 == 0 {
                    self.liveActivity?.stillGoing()
                }
                if ticks % 20 == 0, self.watchesQuietWhileRecording {
                    let seconds = (ContinuousClock.now - began) / .seconds(1)
                    let heard = Self.hears(loudest, whispering: self.whisperModeEnabled)
                    loudest = -.infinity
                    await self.observeQuiet(at: seconds, heard: heard)
                    if !self.isRecording && !self.isPaused { return }
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    private func stopMetering() {
        metering?.cancel()
        metering = nil
        quietWatch = nil
        if notice == .stillRecording { notice = nil }
        levels = Array(repeating: 0, count: Self.levelCount)
    }

    /// One look a second at the take being recorded, `at` seconds into it.
    /// Separate from the meter so tests can drive the clock.
    func observeQuiet(at seconds: TimeInterval, heard: Bool) async {
        guard isRecording, let decision = quietWatch?.observe(at: seconds, heard: heard, otherAppUsesMicrophone: false) else { return }
        quietLastLook = seconds
        switch decision {
        case .none:
            break
        case .ask:
            show(.stillRecording, for: nil)
        case .withdraw:
            if notice == .stillRecording { notice = nil }
        case let .stop(keepingUntil):
            guard let id = recordingID else { return }
            quietCut = keepingUntil
            // Its own task: finishing stops the meter that is asking, and
            // the meter's cancellation must not reach the writing of the take.
            await Task { await self.finish() }.value
            show(.quietStop(id), for: nil)
        }
    }

    /// The person answered Keep going.
    func keepRecording() {
        guard isRecording else { return }
        quietWatch?.keepGoing(at: quietLastLook)
        if notice == .stillRecording { notice = nil }
    }

    /// One tap after a take stopped itself: record more onto it.
    func continueAfterQuietStop(_ id: Take.ID) async {
        notice = nil
        guard let take = store.take(id), canContinue(take) else {
            await start()
            return
        }
        await continueRecording(id)
    }

    func showMessage(_ text: String) {
        show(.message(text), for: 2.6)
    }

    private func show(_ notice: Notice, for seconds: Double? = 1.8) {
        self.notice = notice
        noticeToken += 1
        guard let seconds else { return }
        let token = noticeToken
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, self.noticeToken == token else { return }
            self.notice = nil
        }
    }

    func dismissNotice() {
        notice = nil
    }

    static func wordCount(_ text: String) -> Int {
        text.split { $0.isWhitespace || $0.isNewline }.count
    }

    static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    static func describe(_ error: any Error) -> String {
        if let error = error as? ASREngineError {
            switch error {
            case let .unsupportedAudioFormat(detail):
                if detail.contains("emptyFile") {
                    return String(localized: "This file has no sound in it.")
                }
                return String(localized: "This audio format could not be read.")
            case .modelsNotLoaded, .modelsUnavailable:
                return String(localized: "The speech model is not open.")
            case .cancelled:
                return String(localized: "Writing was stopped.")
            default:
                return String(localized: "The words could not be written.")
            }
        }
        if error is CancellationError { return String(localized: "Writing was stopped.") }
        if error is Writer.Failure { return String(localized: "The speech model is not open yet.") }
        if case let RecordingError.couldNotStart(reason) = error { return reason }
        let ns = error as NSError
        if (ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteOutOfSpaceError)
            || (ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOSPC)) {
            return String(localized: "There isn’t enough free space on this \(DeviceName.current).")
        }
        return error.localizedDescription
    }
}

/// Manages one `UIApplication` background task with a guaranteed expiration
/// handler so long transcriptions never trigger a system watchdog termination.
@MainActor
private final class BackgroundAllowance {
    private var id: UIBackgroundTaskIdentifier = .invalid

    init(name: String, onExpire: @escaping @Sendable () -> Void) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            onExpire()
            Task { @MainActor [weak self] in
                self?.end()
            }
        }
    }

    func end() {
        guard id != .invalid else { return }
        let current = id
        id = .invalid
        UIApplication.shared.endBackgroundTask(current)
    }
}
