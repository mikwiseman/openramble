import Accessibility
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

        /// What VoiceOver says when it comes. The question is not said: the
        /// microphone is open, would hear it as a voice, and the question would
        /// take itself back.
        var spoken: String? {
            switch self {
            case .copied: String(localized: "Copied")
            case .microphoneDenied: String(localized: "The microphone is off for Ramble.")
            case .discardUndo: String(localized: "Discarded")
            case let .message(words): words
            case .quietStop: String(localized: "Recording stopped after a quiet stretch")
            case .stillRecording: nil
            }
        }
    }

    private(set) var phase: Phase = .idle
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
    /// With "Never" its words are kept nowhere else.
    var stageResult: Take? { staged ?? waitingForStage.first }
    private var staged: Take?
    /// Takes nobody has read yet, each shown when the one before is cleared.
    private var waitingForStage: [Take] = []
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
            markShown()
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
    private(set) var voiceLockTeachingState: VoiceLockTeachingState = .idle {
        didSet {
            if case .listening = voiceLockTeachingState { return }
            teachingLoudness = 0
        }
    }
    /// How loud the voice is while it is taught, 0 to 1. It changes with every
    /// buffer of sound, so it is not in the state, whose `level` stays 0.
    private(set) var teachingLoudness: Float = 0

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

    /// True when Voice Lock is on, the speaker model is here, and the voice is
    /// known: taught once, it counts on every microphone.
    var isVoiceLockActiveForCurrentMicrophone: Bool {
        voiceLockEnabled && voiceLockBackend?.isModelReady() == true && knowsVoice
    }

    /// Whether the person has taught Ramble their voice.
    var knowsVoice: Bool { voiceLockProfiles.values.contains { $0.isReady } }

    /// The known voice a take on this microphone is compared with.
    private func voiceLockReference(forDeviceUID deviceUID: String?) -> VoiceLockProfile? {
        VoiceLockReference.choose(
            from: voiceLockProfiles, key: VoiceLockProfileStore.deviceKey(for: deviceUID),
            requiredSeconds: voiceLockGate.requiredEnrolledSeconds
        )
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
            if !readsAgain { applyRetention() }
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
    /// Whoever asks for it comes after every draft still being saved in the
    /// background, so an older draft never overtakes a removal.
    var crashRecoveryStore: CrashRecoveryDraftStore {
        savingDrafts.sync {}
        return draftStore
    }
    private let draftStore: CrashRecoveryDraftStore
    private let savingDrafts = DispatchQueue(label: "is.waiwai.dictation.drafts", qos: .utility)
    /// Dictations the app was closed in the middle of, found at launch.
    private var interrupted: Set<Take.ID> = []
    /// Everything an earlier run left unwritten, also where no note says so.
    private var fromEarlierRun: Set<Take.ID> = []
    private let startedAt = Date.now
    /// The newest of them, for Home to open once.
    var interruptedToOpen: Take.ID?

    /// Strictly numeric local dictation stats store (zero words ever stored).
    let statsStore: RambleStatsStore
    private(set) var statsSnapshot: RambleStatsSnapshot
    /// Told when one more dictation is counted.
    @ObservationIgnored var onCounted: (() -> Void)?
    /// A dictation from the watch was heard to the end, with words or without.
    @ObservationIgnored var onWatchWords: ((Take) -> Void)?

    static let rollingPolicy = RollingRamblePolicy(
        continuationWindow: RollingRamblePolicy.defaultContinuationWindow,
        joinStyle: .paragraph
    )
    static let preferBuiltInMicKey = "preferBuiltInMicOverAirPods"
    static let duckBackgroundAudioKey = "duckBackgroundAudio"

    private var continuationBaseDuration: TimeInterval = 0
    private var pendingFlagsByTake: [Take.ID: [MomentFlag]] = [:]

    let store: TakeStore
    private let writer: Writer
    private let recorder: any VoiceRecording
    private let liveActivity: LiveActivityController?
    /// The dictation the card on the Lock Screen is about. A file or a clip
    /// from the watch that is finished meanwhile has nothing to say there.
    private var cardTake: Take.ID?

    private func card(for id: Take.ID) -> LiveActivityController? { cardTake == id ? liveActivity : nil }
    private let spotlight: SpotlightShelf
    /// Copies of takes that older versions left inside the app.
    private let oldVault: URL
    private let shareExports: URL
    private let markdownExports: URL
    private let workingTempDirectory: URL
    private let defaults: UserDefaults
    private var current: Take?
    private var listening: Task<Void, Never>?
    private var polish = Polish()
    @ObservationIgnored private var ownNamesSearch: Task<Void, Never>?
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

    /// The least that counts in a take that is whispered: over the hiss of the
    /// microphone.
    static let faintestThreshold: Float = -62

    static func quietVoice() -> QuietVoice {
        QuietVoice(ordinary: pow(10, quietThreshold / 20), faintest: pow(10, faintestThreshold / 20))
    }

    /// Whether a second whose loudest moment was `decibels` had a voice in it.
    static func hears(_ decibels: Float, by voice: inout QuietVoice) -> Bool {
        let level = pow(10, decibels / 20)
        return level >= voice.limit(hearing: level, for: 1)
    }

    private var noticeToken = 0
    /// Owns a stopped take's delivery from closed microphone (or queued write)
    /// to completion. One owner per take ID prevents a duplicate file write
    /// while live recognition is still finishing, and keeps single deletion
    /// distinct from "Delete all" across recognition, Voice Lock, and merge.
    private struct Delivery {
        enum Disposition: Equatable {
            case alive
            case deletedAll
            case deletedAlone
        }

        let token: UUID
        let take: Take
        let partAudioName: String?
        let copies: Bool
        let isForKeyboard: Bool
        let keyboardField: UUID?
        var disposition: Disposition = .alive
        /// Temporary (or preserved) audio file kept readable after "Delete all"
        /// so recognition and Voice Lock can finish once; removed when done.
        var workingAudio: URL?
        var cancelRecognition: (() -> Void)?
        var cancelMerge: (() -> Void)?

        var isContinuation: Bool { partAudioName != nil }

        var deliversAfterDeleteAll: Bool {
            if isContinuation { return copies }
            return isForKeyboard
                || (copies && take.source == .microphone
                    && take.fromKeyboard != true && take.fromWatch != true)
        }
    }
    @ObservationIgnored private var deliveries: [Take.ID: Delivery] = [:]
    /// Waiting words placed on the Stage by "Delete all" (memory-only, cleared
    /// once copied or dismissed).
    @ObservationIgnored private var oneShotStageIDs: Set<Take.ID> = []
    /// The take that last wrote `pending.json` during this run, and whether
    /// its words were already copied to the clipboard.
    @ObservationIgnored private var keyboardHandoff: (id: Take.ID, copied: Bool)?
    /// Unsettled keyboard `.wav` files present when "Delete all" ran, persisted
    /// so delayed scans and restarts drop recordings that stopped before deletion
    /// while keeping any that kept recording after it.
    @ObservationIgnored private var deletedKeyboardAudio: [UUID: KeyboardTakes.AudioMark] = [:]
    /// Merges a continuation's audio onto its base file; overridable in tests.
    @ObservationIgnored var mergeContinuationAudio: @Sendable (URL?, URL, URL) async throws -> WaveFileMerger.MergeResult = {
        baseURL, segmentURL, destinationURL in
        try Task.checkCancellation()
        let work = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return try WaveFileMerger.append(baseURL: baseURL, segmentURL: segmentURL, to: destinationURL)
        }
        return try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }
    /// Stopped while they were written, and not failed: they wait.
    private var backgroundPaused: Set<Take.ID> = []
    private var writeTail: Task<Void, Never>?
    private var drainingShared = false
    @ObservationIgnored private var pendingKeyboardImport: Task<Void, Never>?
    /// A pending handoff from an older keyboard while its microphone is open.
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
    private var voiceLockEnrollmentTask: Task<Void, Never>?
    private var voiceLockTeachingTask: Task<Void, Never>?
    private var takeDeviceUIDs: [Take.ID: String] = [:]
    /// iOS started the app before the iPhone was first unlocked.
    private var startedLocked = false
    @ObservationIgnored private var packing: Task<Void, Never>?
    @ObservationIgnored private var lookedForExpired = false
    @ObservationIgnored private var isExporting = false
    @ObservationIgnored private var isCollecting = false
    /// How often everything was deleted: those on their way go too.
    @ObservationIgnored private var clearings = 0
    private var readsAgain = false
    static let copiesKey = "copiesEachTake"
    static let voiceLockKey = "voiceLockEnabled"
    static let keyboardRecentKey = "showRecentDictationsOnKeyboard"
    static let coverHistoryKey = "coverHistoryText"
    static let showWordsKey = "showWordsWhileTalking"
    static let keepDictationsKey = "keepDictations"
    static let spotlightKey = "spotlightIndexingEnabled"
    static let deletedKeyboardAudioKey = "deletedKeyboardAudio"
    /// Shorter than this is a tap, not a take.
    static let shortestTake: TimeInterval = 0.5

    /// What the person has chosen in Settings, as it is saved.
    @MainActor private struct SavedChoices {
        let copiesEachTake, voiceLockEnabled, showRecentDictationsOnKeyboard, coverHistoryText: Bool
        let showWordsWhileTalking, preferBuiltInMicOverAirPods, duckBackgroundAudio, spotlightIndexingEnabled: Bool
        let keepDictations: KeepDictations

        init(_ defaults: UserDefaults) {
            copiesEachTake = defaults.object(forKey: Dictation.copiesKey) as? Bool ?? true
            voiceLockEnabled = defaults.bool(forKey: Dictation.voiceLockKey)
            showRecentDictationsOnKeyboard = defaults.bool(forKey: Dictation.keyboardRecentKey)
            coverHistoryText = defaults.bool(forKey: Dictation.coverHistoryKey)
            showWordsWhileTalking = defaults.object(forKey: Dictation.showWordsKey) as? Bool ?? true
            keepDictations = KeepDictations(rawValue: defaults.string(forKey: Dictation.keepDictationsKey) ?? "") ?? .forever
            preferBuiltInMicOverAirPods = defaults.object(forKey: Dictation.preferBuiltInMicKey) as? Bool ?? true
            duckBackgroundAudio = defaults.object(forKey: Dictation.duckBackgroundAudioKey) as? Bool ?? true
            spotlightIndexingEnabled = defaults.bool(forKey: Dictation.spotlightKey)
        }
    }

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
        oldVault: URL = MarkdownShareFile.oldVault,
        shareExports: URL = TakeShare.defaultExportRoot,
        markdownExports: URL = MarkdownShareFile.defaultExportRoot,
        workingTempDirectory: URL = FileManager.default.temporaryDirectory,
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
        self.shareExports = shareExports
        self.markdownExports = markdownExports
        self.workingTempDirectory = workingTempDirectory
        let resolvedStore = voiceLockStore ?? VoiceLockProfileStore(
            fileURL: store.root.appending(path: "voice-lock-profile.json", directoryHint: .notDirectory)
        )
        self.voiceLockStore = resolvedStore
        self.voiceLockBackend = voiceLockBackend
        self.draftStore = CrashRecoveryDraftStore(
            indexURL: store.root.appending(path: "crash-recovery.json", directoryHint: .notDirectory)
        )
        self.statsStore = RambleStatsStore(
            fileURL: store.root.appending(path: "ramble-stats.json", directoryHint: .notDirectory)
        )
        self.statsSnapshot = statsStore.load()
        let saved = SavedChoices(defaults)
        copiesEachTake = saved.copiesEachTake
        voiceLockEnabled = saved.voiceLockEnabled
        showRecentDictationsOnKeyboard = saved.showRecentDictationsOnKeyboard
        coverHistoryText = saved.coverHistoryText
        showWordsWhileTalking = saved.showWordsWhileTalking
        keepDictations = saved.keepDictations
        preferBuiltInMicOverAirPods = saved.preferBuiltInMicOverAirPods
        duckBackgroundAudio = saved.duckBackgroundAudio
        voiceLockProfiles = resolvedStore.loadAll()
        voiceLockProfile = resolvedStore.load()
        spotlightIndexingEnabled = saved.spotlightIndexingEnabled
        deletedKeyboardAudio = loadDeletedKeyboardAudio()
        startedLocked = store.isUnread || resolvedStore.isUnreadable
        recorder.preferBuiltInMicOverAirPods = preferBuiltInMicOverAirPods
        recorder.duckBackgroundAudio = duckBackgroundAudio
        self.recorder.onInterruption = { [weak self] in
            if let self, self.voiceLockTeachingTask != nil {
                self.interruptTeaching()
            } else {
                Task {
                    await self?.finish()
                    // What was heard until then is written; it ends where it
                    // does for a reason the person has to know.
                    guard let self, let failure = self.recorder.writeFailure else { return }
                    self.show(.message(Self.describe(failure)), for: nil)
                }
            }
        }
        applyRetention(atLaunch: true)
        takeUpInterrupted()
        store.onChange = { [weak self] in self?.takesChanged() }
        findOwnNames()
        if spotlightIndexingEnabled { spotlight.rebuild(takesForSpotlight) }
        // The next save that succeeds clears it, often before anybody looked.
        if let failure = store.saveFailure { show(.message(failure), for: nil) }
    }

    private func takesChanged() {
        if spotlightIndexingEnabled { spotlight.follow(takesForSpotlight) }
        findOwnNames()
    }

    /// Names the person says, spelled as the takes already have them. Worked
    /// out from the takes alone and never saved.
    private func findOwnNames() {
        let texts = store.takes.reversed().filter { $0.voiceLockSuppressed != true }.map(\.text)
        ownNamesSearch?.cancel()
        ownNamesSearch = Task { [weak self] in
            let found = await Task.detached(priority: .utility) { OwnNames.found(in: texts) }.value
            guard !Task.isCancelled, let self, polish.ownNames != found else { return }
            polish.ownNames = found
            await writer.know(polish)
        }
    }

    /// Waits until the names of the last change to the takes are known (tests).
    func ownNamesFound() async { await ownNamesSearch?.value }

    /// Waits until Spotlight has been filled again (tests).
    func spotlightSettled() async { await spotlight.settle() }

    /// The takes Spotlight may show. Under "Never" there are none, not even
    /// the one that is about to be deleted.
    private var takesForSpotlight: [Take] {
        spotlightIndexingEnabled && keepDictations != .never ? store.takes : []
    }

    /// How long a dictation from the watch stays under "Never" after this
    /// iPhone has shown it: long enough to go to another app and come back.
    private static let watchGrace: TimeInterval = 3600

    func clearStageResult() {
        if let shown = staged {
            staged = nil
            oneShotStageIDs.remove(shown.id)
        } else if !waitingForStage.isEmpty {
            let shown = waitingForStage.removeFirst()
            oneShotStageIDs.remove(shown.id)
        }
        markShown()
    }

    private func removeFromStage(_ id: Take.ID) {
        if staged?.id == id { staged = nil }
        waitingForStage.removeAll { $0.id == id }
        oneShotStageIDs.remove(id)
        markShown()
    }

    private func stageOneShot(text: String, recordedAt: Date, id: Take.ID) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let waiting = Take(
            id: id, recordedAt: recordedAt, duration: 0,
            text: trimmed, state: .written, audioFileName: nil
        )
        oneShotStageIDs.insert(waiting.id)
        stage(waiting, arrived: false)
    }

    /// Puts a take on the Stage. One that arrived by itself waits behind what
    /// the person is reading or saying.
    private func stage(_ take: Take, arrived: Bool) {
        guard !arrived else { return waitingForStage.append(take) }
        if let staged { waitingForStage.append(staged) }
        staged = take
    }

    /// Whether this choice deletes dictations that are here now.
    func deletesDictations(keeping choice: KeepDictations, now: Date = .now) -> Bool {
        guard choice != keepDictations, let maxAge = choice.maxAgeSeconds else { return false }
        if choice == .never {
            return hasAnythingToDelete(except: continuingID == nil ? current?.id : nil)
        }
        return store.takes.contains {
            $0.state != .writing && $0.pendingContinuation == nil && $0.id != current?.id
                && $0.agesFrom < now.addingTimeInterval(-maxAge)
        }
    }

    /// Applies a retention choice from Settings. Choosing "Never" and
    /// confirming "Delete all" runs the same deletion as "Delete all".
    func chooseKeepDictations(_ choice: KeepDictations) {
        guard choice != keepDictations else { return }
        if choice == .never {
            readsAgain = true
            keepDictations = .never
            readsAgain = false
            deleteAllTakes()
        } else {
            keepDictations = choice
        }
    }

    /// Under "Never" a dictation goes at once. One from the watch stays a
    /// while after it was shown, or after something was added to it.
    private func isOver(_ take: Take, now: Date = .now) -> Bool {
        take.countsFrom == nil || take.agesFrom.addingTimeInterval(Self.watchGrace) < now
    }

    /// "Never" keeps the sound of what Voice Lock left out until the next
    /// launch: the lock can miss its own person.
    func staysUntilClosed(_ take: Take) -> Bool {
        keepDictations == .never && take.state == .silent && take.countsFrom == nil
    }

    /// At launch "Never" leaves alone what still has no words: the person was
    /// told that it can be written again.
    func applyRetention(now: Date = .now, atLaunch: Bool = false) {
        if keepDictations == .never {
            let completed = store.takes.filter {
                $0.state != .writing && $0.id != current?.id && !(atLaunch && $0.lacksWords) && isOver($0, now: now)
            }
            delete(Set(completed.map(\.id)))
            store.removeAside()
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
        dismissCrashDrafts(store.prune(olderThan: maxAge, now: now))
        try? crashRecoveryStore.prune(olderThan: now.addingTimeInterval(-maxAge))
    }

    /// Whether "Delete all" has anything to delete, also when History is empty:
    /// a damaged list set aside, a note about a take that was cut off, staged
    /// shares, keyboard inbox files, or copies an earlier version made.
    var hasSomethingToDelete: Bool {
        hasAnythingToDelete(except: nil)
    }

    private func hasAnythingToDelete(except openID: Take.ID?) -> Bool {
        !store.isEmpty(except: openID)
            || stageResult != nil
            || crashRecoveryStore.loadAll().contains { $0.id != openID }
            || FileManager.default.fileExists(atPath: oldVault.path)
            || TakeShare.hasExports(in: shareExports)
            || MarkdownShareFile.hasExports(in: markdownExports)
            || KeyboardBridge.hasPendingInsertion(container: keyboardContainer)
            || KeyboardTakes.existingFolder(container: keyboardContainer).map {
                KeyboardTakes.hasPending(in: $0, ignoring: Set(deletedKeyboardAudio.keys))
            } == true
    }

    private func beginDelivery(
        for take: Take,
        partAudioName: String?,
        copies: Bool,
        isForKeyboard: Bool = false,
        keyboardField: UUID? = nil
    ) -> UUID {
        let token = UUID()
        deliveries[take.id] = Delivery(
            token: token,
            take: take,
            partAudioName: partAudioName,
            copies: copies,
            isForKeyboard: isForKeyboard,
            keyboardField: keyboardField
        )
        return token
    }

    private func endDelivery(_ id: Take.ID, token: UUID) {
        guard deliveries[id]?.token == token else { return }
        if let audio = deliveries.removeValue(forKey: id)?.workingAudio {
            try? FileManager.default.removeItem(at: audio)
        }
    }

    private func stageWorkingAudio(from source: URL) -> URL? {
        let ext = source.pathExtension.isEmpty ? "wav" : source.pathExtension
        let temp = workingTempDirectory
            .appending(path: "\(Self.ghostSoundPrefix)\(UUID().uuidString).\(ext)")
        do {
            try FileManager.default.moveItem(at: source, to: temp)
            return temp
        } catch {
            do {
                try FileManager.default.copyItem(at: source, to: temp)
                return temp
            } catch {
                return nil
            }
        }
    }

    /// Delivers words once for a take whose History row was removed by
    /// "Delete all". Copies when automatic copying is on; otherwise holds the
    /// words in memory only on the Stage until taken once.
    private func deliverAfterDeleteAll(_ text: String, for delivery: Delivery) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let canCopy = delivery.copies && copiesEachTake
            && (delivery.isContinuation || (delivery.take.source == .microphone
                && delivery.take.fromKeyboard != true && delivery.take.fromWatch != true))
        if canCopy {
            autoCopy(trimmed)
            show(.copied)
        } else {
            stageOneShot(text: trimmed, recordedAt: delivery.take.recordedAt, id: delivery.take.id)
            say(String(localized: "Done"))
        }
        wordsArrived += 1
    }

    private func loadDeletedKeyboardAudio() -> [UUID: KeyboardTakes.AudioMark] {
        guard let data = defaults.data(forKey: Self.deletedKeyboardAudioKey),
              let decoded = try? JSONDecoder().decode([String: KeyboardTakes.AudioMark].self, from: data)
        else { return [:] }
        var marks: [UUID: KeyboardTakes.AudioMark] = [:]
        for (raw, mark) in decoded {
            if let id = UUID(uuidString: raw) { marks[id] = mark }
        }
        return marks
    }

    private func saveDeletedKeyboardAudio() {
        if deletedKeyboardAudio.isEmpty {
            defaults.removeObject(forKey: Self.deletedKeyboardAudioKey)
            return
        }
        let encoded = Dictionary(uniqueKeysWithValues: deletedKeyboardAudio.map { ($0.key.uuidString, $0.value) })
        if let data = try? JSONEncoder().encode(encoded) {
            defaults.set(data, forKey: Self.deletedKeyboardAudioKey)
        }
    }

    func deleteAllTakes() {
        finalizePendingDiscard()
        if notice == .discardUndo { dismissNotice() }
        staged = nil
        waitingForStage = []
        oneShotStageIDs = []
        lastWritten = nil
        lastDictationSummary = nil
        heldTakeID = nil
        packing?.cancel()
        pendingKeyboardImport?.cancel()
        pendingKeyboardImport = nil
        let openID = continuingID == nil ? current?.id : nil
        // Clear all visible progress and partial drafts immediately, including
        // stopped takes still finishing live recognition before `writing`.
        progress.removeAll()
        drafts.removeAll()
        // One that is still being written leaves the Lock Screen, and if it is
        // a stopped microphone dictation waiting for its words it still
        // delivers them once without keeping anything in History or on disk.
        if let cardTake, cardTake != openID {
            card(for: cardTake)?.cancel()
            self.cardTake = nil
        }
        if continuingID != current?.id {
            continuingID = nil
            pendingFlagsByTake.removeAll()
        }
        if let pending = keyboardTake, pending.id != openID {
            keyboardTake = nil
        }
        let activeHandoff = keyboardHandoff
        keyboardHandoff = nil
        // Remove the shared handoff file now so nothing survives a restart.
        // If this run wrote it and copying did not already deliver it, hold
        // it in memory only on the Stage until taken once.
        let claimedHandoff = KeyboardBridge.claimPendingInsertion(container: keyboardContainer)
        if let claimedHandoff,
           let activeHandoff,
           !activeHandoff.copied,
           claimedHandoff.take == activeHandoff.id {
            stageOneShot(text: claimedHandoff.text, recordedAt: claimedHandoff.createdAt, id: activeHandoff.id)
        }
        var protectedSounds: Set<String> = []
        for (id, var entry) in deliveries {
            guard entry.disposition != .deletedAlone else { continue }
            guard entry.deliversAfterDeleteAll else {
                entry.disposition = .deletedAlone
                entry.cancelRecognition?()
                entry.cancelMerge?()
                if let audio = entry.workingAudio {
                    try? FileManager.default.removeItem(at: audio)
                    entry.workingAudio = nil
                }
                deliveries[id] = entry
                continue
            }
            entry.disposition = .deletedAll
            // A continuation merge in flight no longer has a base row to commit
            // to; cancel it and deliver the accepted addition directly.
            entry.cancelMerge?()
            if entry.workingAudio == nil {
                let source = entry.partAudioName.map { store.audioFolder.appending(path: $0) }
                    ?? store.audioURL(for: entry.take)
                if let source, FileManager.default.fileExists(atPath: source.path) {
                    if let moved = stageWorkingAudio(from: source) {
                        entry.workingAudio = moved
                    } else {
                        entry.workingAudio = source
                        protectedSounds.insert(source.lastPathComponent)
                    }
                }
            }
            deliveries[id] = entry
        }
        clearings += 1
        var deletionFailed = false
        // Remove crash drafts before emptying takes.json so a crash between
        // them cannot resurrect a deleted draft's partial transcript.
        do {
            try crashRecoveryStore.removeAll(except: openID)
        } catch {
            deletionFailed = true
        }
        if !store.deleteAll(except: openID, keepingSounds: protectedSounds) {
            deletionFailed = true
        }
        if KeyboardBridge.hasPendingInsertion(container: keyboardContainer) {
            deletionFailed = true
        }
        if FileManager.default.fileExists(atPath: oldVault.path) {
            do {
                try FileManager.default.removeItem(at: oldVault)
            } catch {
                deletionFailed = true
            }
        }
        do {
            try TakeShare.removeAllExports(in: shareExports)
        } catch {
            deletionFailed = true
        }
        do {
            try MarkdownShareFile.removeAllExports(in: markdownExports)
        } catch {
            deletionFailed = true
        }
        if let folder = KeyboardTakes.existingFolder(container: keyboardContainer) {
            do {
                let unsettled = try KeyboardTakes.deleteAll(in: folder)
                if deletedKeyboardAudio != unsettled {
                    deletedKeyboardAudio = unsettled
                    saveDeletedKeyboardAudio()
                }
                if !unsettled.isEmpty {
                    scheduleKeyboardSweep(in: folder)
                }
            } catch {
                deletionFailed = true
            }
        } else if !deletedKeyboardAudio.isEmpty {
            deletedKeyboardAudio = [:]
            saveDeletedKeyboardAudio()
        }
        spotlight.rebuild([])
        syncKeyboardSnapshot()
        if deletionFailed {
            show(.message(store.saveFailure ?? L10n.tr("Couldn’t delete your dictations.")), for: nil)
        }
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
        let gate = voiceLockGate
        let (stats, reason) = await Task.detached(priority: .userInitiated) {
            let stats = VoiceLockGate.analyzeAudio(samples: samples)
            return (stats, gate.diagnoseEnrollmentCandidate(stats: stats, samples: samples))
        }.value
        try Task.checkCancellation()
        if let reason { throw reason }
        guard let embedding = await backend.voiceEmbedding(samples) else { throw TeachingError.unavailable }
        try Task.checkCancellation()
        let updated = try voiceLockGate.enrollChecked(
            profile: previous, embedding: embedding,
            stats: stats.readAloud(seconds: Double(samples.count) / 16_000), activeDeviceUID: deviceUID
        ).get()
        let ready = updated.isReady(requiredSeconds: voiceLockGate.requiredEnrolledSeconds)
        if ready || !replacing {
            do { try saveVoice(updated) } catch { throw TeachingError.saveFailed }
            if ready { voiceLockEnabled = true }
        }
        return updated
    }

    /// A voice that is taught to the end is the only one. Until then its
    /// beginning is kept beside whatever else there is.
    private func saveVoice(_ profile: VoiceLockProfile) throws {
        let key = VoiceLockProfileStore.deviceKey(for: profile.enrolledDeviceUID)
        if profile.isReady(requiredSeconds: voiceLockGate.requiredEnrolledSeconds) {
            try voiceLockStore.replaceAll(with: profile)
            voiceLockProfiles = [key: profile]
        } else {
            try voiceLockStore.save(profile)
            voiceLockProfiles[key] = profile
        }
        voiceLockProfile = profile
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
        if !fresh, knowsVoice {
            voiceLockEnabled = true
            voiceLockTeachingState = .completed
            return
        }
        // A kept voice that cannot be read stays until the new one is whole.
        let fresh = fresh || voiceLockStore.isUnreadable
        var profile = fresh ? nil : voiceLockProfile(forDeviceUID: uid)
        var prompt = profile?.sampleCount ?? 0
        var feedback: VoiceLockTeachingFeedback?
        var pending: [Float] = []
        let window = 56_000 // 3.5 s of mono 16 kHz audio
        var nextCheck = window
        var rejected = 0
        func update() {
            let state = VoiceLockTeachingState.listening(
                enrolledSeconds: min(required, profile?.enrolledSeconds ?? 0),
                requiredSeconds: required, level: 0, promptIndex: prompt % 4, feedback: feedback
            )
            if voiceLockTeachingState != state { voiceLockTeachingState = state }
            teachingLoudness = Float(ReedField.loudness(decibels: Double(recorder.decibels())))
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
                // Only a lesson in whispering asks for one, and the iPhone gives none.
                case .tooNoisy, .notAWhisper: feedback = .tooNoisy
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

    /// How loud the voice is now, 0 to 1, for the reeds. They ask for it with
    /// every picture; nothing observes it.
    var loudness: Double {
        isRecording ? ReedField.loudness(decibels: Double(recorder.decibels())) : 0
    }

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
        guard phase == .idle, !writing.contains(take.id),
              take.pendingContinuation == nil, take.voiceLockSuppressed != true, continuingID != take.id else {
            return false
        }
        return take.state == .written || take.state == .silent
    }

    // MARK: - The model

    @discardableResult
    func modelBecameReady(at directory: URL) async -> Bool {
        guard await openModel(at: directory) else { return false }
        await writeUnfinished()
        return true
    }

    func openModel(at directory: URL) async -> Bool {
        do {
            try await writer.prepare(modelDirectory: directory)
            isModelOpen = true
            syncKeyboardSnapshot()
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
        // What is being written waits for the next model.
        for (id, entry) in deliveries where entry.cancelRecognition != nil {
            backgroundPaused.insert(id)
            card(for: id)?.cancel()
            entry.cancelRecognition?()
        }
        await writer.unload()
    }

    /// Updates whether the recognizer may use Metal GPU (allowed only while
    /// active in the foreground; background takes run on NEON CPU).
    func handleApplicationState(active: Bool) {
        writer.setGPUEnabledImmediately(active)
        if active, startedLocked {
            readAgain(unlocked: true)
            if isModelOpen { Task { await writeUnfinished() } }
        }
        // iOS keeps the app in memory for days: what expired meanwhile goes now.
        // The scene and the app both say that the person is back.
        if !active {
            lookedForExpired = false
            packing?.cancel()
        }
        guard active, !lookedForExpired, phase == .idle, writing.isEmpty, deliveries.isEmpty else { return }
        lookedForExpired = true
        if keepDictations != .never {
            applyRetention()
            packSounds()
            return
        }
        delete(Set(store.takes.filter { $0.countsFrom != nil && !$0.lacksWords && isOver($0) }.map(\.id)))
    }

    /// Not at the moment the person comes to do something, and never while the
    /// app hears or writes.
    ///
    /// 1.13 reads packed sounds and never makes one, so that there is always a
    /// version to go back to.
    private func packSounds() {
        packing?.cancel()
        packing = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard let self, !Task.isCancelled, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
            await store.packSounds(while: { self.phase == .idle && self.writing.isEmpty })
        }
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

    /// The languages the person writes in: the engine writes a word or two in
    /// their letters when it is a close call.
    func expect(_ languages: [String]) {
        Task { [writer] in await writer.expect(languages) }
        KeyboardBridge.saveLanguages(languages, container: keyboardContainer)
    }

    /// The person's own words and voice snippets changed: the cleanup applies
    /// them from now on, and the engine leans toward dictionary spellings.
    func learn(_ replacements: [DictionaryReplacement], snippets: [VoiceSnippet] = []) {
        cachedSnippets = snippets
        let ownNames = polish.ownNames
        polish = Polish(replacements: replacements, snippets: snippets)
        polish.ownNames = ownNames
        Task { [writer, polish] in await writer.know(polish) }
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

    /// What the keyboard was given last, and the number of the file it is in.
    @ObservationIgnored private var keyboardHas: (snapshot: KeyboardBridge.Snapshot, file: URL, number: Int)?

    private static func fileNumber(_ file: URL) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: file.path))?[.systemFileNumber] as? Int
    }

    func syncKeyboardSnapshot() {
        let showsRecent = showRecentDictationsOnKeyboard && !coverHistoryText
        var recent: [KeyboardBridge.RecentTake] = []
        if showsRecent {
            for take in store.takes.reversed() where take.hasWords && take.voiceLockSuppressed != true {
                recent.append(KeyboardBridge.RecentTake(id: take.id, text: take.text, recordedAt: take.recordedAt))
                if recent.count == 6 { break }
            }
        }
        let snippets = cachedSnippets.map {
            KeyboardBridge.Snippet(id: $0.id, trigger: $0.trigger, expansion: $0.expansion)
        }
        let snapshot = KeyboardBridge.Snapshot(
            recentTakes: recent,
            snippets: snippets,
            isModelReady: isModelOpen,
            showsRecentTakes: showsRecent,
            requiresHostDictation: voiceLockEnabled,
            appearance: defaults.string(forKey: RambleAppearance.key)
        )
        if let has = keyboardHas, has.snapshot == snapshot, Self.fileNumber(has.file) == has.number { return }
        // Writing tells nobody whether it worked. A write that did leaves a
        // new file, with a new number; without one the next call writes again.
        let file = KeyboardBridge.bridgeDirectory(container: keyboardContainer)?.appending(path: "snapshot.json")
        let before = file.flatMap(Self.fileNumber)
        KeyboardBridge.saveSnapshot(snapshot, container: keyboardContainer)
        keyboardHas = nil
        if let file, let number = Self.fileNumber(file), number != before { keyboardHas = (snapshot, file, number) }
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
        guard let heldTakeID, let take = store.take(heldTakeID),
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
        // Whoever takes it up again is there: the wait for a voice starts anew.
        quietWatch?.keepGoing(at: quietClock(at: now))
        saveCrashRecoveryCheckpoint(at: now)
    }

    /// The seconds of sound this recording has, on which the quiet is measured
    /// and the end is cut. A pause has none.
    func quietClock(at now: Date = .now) -> TimeInterval { pauseState.activeSpeechDuration(asOf: now) }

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

    /// The last dictation in the list, if it can be continued now. Never one
    /// before it: the words would land where nobody looks for them.
    func latestContinuableTake(at now: Date = .now) -> Take? {
        // What Voice Lock left out is not in the list.
        guard let last = store.takes.last(where: { $0.voiceLockSuppressed != true }),
              canContinueRolling(last, at: now) else { return nil }
        return last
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
        // Not every recipe works without a language model, and a model may
        // fail. The page then keeps what it showed.
        guard let words = shaped.shaped, words != take.text else {
            return ShapedRamble(original: take.text)
        }
        // `latest.text` stays strictly untouched Clean Verbatim.
        latest.shapedText = words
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

    // MARK: - Crash recovery, statistics, export, watch clips

    /// Takes up what an earlier run of the app was recording when it was
    /// closed. The sound is on disk; the words are written when the model
    /// opens, and Home opens the newest of them.
    private func takeUpInterrupted() {
        guard !store.isUnread else { return }
        // Under "Never" there is no draft that leads to them.
        for take in store.unfinished {
            if let sound = store.pendingAudioURL(for: take) ?? store.audioURL(for: take) { try? WaveFileWriter.mend(sound) }
        }
        for draft in crashRecoveryStore.pendingRecoveryDrafts() where draft.id != current?.id {
            let id = draft.id
            if let take = store.take(id) {
                guard take.state == .writing || take.pendingContinuation != nil else {
                    dismissCrashDraft(id)
                    continue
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
        fromEarlierRun = Set(store.unfinished.filter { $0.recordedAt < startedAt }.map(\.id))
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

    private func dismissCrashDrafts(_ ids: Set<Take.ID>) {
        guard !ids.isEmpty else { return }
        for draft in crashRecoveryStore.loadAll() where ids.contains(draft.id) { dismissCrashDraft(draft.id) }
    }

    /// Everything written here as one Markdown file, for the share sheet.
    /// Nothing when there are no words to take along.
    func dictationsAsMarkdown() -> URL? { Self.markdownFile(of: store.takes, in: markdownExports) }

    /// The same without holding the page, for a long History. A second tap
    /// while the first is under way gets nothing.
    func exportAllDictations() async -> URL? {
        guard !isExporting else { return nil }
        isExporting = true
        defer { isExporting = false }
        let clearing = clearings
        let takes = store.takes
        let folder = markdownExports
        let file = await Task.detached(priority: .userInitiated) {
            Self.markdownFile(of: takes, in: folder)
        }.value
        guard clearings == clearing else {
            try? MarkdownShareFile.removeAllExports(in: markdownExports)
            return nil
        }
        return file
    }

    private nonisolated static func markdownFile(of takes: [Take], in folder: URL) -> URL? {
        let entries = takes.filter { $0.hasWords && $0.voiceLockSuppressed != true }.map(\.markdownEntry)
        guard !entries.isEmpty else { return nil }
        return try? MarkdownShareFile.write(
            MarkdownExport.file(entries), named: MarkdownExport.fileNameForAll(), in: folder
        )
    }

    /// Saves what was dictated on the watch. True when the sound and the list
    /// are on disk: only then may the watch let its own copy go.
    func keep(_ clip: WatchClip, at file: URL) async -> Bool {
        if store.take(clip.id) == nil {
            guard let name = try? await Self.stageImportedFile(from: file, id: clip.id, into: store.audioFolder) else {
                return false
            }
            var take = Take(id: clip.id, recordedAt: clip.recordedAt, duration: 0, state: .writing, audioFileName: name)
            take.fromWatch = true
            take.countsFrom = .distantFuture
            store.insert(take)
        } else if store.saveFailure != nil, let take = store.take(clip.id) {
            store.update(take)
        }
        return store.saveFailure == nil
    }

    /// Without `waits` the main thread goes on while the draft is saved: with
    /// an hour of words in it that takes a moment, every ten seconds.
    func saveCrashRecoveryCheckpoint(at now: Date = .now, waits: Bool = true) {
        guard keepDictations != .never, let take = current else { return }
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
        if waits { try? crashRecoveryStore.saveCheckpoint(draft); return }
        savingDrafts.async { [draftStore] in try? draftStore.saveCheckpoint(draft) }
    }

    private func recordStatsIfAllowed(for take: Take) {
        guard take.hasWords, take.voiceLockSuppressed != true else { return }
        let metrics = RambleTakeMetrics(
            wordCount: RambleTakeMetrics.countWords(in: take.text), audioSeconds: take.duration, recordedAt: take.recordedAt
        )
        guard metrics.wordCount > 0, let updated = try? statsStore.record(metrics) else { return }
        statsSnapshot = updated
        onCounted?()
    }

    /// A lesson for Voice Lock keeps the microphone. Whoever asks for a
    /// recording meanwhile reads what is being heard instead.
    private func sayLessonGoesOn() {
        let learned: Double
        switch voiceLockTeachingState {
        case .starting: learned = 0
        case let .listening(seconds, _, _, _, _): learned = seconds
        case .idle, .failed, .microphoneDenied, .completed: return
        }
        showMessage(String(localized: "Learning your voice: \(Int(learned)) of 12 seconds."))
    }

    func start() async {
        guard phase == .idle else { return }
        guard voiceLockTeachingTask == nil else { return sayLessonGoesOn() }
        readAgain()
        beginVoiceLockCapture()
        stopOnStart = false
        pauseOnStart = false
        phase = .starting
        continuingID = nil
        endHoldSession()
        let draft = Take(duration: 0, state: .writing)
        let url = store.newAudioURL(for: draft.id)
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
        take.audioFileName = url.lastPathComponent
        store.insert(take)
        current = take
        if let uid = recorder.activeInputDeviceUID {
            takeDeviceUIDs[take.id] = uid
        }
        let since = Date.now
        pauseState.start(sessionID: take.id, at: since)
        phase = .recording(since: since)
        if let shown = staged { oneShotStageIDs.remove(shown.id) }
        staged = nil
        notice = nil
        cardTake = take.id
        liveActivity?.listening(since: since)
        saveCrashRecoveryCheckpoint(at: since)
        startMetering()
        Task { await writer.warmUp() }
        let live = listener(on: recorder.activeInputDeviceUID)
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
        guard voiceLockTeachingTask == nil else { return sayLessonGoesOn() }
        guard phase == .idle, let existing = store.take(id), canContinue(existing) else { return }
        readAgain()
        beginVoiceLockCapture()
        stopOnStart = false
        pauseOnStart = false
        continuingID = id
        phase = .starting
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
        if let shown = staged { oneShotStageIDs.remove(shown.id) }
        staged = nil
        finalizePendingDiscard()
        notice = nil
        cardTake = id
        liveActivity?.listening(since: since)
        saveCrashRecoveryCheckpoint(at: now)
        startMetering()
        Task { await writer.warmUp() }
        let live = listener(on: recorder.activeInputDeviceUID)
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
            takeDeviceUIDs[take.id] = uid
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
            if keyboardTake?.id == take.id { keyboardTake = nil }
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
            let takeID = take.id
            if !capturedFlags.isEmpty {
                pendingFlagsByTake[takeID] = capturedFlags
            }
            let token = beginDelivery(
                for: take, partAudioName: take.pendingContinuation?.audioFileName, copies: true
            )
            defer {
                endDelivery(takeID, token: token)
                if continuingID == takeID { continuingID = nil }
            }
            let baseDuration = take.pendingContinuation?.baseDuration ?? take.duration
            liveActivity?.writing(duration: baseDuration + segmentDuration)
            await listening?.value
            if let shown = live?.text, !shown.isEmpty,
               deliveries[takeID]?.disposition == .alive, store.take(takeID) != nil {
                drafts[takeID] = shown
            }
            let heard = await live?.finish()
            guard deliveries[takeID]?.disposition != .deletedAlone else { return }
            await finishOwnedContinuation(
                takeID, since: stoppedAt, heard: heard, copies: true, capture: capture, token: token
            )
        } else {
            let takeID = take.id
            take.duration = segmentDuration
            if !capturedFlags.isEmpty {
                take.momentFlags = capturedFlags
            }
            store.update(take)
            let forKeyboard = keyboardTake?.id == takeID
            let keyboardField = forKeyboard ? keyboardTake?.field : nil
            if forKeyboard { keyboardTake = nil }
            let token = beginDelivery(
                for: take, partAudioName: nil, copies: true,
                isForKeyboard: forKeyboard, keyboardField: keyboardField
            )
            defer { endDelivery(takeID, token: token) }
            liveActivity?.writing(duration: take.duration)
            // The recorder has stopped, so its stream ends: wait until the page
            // has heard all of it, then ask for the last words.
            await listening?.value
            if let shown = live?.text, !shown.isEmpty,
               deliveries[takeID]?.disposition == .alive, store.take(takeID) != nil {
                drafts[takeID] = shown
            }
            let heard = await live?.finish()
            guard deliveries[takeID]?.disposition != .deletedAlone else { return }
            await writeOwned(takeID, since: stoppedAt, heard: heard, copies: true, capture: capture, token: token)
        }
    }

    /// Sound left in the temporary folder by an app that was closed before it
    /// could delete it: a recording held behind Undo, a lesson for Voice Lock,
    /// a clip the watch still has, a take of the Ghost Mode there once was.
    /// Only at launch, when nothing is recorded.
    static func removeLeftSound(in folder: URL = FileManager.default.temporaryDirectory) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let prefixes = [ghostSoundPrefix, discardedSoundPrefix, lessonSoundPrefix, WatchInbox.soundPrefix]
        for name in names where prefixes.contains(where: name.hasPrefix) {
            try? FileManager.default.removeItem(at: folder.appending(path: name))
        }
    }

    private static let ghostSoundPrefix = "ghost-"
    private static let discardedSoundPrefix = "ramble-discard-"
    private static let lessonSoundPrefix = "openramble-teach-"

    private struct PendingDiscard {
        let take: Take
        /// The addition this was, when it was spoken onto the end of `take`.
        let addition: Take.PendingContinuation?
        let heldAudioURL: URL
        let originalAudioName: String
        let deviceUID: String?
    }

    private var pendingDiscard: PendingDiscard?
    private var discardHoldTask: Task<Void, Never>?
    /// How long a discarded recording is held behind Undo before deleting.
    var discardHoldDuration: Duration = .seconds(5)

    /// Stops recording and throws away what was just said: a dictation, or an
    /// addition to one. Its sound is held behind Undo for five seconds before
    /// it is deleted for good.
    func discard() {
        guard (isRecording || isPaused), let take = current else { return }
        clearHoldHint()
        press = PressRule()
        recorder.setPaused(false)
        _ = pauseState.cancel(at: .now)
        let flags = activeMomentFlags
        activeMomentFlags = []
        continuationBaseDuration = 0
        let isContinuation = continuingID == take.id
        stopMetering()
        live?.cancel()
        live = nil
        listening = nil
        current = nil
        continuingID = nil
        if keyboardTake?.id == take.id { keyboardTake = nil }
        phase = .idle
        liveActivity?.cancel()
        try? crashRecoveryStore.remove(id: take.id)
        finalizePendingDiscard()
        let duration = recorder.stop()
        let deviceUID = takeDeviceUIDs.removeValue(forKey: take.id)
        let addition = isContinuation ? store.take(take.id)?.pendingContinuation : nil
        let audioName = isContinuation ? addition?.audioFileName : take.audioFileName
        var held: PendingDiscard?
        if let audioName, duration >= Self.shortestTake {
            let heldURL = FileManager.default.temporaryDirectory
                .appending(path: "\(Self.discardedSoundPrefix)\(UUID().uuidString).wav")
            if (try? FileManager.default.moveItem(at: store.audioFolder.appending(path: audioName), to: heldURL)) != nil {
                var heldTake = take
                heldTake.duration = duration
                heldTake.state = .writing
                heldTake.momentFlags = flags.isEmpty ? nil : flags
                held = PendingDiscard(
                    take: heldTake,
                    addition: addition,
                    heldAudioURL: heldURL,
                    originalAudioName: audioName,
                    deviceUID: deviceUID
                )
            }
        }
        if isContinuation {
            clearPendingContinuation(for: take.id, removeFile: true)
        } else {
            store.delete(take.id)
        }
        if let held {
            pendingDiscard = held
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
        // An addition goes back onto its dictation, if that is still there.
        var restored = held.take
        if var addition = held.addition {
            guard let base = store.take(held.take.id), base.pendingContinuation == nil else {
                try? FileManager.default.removeItem(at: held.heldAudioURL)
                return
            }
            restored = base
            addition.baseText = base.text
            addition.baseDuration = base.duration
            restored.pendingContinuation = addition
            pendingFlagsByTake[base.id] = held.take.momentFlags
        } else {
            restored.audioFileName = held.originalAudioName
        }
        let dest = store.audioFolder.appending(path: held.originalAudioName)
        guard (try? FileManager.default.moveItem(at: held.heldAudioURL, to: dest)) != nil else {
            try? FileManager.default.removeItem(at: held.heldAudioURL)
            return
        }
        if held.addition == nil { store.insert(restored) } else { store.update(restored) }
        if let uid = held.deviceUID {
            takeDeviceUIDs[restored.id] = uid
        }
        Task {
            if held.addition == nil {
                await write(restored.id, since: .now)
            } else {
                await finishContinuation(restored.id)
            }
        }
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
    func delete(_ id: Take.ID) { delete([id]) }

    private func delete(_ ids: Set<Take.ID>) {
        guard !ids.isEmpty else { return }
        for id in ids {
            removeFromStage(id)
            if keyboardTake?.id == id { keyboardTake = nil }
            if keyboardHandoff?.id == id {
                KeyboardBridge.discardPendingInsertion(for: id, container: keyboardContainer)
                keyboardHandoff = nil
            }
            if var delivery = deliveries[id] {
                delivery.disposition = .deletedAlone
                delivery.cancelRecognition?()
                delivery.cancelMerge?()
                if let audio = delivery.workingAudio {
                    try? FileManager.default.removeItem(at: audio)
                    delivery.workingAudio = nil
                }
                deliveries[id] = delivery
            }
            pendingFlagsByTake.removeValue(forKey: id)
            if heldTakeID == id { endHoldSession() }
            card(for: id)?.cancel()
            backgroundPaused.remove(id)
            progress[id] = nil
            drafts[id] = nil
            if continuingID == id { continuingID = nil }
        }
        // The words of a deleted take do not stay in memory either.
        if let last = lastWritten, ids.contains(last) {
            lastWritten = nil
            lastDictationSummary = nil
        }
        store.delete(ids)
        dismissCrashDrafts(ids)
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
        guard deliveries[id] == nil, !writing.contains(id), let take = store.take(id) else { return }
        let forKeyboard = keyboardTake?.id == id
        let keyboardField = forKeyboard ? keyboardTake?.field : nil
        if forKeyboard { keyboardTake = nil }
        let token = beginDelivery(
            for: take, partAudioName: nil, copies: copies,
            isForKeyboard: forKeyboard, keyboardField: keyboardField
        )
        defer { endDelivery(id, token: token) }
        await writeOwned(id, since: stoppedAt, heard: heard, copies: copies, capture: capture, token: token)
    }

    private func writeOwned(
        _ id: Take.ID, since stoppedAt: ContinuousClock.Instant, heard: LiveWriting.Heard?,
        copies: Bool, capture: UInt64?, token: UUID
    ) async {
        guard deliveries[id]?.token == token, deliveries[id]?.disposition != .deletedAlone,
              !writing.contains(id) else { return }
        if heard != nil {
            await performWrite(id, since: stoppedAt, heard: heard, copies: copies, capture: capture)
            return
        }
        // Serialize file writes so multiple big files run one after another
        // instead of competing for the engine and memory.
        let unfinished = store.take(id)?.state == .writing
        let previous = writeTail
        let job = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, self.deliveries[id]?.token == token,
                  self.deliveries[id]?.disposition != .deletedAlone else { return }
            // Asked for twice, it is written once: the person may have
            // changed the words since.
            if unfinished, self.store.take(id)?.state != .writing,
               self.deliveries[id]?.disposition != .deletedAll {
                return
            }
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
            deliveries[id]?.cancelRecognition = nil
            backgroundPaused.remove(id)
            updateIdleTimer()
        }
        guard let initialDelivery = deliveries[id], initialDelivery.disposition != .deletedAlone,
              var take = store.take(id) ?? (initialDelivery.disposition == .deletedAll ? initialDelivery.take : nil),
              !writing.contains(id), take.voiceLockSuppressed != true,
              take.pendingContinuation == nil else { return }
        let before = take
        // Words it had before stay whatever comes of this: only new words may
        // take their place.
        let hadWords = !before.text.isEmpty
        guard let audio = initialDelivery.workingAudio ?? store.audioURL(for: take) else {
            if initialDelivery.disposition == .deletedAll { return }
            if hadWords { return keepWords(of: id) }
            take.state = .failed(String(localized: "The recording is missing."))
            store.update(take)
            card(for: id)?.failed(duration: take.duration)
            return
        }
        writing.insert(id)
        updateIdleTimer()
        defer {
            writing.remove(id)
            updateIdleTimer()
        }
        if initialDelivery.disposition == .alive {
            take.state = .writing
            store.update(take)
        }

        // Writing finishes if the person switches away briefly; if a long file
        // outlives iOS's background allowance, pause cleanly rather than letting
        // the system terminate the app, and resume on return to the foreground.
        let background = BackgroundAllowance(name: "Writing a take") { [weak self] in
            Task { @MainActor [weak self] in
                self?.pauseForBackground(id)
            }
        }
        defer { background.end() }

        readAgain()
        let lockedKey = take.voiceLockDeviceKey
        let recordedDeviceUID = takeDeviceUIDs.removeValue(forKey: id) ?? (capture == nil ? lockedKey : nil)
        let onProgress: @Sendable (FileTranscriptionProgress) -> Void = { [weak self] update in
            Task { @MainActor [weak self] in
                self?.applyProgress(update, to: id)
            }
        }
        let work = recognition(
            of: audio, heard: heard, duration: take.duration, deviceUID: recordedDeviceUID,
            isDictation: take.source == .microphone,
            isMicrophone: take.source == .microphone && take.fromKeyboard != true, onProgress: onProgress
        )
        deliveries[id]?.cancelRecognition = { work.cancel() }

        do {
            let words: Writer.Words
            do {
                words = try await work.value
            } catch {
                // "Delete all" moved the store file before recognition opened it; retry from the temporary audio.
                guard deliveries[id]?.disposition == .deletedAll, !Task.isCancelled, !backgroundPaused.contains(id),
                      let fallback = deliveries[id]?.workingAudio, fallback != audio,
                      FileManager.default.fileExists(atPath: fallback.path) else {
                    throw error
                }
                let retry = recognition(
                    of: fallback, heard: heard, duration: take.duration, deviceUID: recordedDeviceUID,
                    isDictation: take.source == .microphone,
                    isMicrophone: take.source == .microphone && take.fromKeyboard != true
                )
                deliveries[id]?.cancelRecognition = { retry.cancel() }
                words = try await retry.value
            }
            // Finish the decision before exposing a written take to the keyboard.
            guard let midDelivery = deliveries[id], midDelivery.disposition != .deletedAlone else { return }
            guard midDelivery.disposition == .deletedAll || store.take(id) != nil else { return }
            let microphone = lockedKey != nil || (take.source == .microphone && take.fromKeyboard != true)
            var verdict: Verdict
            if microphone {
                let voiceAudio = midDelivery.workingAudio ?? audio
                verdict = await acceptedWords(
                    words, audio: voiceAudio, deviceUID: recordedDeviceUID,
                    capture: midDelivery.disposition == .deletedAll ? nil : capture, locked: lockedKey != nil
                )
                if case .refused = verdict,
                   deliveries[id]?.disposition == .deletedAll,
                   let fallback = deliveries[id]?.workingAudio, fallback != voiceAudio,
                   FileManager.default.fileExists(atPath: fallback.path) {
                    verdict = await acceptedWords(
                        words, audio: fallback, deviceUID: recordedDeviceUID,
                        capture: nil, locked: lockedKey != nil
                    )
                }
            } else {
                verdict = .accepted(words.text, words.heard)
            }
            var refusesAVoice = false
            if case .refused(nil) = verdict {
                refusesAVoice = await isAVoice(in: words, audio: midDelivery.workingAudio ?? audio)
            }
            guard let finalDelivery = deliveries[id], finalDelivery.disposition != .deletedAlone else { return }
            if finalDelivery.disposition == .deletedAll {
                guard case let .accepted(finalText, _) = verdict else { return }
                deliverAfterDeleteAll(finalText, for: finalDelivery)
                return
            }
            if case let .refused(reason?) = verdict { show(.message(reason), for: 3) }
            guard var current = store.take(id) else { return }
            dismissCrashDraft(id)
            guard case let .accepted(finalText, finalHeard) = verdict else {
                // The lock can miss its own person, so a new recording keeps
                // its sound and none of the words. A rewrite must leave the
                // saved text, audio and timestamps exactly as they were. One
                // the lock could not compare says why, and can be tried again.
                var reason: String?
                if case let .refused(why) = verdict { reason = why }
                if !hadWords {
                    current.state = reason.map { .failed($0) } ?? .silent
                    current.voiceLockDeviceKey = current.voiceLockDeviceKey ?? lockedKey ?? VoiceLockProfileStore.deviceKey(for: recordedDeviceUID)
                    current.isVoiceRefused = refusesAVoice
                    if current.duration == 0 { current.duration = words.audioDuration }
                    store.update(current)
                    if before.state == .writing, reason == nil { tellWatch(current) }
                    if keepDictations == .never, reason == nil {
                        markShown()
                        show(.message(current.wordlessTitle), for: 3)
                    }
                } else {
                    keepWords(of: id, says: reason == nil)
                }
                if heldTakeID == id { endHoldSession() }
                syncKeyboardSnapshot()
                if reason == nil { card(for: id)?.cancel() } else { card(for: id)?.failed(duration: current.duration) }
                return
            }
            if finalText.isEmpty, hadWords {
                keepWords(of: id)
                syncKeyboardSnapshot()
                card(for: id)?.cancel()
                return
            }
            current.text = finalText
            current.state = finalText.isEmpty ? .silent : .written
            if current.duration == 0 { current.duration = words.audioDuration }
            current.writtenIn = Self.seconds(stoppedAt.duration(to: .now))
            store.update(current)
            store.setTimes(finalHeard, for: current.id)
            if before.state == .writing { tellWatch(current) }
            syncKeyboardSnapshot()
            let forKeyboard = finalDelivery.isForKeyboard && current.hasWords
            let keyboardField = finalDelivery.keyboardField
            let copied = copies && current.hasWords && copiesEachTake && current.source == .microphone
                && current.fromKeyboard != true && current.fromWatch != true
            if forKeyboard {
                KeyboardBridge.writePendingInsertion(
                    current.text, container: keyboardContainer, field: keyboardField, take: current.id
                )
                keyboardHandoff = (id: current.id, copied: copied)
            }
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
                if !copied, !forKeyboard { say(String(localized: "Done")) }
                lastWritten = current.id
                if keepDictations == .never, current.fromWatch != true {
                    stage(current, arrived: !copies || current.fromKeyboard == true)
                }
                lastDictationSummary = (current.recordedAt, current.text)
                // A take written again was counted the first time.
                if before.writtenIn == nil || before.text.isEmpty { recordStatsIfAllowed(for: current) }
            } else if capture == voiceLockCaptureNumber, phase == .idle {
                show(.message(String(localized: "No words were heard in this recording.")), for: 3)
            }
            if keepDictations == .never {
                letGo(current)
            } else if let maxAge = keepDictations.maxAgeSeconds {
                prune(olderThan: maxAge)
            }
            syncKeyboardSnapshot()
            card(for: id)?.written(wordCount: Self.wordCount(current.text), copied: copied, duration: current.duration)
        } catch {
            // If deleted mid-write or paused because iOS background time ran out,
            // keep the take quiet (.writing) so returning to the app resumes it.
            guard deliveries[id]?.disposition == .alive, var current = store.take(id) else { return }
            if backgroundPaused.contains(id) {
                current.state = .writing
                store.update(current)
                return
            }
            let message = Self.describe(error)
            if hadWords {
                keepWords(of: id)
            } else {
                current.state = .failed(message)
                store.update(current)
            }
            if capture == voiceLockCaptureNumber, phase == .idle {
                show(.message(message), for: 4)
            }
            card(for: id)?.failed(duration: current.duration)
        }
    }

    /// A take could not be written again: it is as it was, words, times and
    /// edits.
    private func keepWords(of id: Take.ID, says: Bool = true) {
        guard var take = store.take(id) else { return }
        take.state = .written
        store.update(take)
        guard says else { return }
        show(.message(String(localized: "The dictation could not be written again. Its words are as they were.")), for: 3)
    }

    /// The watch lets its copy go on any answer, so it gets one only when
    /// this iPhone has everything on its disk.
    private func tellWatch(_ take: Take) {
        if take.fromWatch == true, store.saveFailure == nil { onWatchWords?(take) }
    }

    /// Under "Never" a written take is not kept. One from the watch arrives
    /// when nobody looks, so it goes only after this iPhone has shown it.
    private func letGo(_ take: Take) {
        if take.countsFrom == nil { store.delete(take.id) } else { markShown() }
    }

    /// What arrived from the watch and is written now stands on the page: from
    /// here on "Keep dictations" counts.
    private func markShown(now: Date = .now) {
        guard hasReader, stageResult == nil, phase == .idle else { return }
        var shown = store.takes.filter { $0.countsFrom == .distantFuture && $0.state != .writing }
        guard !shown.isEmpty else { return }
        for index in shown.indices { shown[index].countsFrom = now }
        store.update(shown)
    }

    private func pauseForBackground(_ id: Take.ID) {
        guard writing.contains(id) else { return }
        backgroundPaused.insert(id)
        deliveries[id]?.cancelRecognition?()
    }

    /// The words of a sound: cleaned from what the page heard while it was
    /// spoken, or recognized whole. New recordings and additions
    /// both begin here and go on to `acceptedWords`.
    private func recognition(
        of audio: URL, heard: LiveWriting.Heard?, duration: TimeInterval, deviceUID: String?,
        isDictation: Bool = true, isMicrophone: Bool = true, onProgress: @escaping @Sendable (FileTranscriptionProgress) -> Void = { _ in }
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
                fileURL: audio, isDictation: isDictation, polish: polish, speakerConditioning: conditioning,
                onProgress: onProgress
            )
        }
    }

    private enum Verdict {
        case accepted(String, [TimedWord])
        /// None of the words are the owner's, or, with the reason, the lock
        /// had no way to tell.
        case refused(String?)
    }

    /// One decision for new recordings and additions. Only the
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
        case .unavailable:
            return .refused(String(localized: "Voice Lock is unavailable. Check Voice Lock in Settings."))
        case .passThrough(let reason):
            guard requiresMatch && reason != .speakerMatched else { return all }
            if reason == .similarityUnavailable {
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

    /// Whether somebody talked in a take that Voice Lock left without words. What was written
    /// and refused is somebody's; without a word the sound has to say it.
    private func isAVoice(in words: Writer.Words, audio: URL) async -> Bool {
        guard words.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return true }
        return await Task.detached(priority: .userInitiated) {
            guard let samples = try? AudioFileReader().samples(from: audio) else { return false }
            return BlankWhisper.isAVoice(samples)
        }.value
    }

    private func applyProgress(_ update: FileTranscriptionProgress, to id: Take.ID) {
        guard writing.contains(id), deliveries[id]?.disposition == .alive else { return }
        card(for: id)?.stillGoing()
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
    /// clipboard is left alone. If no words come, the take keeps those it had.
    func writeAgain(_ id: Take.ID) async {
        guard let take = store.take(id), take.state != .writing, take.pendingContinuation == nil else { return }
        await write(id, copies: false)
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
            show(.message(Self.couldNotOpen(error)), for: 3.5)
            return nil
        }
        let take = Take(id: takeID, duration: 0, state: .writing, audioFileName: stagedName, source: .file)
        store.insert(take)
        // Not in the saved list, nothing would lead to its sound after a
        // restart. What was shared goes back to where it waited.
        if store.saveFailure != nil {
            if !FileManager.default.fileExists(atPath: file.path) {
                try? FileManager.default.moveItem(at: audioFolder.appending(path: stagedName), to: file)
            }
            store.delete(take.id)
            return nil
        }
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
    /// shared App Group container, and those that arrive while it does.
    func importPendingSharedFiles(container: URL? = nil) async {
        guard !drainingShared else { return }
        drainingShared = true
        defer { drainingShared = false }
        var tried: Set<URL> = []
        while let url = SharedImports.listPending(container: container).first(where: { !tried.contains($0) }) {
            tried.insert(url)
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
        pendingKeyboardImport = nil
        await collectKeyboardTakes()
        guard let folder = KeyboardTakes.existingFolder(container: keyboardContainer),
              KeyboardTakes.hasUnfinishedAudio(in: folder) else { return }
        scheduleKeyboardSweep(in: folder)
    }

    private func scheduleKeyboardSweep(in folder: URL) {
        // The keyboard can still be writing its note when History becomes
        // active. Pick it up promptly, or recover/drop a file after it settles.
        pendingKeyboardImport?.cancel()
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
        // A list that is still locked may hold them already.
        guard !isCollecting, let folder = KeyboardTakes.existingFolder(container: keyboardContainer), !store.isUnread else { return }
        isCollecting = true
        let clearing = clearings
        let arrived = await Task.detached(priority: .userInitiated) {
            KeyboardTakes.removeLateNotes(in: folder)
            return KeyboardTakes.waiting(in: folder)
        }.value
        guard clearings == clearing else {
            for waiting in arrived { KeyboardTakes.remove(waiting.id, in: folder) }
            isCollecting = false
            syncKeyboardSnapshot()
            return
        }
        var marksChanged = false
        for id in Array(deletedKeyboardAudio.keys)
        where !FileManager.default.fileExists(atPath: KeyboardTakes.audioURL(for: id, in: folder).path) {
            deletedKeyboardAudio.removeValue(forKey: id)
            marksChanged = true
        }
        var unwritten: [Take.ID] = []
        var written: [(take: Take, landed: Bool)] = []
        for (count, waiting) in arrived.enumerated() {
            // Weeks of them do not hold up the screen.
            if count % 10 == 9 { await Task.yield() }
            if clearings != clearing { break }
            if let mark = deletedKeyboardAudio[waiting.id] {
                deletedKeyboardAudio.removeValue(forKey: waiting.id)
                marksChanged = true
                if !mark.grew(modifiedAt: waiting.modifiedAt, size: waiting.fileSize) {
                    // Its recording had stopped before "Delete all".
                    KeyboardTakes.remove(waiting.id, in: folder)
                    continue
                }
            }
            guard store.take(waiting.id) == nil else {
                KeyboardTakes.remove(waiting.id, in: folder)
                continue
            }
            let audio = store.newAudioURL(for: waiting.id)
            try? FileManager.default.removeItem(at: audio)
            var take = Take(
                id: waiting.id, recordedAt: waiting.recordedAt, duration: waiting.note?.duration ?? 0,
                audioFileName: audio.lastPathComponent
            )
            take.fromKeyboard = true
            // One with a note is whole. It is copied, and stays with the
            // keyboard until the list with all of them is saved.
            if let note = waiting.note {
                guard (try? FileManager.default.copyItem(at: waiting.audio, to: audio)) != nil else { continue }
                take.text = note.text
                take.state = note.text.isEmpty ? .silent : .written
                take.writtenIn = note.writtenIn
                store.setTimes(note.heard, for: take.id)
                written.append((take, note.landed == true))
                continue
            }
            // The keyboard was ended before it could finish the file. The file
            // itself is moved: a keyboard that wakes adds its last sound to it.
            // One that cannot be moved stays where it is, for next time.
            guard (try? FileManager.default.moveItem(at: waiting.audio, to: audio)) != nil else { continue }
            try? WaveFileWriter.mend(audio)
            store.insert(take)
            // Not in the saved list, nothing would lead to it after a restart:
            // it goes back and waits for next time.
            if store.saveFailure != nil, (try? FileManager.default.moveItem(at: audio, to: waiting.audio)) != nil {
                store.delete(take.id)
                continue
            }
            KeyboardTakes.remove(waiting.id, in: folder)
            unwritten.append(take.id)
        }
        // "Delete all" was said meanwhile, and means all that came by then.
        guard clearings == clearing else {
            for waiting in arrived { KeyboardTakes.remove(waiting.id, in: folder) }
            isCollecting = false
            syncKeyboardSnapshot()
            return
        }
        if marksChanged { saveDeletedKeyboardAudio() }
        if !written.isEmpty {
            let ids = Set(written.map { $0.take.id })
            store.insert(written.map { $0.take })
            if store.saveFailure != nil {
                // Only the copies go; the dictations wait for next time.
                store.delete(ids)
            } else {
                for id in ids { KeyboardTakes.remove(id, in: folder) }
                if keepDictations == .never {
                    // The keyboard was closed before they were put in: they
                    // stand nowhere else.
                    for (take, landed) in written where take.hasWords && !landed { stage(take, arrived: true) }
                    store.delete(ids)
                }
            }
        }
        isCollecting = false
        syncKeyboardSnapshot()
        // Without the model they wait as `.writing`, and are written when it opens.
        guard isModelOpen else { return }
        for id in unwritten { await write(id) }
    }

    func reportFilePickerFailure(_ error: any Error) {
        show(.message(Self.couldNotOpen(error)), for: 3.5)
    }

    func copy(_ take: Take) {
        guard take.hasWords, take.voiceLockSuppressed != true else { return }
        Clipboard.copy(take.text)
        show(.copied)
        if oneShotStageIDs.remove(take.id) != nil {
            removeFromStage(take.id)
        }
    }

    /// Writes a pending continuation segment, appends its audio to the take,
    /// joins the new words onto the existing text, and shifts word timestamps.
    func finishContinuation(
        _ id: Take.ID,
        since stoppedAt: ContinuousClock.Instant = .now,
        heard: LiveWriting.Heard? = nil,
        copies: Bool = true, capture: UInt64? = nil
    ) async {
        guard deliveries[id] == nil, !writing.contains(id), current?.id != id,
              let take = store.take(id), let partName = take.pendingContinuation?.audioFileName else { return }
        let token = beginDelivery(for: take, partAudioName: partName, copies: copies)
        defer { endDelivery(id, token: token) }
        await finishOwnedContinuation(
            id, since: stoppedAt, heard: heard, copies: copies, capture: capture, token: token
        )
    }

    private func finishOwnedContinuation(
        _ id: Take.ID,
        since stoppedAt: ContinuousClock.Instant,
        heard: LiveWriting.Heard?,
        copies: Bool,
        capture: UInt64?,
        token: UUID
    ) async {
        guard deliveries[id]?.token == token, deliveries[id]?.disposition != .deletedAlone,
              !writing.contains(id), current?.id != id else { return }
        if heard != nil {
            await performContinuationWrite(id, since: stoppedAt, heard: heard, copies: copies, capture: capture)
            return
        }
        let previous = writeTail
        let job = Task { @MainActor [weak self] in
            await previous?.value
            guard let self, self.deliveries[id]?.token == token,
                  self.deliveries[id]?.disposition != .deletedAlone else { return }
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
            deliveries[id]?.cancelRecognition = nil
            deliveries[id]?.cancelMerge = nil
            backgroundPaused.remove(id)
            updateIdleTimer()
        }
        guard let initialDelivery = deliveries[id], initialDelivery.disposition != .deletedAlone,
              let take = store.take(id) ?? (initialDelivery.disposition == .deletedAll ? initialDelivery.take : nil),
              take.pendingContinuation != nil, take.voiceLockSuppressed != true, !writing.contains(id) else { return }
        guard let partURL = initialDelivery.workingAudio ?? store.pendingAudioURL(for: take) else {
            if initialDelivery.disposition == .deletedAll { return }
            clearPendingContinuation(for: id, removeFile: false)
            card(for: id)?.failed(duration: take.duration)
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
        deliveries[id]?.cancelRecognition = { work.cancel() }

        var acceptedAddition: String?
        do {
            let added: Writer.Words
            do {
                added = try await work.value
            } catch {
                guard deliveries[id]?.disposition == .deletedAll, !Task.isCancelled, !backgroundPaused.contains(id),
                      let fallback = deliveries[id]?.workingAudio, fallback != partURL,
                      FileManager.default.fileExists(atPath: fallback.path) else {
                    throw error
                }
                let retry = recognition(of: fallback, heard: heard, duration: 0, deviceUID: recordedDeviceUID)
                deliveries[id]?.cancelRecognition = { retry.cancel() }
                added = try await retry.value
            }
            guard let midDelivery = deliveries[id], midDelivery.disposition != .deletedAlone else { return }
            let voiceAudio = midDelivery.workingAudio ?? partURL
            var verdict = await acceptedWords(
                added, audio: voiceAudio, deviceUID: recordedDeviceUID,
                capture: midDelivery.disposition == .deletedAll ? nil : capture, locked: lockedKey != nil
            )
            if case .refused = verdict,
               deliveries[id]?.disposition == .deletedAll,
               let fallback = deliveries[id]?.workingAudio, fallback != voiceAudio,
               FileManager.default.fileExists(atPath: fallback.path) {
                verdict = await acceptedWords(
                    added, audio: fallback, deviceUID: recordedDeviceUID,
                    capture: nil, locked: lockedKey != nil
                )
            }
            var refusesAVoice = false
            if case .refused(nil) = verdict { refusesAVoice = await isAVoice(in: added, audio: voiceAudio) }
            guard let postVoiceDelivery = deliveries[id], postVoiceDelivery.disposition != .deletedAlone else { return }
            if case let .refused(reason?) = verdict {
                if postVoiceDelivery.disposition == .deletedAll { return }
                // Nobody can say whose words these are: the addition waits.
                card(for: id)?.failed(duration: take.duration)
                show(.message(reason), for: 3)
                return
            }
            var trimmedAdded = "", addedHeard: [TimedWord] = [], isOthers = true
            if case let .accepted(text, times) = verdict {
                trimmedAdded = text.trimmingCharacters(in: .whitespacesAndNewlines)
                addedHeard = times
                isOthers = false
            }
            if postVoiceDelivery.disposition == .deletedAll {
                deliverAfterDeleteAll(trimmedAdded, for: postVoiceDelivery)
                return
            }
            guard !trimmedAdded.isEmpty else {
                // Without words the addition's sound stays as a recording of
                // its own, as it would had it not been an addition. If that
                // cannot be saved, it stays the addition it was.
                guard var latest = store.take(id), latest.pendingContinuation == take.pendingContinuation else { return }
                var part = Take(duration: added.audioDuration, state: .silent, audioFileName: partURL.lastPathComponent)
                part.voiceLockDeviceKey = lockedKey
                    ?? (isOthers ? VoiceLockProfileStore.deviceKey(for: recordedDeviceUID) : nil)
                part.isVoiceRefused = refusesAVoice
                if keepDictations == .never, !isOthers {
                    clearPendingContinuation(for: id, removeFile: true)
                } else {
                    latest.pendingContinuation = nil
                    try store.commitContinuation(latest, separating: part)
                    dismissCrashDraft(id)
                }
                if !isOthers {
                    show(.message(String(localized: "Nothing new heard.")))
                } else if keepDictations == .never {
                    show(.message(part.wordlessTitle), for: 3)
                }
                card(for: id)?.cancel()
                return
            }
            acceptedAddition = trimmedAdded

            // Write to a new file. Keep both inputs until the index commits,
            // so a failed save or interrupted merge can be retried exactly once.
            guard store.take(id)?.pendingContinuation == take.pendingContinuation else { return }
            let baseAudioURL = store.audioURL(for: take)
            if take.audioFileName != nil && baseAudioURL == nil { throw CocoaError(.fileNoSuchFile) }
            let mergedURL = store.audioFolder.appending(path: "\(id.uuidString)-\(UUID().uuidString).wav")
            var committed = false
            defer { if !committed { try? FileManager.default.removeItem(at: mergedURL) } }
            let mergeAudio = mergeContinuationAudio
            let mergeTask = Task {
                try await mergeAudio(baseAudioURL, partURL, mergedURL)
            }
            deliveries[id]?.cancelMerge = { mergeTask.cancel() }
            let merge = try await mergeTask.value
            deliveries[id]?.cancelMerge = nil

            if let afterMerge = deliveries[id] {
                if afterMerge.disposition == .deletedAlone { return }
                if afterMerge.disposition == .deletedAll {
                    deliverAfterDeleteAll(trimmedAdded, for: afterMerge)
                    return
                }
            }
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
            if !copied { say(String(localized: "Done")) }
            if latest.hasWords && latest.voiceLockSuppressed != true {
                lastWritten = latest.id
                lastDictationSummary = (latest.recordedAt, latest.text)
                recordStatsIfAllowed(for: Take(
                    recordedAt: now, duration: segmentDuration, text: trimmedAdded, state: .written
                ))
            }
            card(for: id)?.written(wordCount: Self.wordCount(latest.text), copied: copied, duration: latest.duration)
        } catch {
            if let afterError = deliveries[id] {
                if afterError.disposition == .deletedAlone { return }
                if afterError.disposition == .deletedAll {
                    if let acceptedAddition {
                        deliverAfterDeleteAll(acceptedAddition, for: afterError)
                    }
                    return
                }
            }
            guard let current = store.take(id) else { return }
            if backgroundPaused.contains(id) {
                return
            }
            card(for: id)?.failed(duration: current.duration)
            show(.message(String(localized: "The new part could not be written. \(Self.describe(error))")), for: 3.5)
        }
    }

    func writeUnfinished() async {
        for take in store.unfinished
        where take.id != current?.id && take.id != continuingID
            && !writing.contains(take.id) && deliveries[take.id] == nil {
            // Deleted meanwhile, the model leaves the rest waiting for the next one.
            guard isModelOpen else { return }
            let copies = !fromEarlierRun.contains(take.id) && !store.found.contains(take.id)
            if take.pendingContinuation != nil {
                await finishContinuation(take.id, copies: copies)
            } else {
                // What was said before the app was closed does not replace
                // what is on the clipboard now.
                await write(take.id, copies: copies)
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

    /// The watch can start the app before the iPhone is first unlocked, and
    /// then neither a file nor a setting can be read. Without this Voice Lock
    /// would let everyone through, and "Never" would keep everything, until
    /// the next start. `unlocked` is for when the person looks at the app: a
    /// file that still cannot be read then is damaged.
    private func readAgain(unlocked: Bool = false) {
        guard startedLocked else { return }
        store.readAgain()
        guard unlocked || !(store.isUnread || voiceLockStore.isUnreadable) else { return }
        startedLocked = store.isUnread
        defaults.synchronize()
        voiceLockProfiles = voiceLockStore.loadAll()
        voiceLockProfile = voiceLockStore.load()
        statsSnapshot = statsStore.load()
        deletedKeyboardAudio = loadDeletedKeyboardAudio()
        let saved = SavedChoices(defaults)
        readsAgain = true
        adopt(\.copiesEachTake, saved.copiesEachTake)
        adopt(\.voiceLockEnabled, saved.voiceLockEnabled)
        adopt(\.showRecentDictationsOnKeyboard, saved.showRecentDictationsOnKeyboard)
        adopt(\.coverHistoryText, saved.coverHistoryText)
        adopt(\.showWordsWhileTalking, saved.showWordsWhileTalking)
        adopt(\.keepDictations, saved.keepDictations)
        adopt(\.preferBuiltInMicOverAirPods, saved.preferBuiltInMicOverAirPods)
        adopt(\.duckBackgroundAudio, saved.duckBackgroundAudio)
        adopt(\.spotlightIndexingEnabled, saved.spotlightIndexingEnabled)
        readsAgain = false
        applyRetention(atLaunch: true)
        takeUpInterrupted()
        syncKeyboardSnapshot()
    }

    private func adopt<Value: Equatable>(_ setting: ReferenceWritableKeyPath<Dictation, Value>, _ value: Value) {
        if self[keyPath: setting] != value { self[keyPath: setting] = value }
    }

    /// The voice is kept here and cannot be read, so nothing is learned over it.
    var voiceIsUnreadable: Bool { voiceLockStore.isUnreadable }

    private var hasEnrolledVoice: Bool {
        voiceLockEnabled && knowsVoice
    }

    /// What writes the words of one take while it is spoken.
    private func listener(on deviceUID: String?) -> LiveWriting {
        let quiet = QuietTake()
        // The marks the engine adds afterwards would come and go in a look
        // into speech. At a breath they stay: the take may end with that look.
        let hear: @Sendable (Bool, [Float], @escaping @Sendable () -> Bool) async throws -> ASRResult = {
            [weak self, writer] marks, samples, shouldYield in
            // Voice Lock knows the voice as the microphone hears it.
            var speaker: SpeakerConditioning?
            if writer.hasSpeakerConditioning, let self {
                speaker = await self.prepareSpeakerConditioning(samples: samples, deviceUID: deviceUID)
            }
            return try await writer.hear(
                quiet.raised(samples), speakerConditioning: speaker, marks: marks, shouldYield: shouldYield
            )
        }
        let live = LiveWriting(
            listen: { try await hear(true, $0, $1) },
            look: { try await hear(false, $0, $1) },
            hasSpeech: { [writer] in try await writer.hasSpeech(after: $0, in: $1) },
            polish: polish
        )
        checkLiveSpeaker(live, deviceUID: deviceUID)
        live.hasReader = hasReader
        return live
    }

    private func checkLiveSpeaker(_ live: LiveWriting, deviceUID: String?) {
        guard hasEnrolledVoice else { return }
        live.previewCheck = { [weak self] samples, words in
            guard let self, let backend = self.voiceLockBackend, backend.isModelReady() else { return false }
            let times = words.map { TimedWord(text: $0.text, start: $0.start, end: $0.end) }
            let verdict = await self.checkSpeaker(samples, words: times, deviceUID: deviceUID,
                                                 backend: backend, capture: nil)
            // A mixed preview can change at the next recognition pass. Publish
            // only the filtered final words when the whole piece isn't a match.
            return verdict == .passThrough(.speakerMatched)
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
        let gate = voiceLockGate
        let stats = await Task.detached(priority: .userInitiated) {
            VoiceLockGate.analyzeAudio(samples: samples)
        }.value
        guard let known = voiceLockReference(forDeviceUID: deviceUID) else {
            // No voice is known yet: the first clean takes teach it.
            if voiceLockEnabled, let capture, capture > voiceLockRevokedThrough {
                let isClean = await Task.detached(priority: .userInitiated) {
                    gate.isCleanEnrollmentCandidate(stats: stats, samples: samples)
                }.value
                if isClean, voiceLockEnabled, capture > voiceLockRevokedThrough,
                   voiceLockReference(forDeviceUID: deviceUID) == nil {
                    scheduleBackgroundVoiceLockEnrollment(
                        audio: samples, stats: stats, deviceUID: deviceUID, backend: backend, capture: capture
                    )
                }
            }
            return .passThrough(.profileNotReady)
        }
        // The voice is compared on the terms of the microphone that taught it.
        if let reason = gate.precheckFailOpen(
            stats: stats, activeDeviceUID: known.enrolledDeviceUID, profile: known
        ) { return .passThrough(reason) }
        return await compare(samples, words: words, stats: stats, with: known, backend: backend)
    }

    /// Whose voice the words are in.
    private func compare(
        _ samples: [Float], words: [TimedWord], stats: VoiceLockAudioStats,
        with known: VoiceLockProfile, backend: VoiceLockBackend
    ) async -> VoiceLockWordFilterResult {
        let gate = voiceLockGate
        if !words.isEmpty,
           let scanFn = backend.voiceScan,
           let scanned = await scanFn(samples, known.embedding) {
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

        let similarity = await backend.voiceSimilarity(samples, known.embedding)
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
                      self.voiceLockEnabled, !self.knowsVoice, !self.voiceLockStore.isUnreadable,
                      capture > self.voiceLockRevokedThrough else { return }
                guard let updated = gate.enroll(
                    profile: self.voiceLockProfile(forDeviceUID: deviceUID),
                    embedding: embedding,
                    stats: stats,
                    activeDeviceUID: deviceUID
                ) else { return }
                try? self.saveVoice(updated)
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
            var loudest: Float = -.infinity
            var voice = Self.quietVoice()
            var ticks = 0
            while !Task.isCancelled {
                guard let self else { return }
                self.liveActivity?.stillGoing()
                if self.isPaused {
                    try? await Task.sleep(for: .milliseconds(50))
                    continue
                }
                loudest = max(loudest, self.recorder.decibels())
                ticks += 1
                if ticks % 200 == 0 {
                    self.saveCrashRecoveryCheckpoint(waits: false)
                }
                if ticks % 20 == 0, self.watchesQuietWhileRecording {
                    let seconds = self.quietClock()
                    let heard = Self.hears(loudest, by: &voice)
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
        if let words = notice.spoken { say(words) }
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

    /// Says how something ended to whoever uses VoiceOver: after the button that
    /// was pressed has said its own name, and never into an open microphone.
    func say(_ words: String) {
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, self.voiceLockTeachingTask == nil else { return }
            switch self.phase {
            case .starting, .recording: return
            case .idle, .paused: break
            }
            var speech = AttributedString(words)
            speech.accessibilitySpeechAnnouncementPriority = .high
            AccessibilityNotification.Announcement(speech).post()
        }
    }

    static func wordCount(_ text: String) -> Int {
        text.split { $0.isWhitespace || $0.isNewline }.count
    }

    static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    /// Why a file did not open. The system's own sentence about a file begins
    /// with the same words as ours, so it stands alone.
    static func couldNotOpen(_ error: any Error) -> String {
        let why = describe(error)
        let ns = error as NSError
        return ns.domain == NSCocoaErrorDomain && why == ns.localizedDescription
            ? why : String(localized: "That file could not be opened. \(why)")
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
