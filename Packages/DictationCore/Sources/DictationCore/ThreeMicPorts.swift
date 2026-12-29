import Foundation

/// Configuration keys and bounds for the built-in three-microphone spatial
/// beamformer. Off by default, with no switch in Settings, until it is counted
/// that they help in front of everything else that cleans a take, and only for a
/// person whose voice is taught (`OreThreeMicProvider.knowsVoice`). Where
/// `enabledKey` is on, eligible Apple Silicon MacBooks use their built-in array
/// and every other Mac or device keeps the single-channel path.
public enum ThreeMicSettings {
    /// Stored `UserDefaults` boolean key (default `false`).
    public static let enabledKey = "threeMicrophonesEnabled"
    /// Default value when no explicit preference is stored.
    public static let defaultEnabled = false
    /// Hidden comparison switch (`UserDefaults` bool, default `false`).
    /// When `true` alongside `enabledKey`, falls back to exact end-of-take
    /// offline joining for A/B comparison against the default live-aim mode.
    public static let offlineComparisonKey = "threeMicrophonesOfflineJoin"
    /// Default value for the offline comparison switch (`false` -> live-aim).
    public static let defaultOfflineComparison = false
    /// Algorithmic analysis-synthesis delay of `ore_mics_live` at 16 kHz (96 ms).
    public static let liveLatencySamples16k = 1_536

    /// Resolves whether three-microphone capture is enabled in `defaults`.
    public static func isEnabled(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: enabledKey) as? Bool ?? defaultEnabled
    }

    /// Resolves whether enabled three-microphone capture joins live (default)
    /// or runs the exact offline join at key release (comparison switch).
    public static func joinMode(in defaults: UserDefaults) -> ThreeMicJoinMode {
        let offline = defaults.object(forKey: offlineComparisonKey) as? Bool ?? defaultOfflineComparison
        return offline ? .offline : .live
    }
    /// Maximum take duration (in seconds) eligible for the exact offline second
    /// pass at key release (under 30 ms for 10 s on Apple Silicon).
    public static let maxOfflineSeconds: Double = 30.0
    /// Expected raw built-in multi-mic channel count on Apple Silicon MacBooks.
    public static let expectedChannelCount = 3
    /// Private file in Application Support storing the quiet-learned 1,025-bin
    /// owner direction relative transfer function prior (~51 KB POD, zero audio
    /// and no voiceprint). Mode `0600`, excluded from backups, removed by
    /// "Delete my voice" and "Delete all".
    public static let directionPriorFileName = "three-mic-direction.orr1"
    /// Private file in Application Support storing the quiet-learned owner mouth
    /// place for the whisper owner judge (64 KB POD, zero audio and no voiceprint).
    /// Mode `0600`, excluded from backups, removed by "Delete my voice" and "Delete all".
    public static let whisperOwnerPlaceFileName = "whisper-owner-place.orr1"
    /// How much louder a raw channel is made for everything after the join.
    ///
    /// macOS raises the built-in microphone when it hands out one channel, and
    /// not its three raw ones: by 29 dB, in a room alone and on 40 pairs of
    /// takes. Without it an ordinary voice stays under
    /// `SpeechSegmenter.Parameters.defaultSpeechPeak`: no pause is heard, a long
    /// take is never cut, hands-free never ends by itself, and a kept recording
    /// can hardly be heard. Measured on one MacBook. An ordinary voice comes out
    /// near 0.3, so there is room for another one.
    public static let rawGain: Float = 28

    /// A raw sample as loud as with one channel. It never clips: over 0.7 it is
    /// bent softly towards 1.
    public static func raised(_ sample: Float) -> Float {
        let loud = sample * rawGain, over = abs(loud) - 0.7
        return over <= 0 ? loud : copysign(0.7 + 0.3 * tanh(over / 0.3), loud)
    }
    /// Supported raw input sample rates for `ore_mics`.
    public static let supportedSampleRates: Set<Int> = [16_000, 48_000]

    /// Whether an ordinary fallback input on an enabled three-mic take is
    /// reading the MacBook's unboosted raw 3-channel built-in array (e.g. while
    /// a call or recent teardown holds Voice Processing) and therefore needs
    /// `raised(_:)` applied once. Leaves switch-off takes, external devices,
    /// and ordinary mono untouched.
    public static func shouldRaiseRawBuiltInFallback(
        isFeatureEnabled: Bool,
        microphoneKind: MicrophoneKind,
        channelCount: Int,
        sampleRate: Double
    ) -> Bool {
        guard isFeatureEnabled,
              microphoneKind == .builtIn,
              channelCount == expectedChannelCount,
              supportedSampleRates.contains(Int(sampleRate.rounded())) else {
            return false
        }
        return true
    }
}

/// Snapshot of the target audio device and runtime environment evaluated before
/// requesting raw three-channel capture. Pure data so every fallback case can
/// be verified without touching hardware.
public struct ThreeMicEligibilityInput: Sendable, Equatable {
    public let isFeatureEnabled: Bool
    public let isAppleSilicon: Bool
    public let isBuiltInDevice: Bool
    public let inputStreamCount: Int
    public let currentChannelCount: Int
    public let sampleRate: Double
    public let isHoggedByOtherProcess: Bool
    public let isRunningSomewhere: Bool
    public let hasSharedMicrophoneFeed: Bool

    public init(
        isFeatureEnabled: Bool,
        isAppleSilicon: Bool,
        isBuiltInDevice: Bool,
        inputStreamCount: Int,
        currentChannelCount: Int,
        sampleRate: Double,
        isHoggedByOtherProcess: Bool,
        isRunningSomewhere: Bool,
        hasSharedMicrophoneFeed: Bool
    ) {
        self.isFeatureEnabled = isFeatureEnabled
        self.isAppleSilicon = isAppleSilicon
        self.isBuiltInDevice = isBuiltInDevice
        self.inputStreamCount = inputStreamCount
        self.currentChannelCount = currentChannelCount
        self.sampleRate = sampleRate
        self.isHoggedByOtherProcess = isHoggedByOtherProcess
        self.isRunningSomewhere = isRunningSomewhere
        self.hasSharedMicrophoneFeed = hasSharedMicrophoneFeed
    }
}

/// Pure eligibility decision for raw three-channel capture on a MacBook's
/// built-in microphone array.
public enum ThreeMicEligibilityDecision: Sendable, Equatable {
    public enum FallbackReason: String, Sendable, Equatable {
        case featureDisabled
        case unsupportedArchitecture
        case sharedFeedActive
        case notBuiltIn
        case hoggedByOtherProcess
        case deviceBusyInCall
        case multipleInputStreams
        case unsupportedSampleRate
        case unexpectedChannelCount
    }

    case useThreeMic
    case fallback(FallbackReason)
}

public enum ThreeMicEligibilityPolicy {
    public static func evaluate(_ input: ThreeMicEligibilityInput) -> ThreeMicEligibilityDecision {
        guard input.isFeatureEnabled else { return .fallback(.featureDisabled) }
        guard input.isAppleSilicon else { return .fallback(.unsupportedArchitecture) }
        guard !input.hasSharedMicrophoneFeed else { return .fallback(.sharedFeedActive) }
        guard input.isBuiltInDevice else { return .fallback(.notBuiltIn) }
        guard !input.isHoggedByOtherProcess else { return .fallback(.hoggedByOtherProcess) }
        guard !input.isRunningSomewhere else { return .fallback(.deviceBusyInCall) }
        guard input.inputStreamCount == 1 else { return .fallback(.multipleInputStreams) }
        let roundedRate = Int(input.sampleRate.rounded())
        guard ThreeMicSettings.supportedSampleRates.contains(roundedRate) else {
            return .fallback(.unsupportedSampleRate)
        }
        // Only open raw 3-ch when the built-in mic is currently in its normal
        // idle 1-ch state. If it is already 3-ch, another app (e.g. a call) is
        // holding Voice Processing on the device.
        guard input.currentChannelCount == 1 else {
            return .fallback(.unexpectedChannelCount)
        }
        return .useThreeMic
    }
}

/// How enabled three-microphone capture joins the raw channels.
public enum ThreeMicJoinMode: String, Sendable, Equatable {
    /// Default: causal live-aim joiner (`ore_mics_live`) streams joined audio
    /// as the person speaks, flushing only the final 96 ms at key release.
    case live
    /// Comparison switch: buffer raw channels and run exact offline joining at
    /// key release.
    case offline
}

/// Snapshot of a live three-microphone joiner's health, reference channel,
/// Voice Lock supervision, and fixed memory footprint.
public struct ThreeMicLiveStats: Sendable, Equatable {
    public let activeChannelsMask: Int
    public let refChannel: Int
    public let usedVoiceLock: Bool
    public let framesProcessed: Int
    public let aimUpdates: Int
    public let channelDead: [Bool]
    public let channelClipped: [Bool]
    public let memoryBytes: Int

    public init(
        activeChannelsMask: Int = 0,
        refChannel: Int = 0,
        usedVoiceLock: Bool = false,
        framesProcessed: Int = 0,
        aimUpdates: Int = 0,
        channelDead: [Bool] = [],
        channelClipped: [Bool] = [],
        memoryBytes: Int = 0
    ) {
        self.activeChannelsMask = activeChannelsMask
        self.refChannel = refChannel
        self.usedVoiceLock = usedVoiceLock
        self.framesProcessed = framesProcessed
        self.aimUpdates = aimUpdates
        self.channelDead = channelDead
        self.channelClipped = channelClipped
        self.memoryBytes = memoryBytes
    }
}

/// Joins raw multi-channel audio causally while the person speaks, implemented
/// in `LocalASR` (backed by `ore_mics_live_*`) so `DictationCore` and
/// `DictationAudio` never import `ORE`.
public protocol ThreeMicLiveSession: AnyObject, Sendable {
    var sampleRate: Int { get }
    var channels: Int { get }
    /// Algorithmic analysis-synthesis delay at 16 kHz (1536 samples = 96 ms).
    var latencySamples16k: Int { get }

    /// Processes `frames` interleaved raw multi-channel samples (`frames * channels`
    /// floats) and returns newly emitted 16 kHz mono joined samples at raw
    /// loudness with leading algorithmic latency stripped, or `nil` on error.
    func processInterleaved(_ samples: UnsafeBufferPointer<Float>, frames: Int) -> [Float]?

    /// Processes planar raw multi-channel samples (`planar[ch][0..<frames]`) and
    /// returns newly emitted 16 kHz mono joined samples at raw loudness with
    /// leading algorithmic latency stripped, or `nil` on error.
    func processPlanar(_ planar: [[Float]]) -> [Float]?

    /// Flushes the buffered overlap-add tail (~96 ms) at key release or fallback,
    /// returning the remaining 16 kHz joined samples at raw loudness, or `nil`
    /// on error.
    func flush() -> [Float]?

    /// The first `samples` of the take joined once more, now as a whole and with all
    /// the marks that came: 16 kHz, at raw loudness and exactly as long as asked. The
    /// running sound is left alone. `nil` for more than has come, or more than
    /// `ThreeMicLookBack.most`, which is all that is kept.
    func joinedAgain(first samples: Int) -> [Float]?

    /// Supplies a Voice Lock owner-presence probability in `[0, 1]` covering
    /// 16 kHz sample range `[startSample16k, endSample16k)`.
    @discardableResult
    func pushMark(startSample16k: Int64, endSample16k: Int64, ownerProbability: Float) -> Bool

    /// Supplies `fddt.count / 4` Voice Lock 80 ms FDDT rows starting at
    /// `firstStep` (1280 samples per step at 16 kHz).
    @discardableResult
    func pushFDDT(firstStep: Int, fddt: [Float]) -> Bool

    /// Returns a lightweight diagnostic and channel-health snapshot.
    func stats() -> ThreeMicLiveStats

    /// Enrolls this take's retained raw multi-channel audio into the stored
    /// numeric 1,025-bin owner direction prior once the take finishes as
    /// verified solo quiet speech on the built-in MacBook array. Strictly zero
    /// audio is saved. Returns `true` if the prior was updated.
    @discardableResult
    func enrollQuietOwnerDirection() -> Bool

    /// Enrolls only when the direction store is still at `expectedGeneration`
    /// (taken at handoff) both when enrollment begins and when it writes.
    @discardableResult
    func enrollQuietOwnerDirection(expectedGeneration: UInt64?) -> Bool
}

/// Joins the raw channels of one take, implemented in `LocalASR` (backed by
/// `ore_mics.h/.c`) so `DictationAudio` never imports `ORE`.
public protocol ThreeMicSession: Sendable {
    /// Whether the join goes by Voice Lock's marks. `true` unless it says otherwise.
    var needsVoiceLockMarks: Bool { get }
    /// Whether a whispered take is joined, too. `false` unless it says otherwise:
    /// then a whisper is read from one microphone.
    var joinsWhispers: Bool { get }
    /// Whether a take too long to be joined at once is joined piece by piece while it
    /// grows (`AimedPieces`). `false` unless it says otherwise: then such a take is
    /// read from one microphone.
    var joinsPieces: Bool { get }
    /// `joinOffline`, with what the session can say of the take besides.
    func joinedWithSigns(planar: [[Float]], fddt: [Float]?) -> (sound: [Float], signs: AimSigns?)?

    /// The joined 16 kHz sound of `planar` (one array a channel), or `nil`.
    ///
    /// `fddt` are Voice Lock's 80 ms rows (`[sim_short, sim_long, rel_energy,
    /// voiced]`) of the first channel; they may end before the sound does.
    /// Without them the nearest voice is taken for the owner.
    func joinOffline(planar: [[Float]], fddt: [Float]?) -> [Float]?

    /// Enrolls `planar` raw multi-channel audio from a verified solo quiet
    /// built-in MacBook take into the stored numeric 1,025-bin owner direction
    /// prior (zero audio saved). Returns `true` if the prior was updated.
    @discardableResult
    func enrollQuietOwnerDirection(planar: [[Float]]) -> Bool

    /// Enrolls only when the direction store is still at `expectedGeneration`
    /// (taken at handoff) both when enrollment begins and when it writes.
    @discardableResult
    func enrollQuietOwnerDirection(planar: [[Float]], expectedGeneration: UInt64?) -> Bool
}

/// One-shot in-memory enroller attached only to an unbroken, unpaused, quiet,
/// non-whispered built-in three-microphone take. Calling `run()` after Voice
/// Lock verifies solo owner speech updates the numeric 1,025-bin direction
/// prior (~51 KB POD, zero audio saved) and releases the in-memory raw audio
/// immediately. Calling `discard()` releases it without enrolling.
public final class ThreeMicQuietDirectionEnroller: @unchecked Sendable {
    private let lock = NSLock()
    private var action: (@Sendable (UInt64?) -> Bool)?

    public init(_ action: @escaping @Sendable () -> Bool) {
        self.action = { _ in action() }
    }

    public init(generationChecked action: @escaping @Sendable (UInt64?) -> Bool) {
        self.action = action
    }

    @discardableResult
    public func run(expectedGeneration: UInt64? = nil) -> Bool {
        let work: (@Sendable (UInt64?) -> Bool)? = lock.withLock {
            defer { action = nil }
            return action
        }
        return work?(expectedGeneration) ?? false
    }

    public func discard() {
        lock.withLock { action = nil }
    }
}

/// What Voice Lock says about a piece of a take.
public struct ThreeMicMarks: Sendable, Equatable {
    /// `[T][4]`, a row for every 80 ms.
    public let rows: [Float]
    /// The person whispers (`WhisperMode`): the take is read from one microphone.
    public let isWhispered: Bool

    public init(rows: [Float], isWhispered: Bool = false) {
        (self.rows, self.isWhispered) = (rows, isWhispered)
    }
}

/// Owned by the app layer and injected into `MicrophoneCapture`. When `nil` or
/// `isEnabled() == false`, capture runs its unmodified single-channel path.
public protocol ThreeMicCaptureProvider: Sendable {
    /// Current state of the hidden `threeMicrophonesEnabled` switch.
    func isEnabled() -> Bool

    /// Current state of the hidden whisper experiment and its readiness.
    func isWhisperOwnerEnabled() -> Bool

    /// Whether the next take is worth them (`WhisperHabit`). `true` unless it says otherwise.
    func wantsThreeMicrophones() -> Bool

    /// Whether they are worth asking for as soon as the words are there. macOS needs most of a
    /// second for it, and whoever goes on speaking in it loses their first word.
    func wantsThemAtOnce() -> Bool

    /// A take of the MacBook's own microphone is over: its 16 kHz sound, and what the network
    /// said of it if it aimed it. Slow without `signs`: not on the way to the words.
    func heard(_ samples: [Float], signs: [AimSigns])

    /// Registers a hook that immediately frees the active take's raw 48 kHz
    /// three-microphone buffer on "Delete all" or "Delete my voice".
    func registerRawAudioDiscard(
        for session: DictationSessionID,
        _ discard: @escaping @Sendable () -> Void
    )

    /// Unregisters `session`'s raw-audio discard hook once the take leaves capture.
    func unregisterRawAudioDiscard(for session: DictationSessionID)

    /// Whether enabled three-mic capture uses live-aim streaming (default) or
    /// exact offline joining at key release (comparison switch).
    func joinMode() -> ThreeMicJoinMode

    func openSession(sampleRate: Int, channels: Int) -> (any ThreeMicSession)?

    /// Opens a causal live-aim streaming session for `sampleRate` (16000 or
    /// 48000 Hz) and `channels` (2..4).
    func openLiveSession(sampleRate: Int, channels: Int) -> (any ThreeMicLiveSession)?

    /// What Voice Lock says about 16 kHz sound, or `nil` when it is off or
    /// has no sample.
    func voiceLockMarks(samples16k: [Float], deviceUID: String?) async -> ThreeMicMarks?

    /// Registers the active live take's Voice Lock mark consumer scoped to
    /// `session`, so marks already computed during the take (for example by the
    /// voice cleaner) aim only that take's live joiner.
    func registerLiveMarkConsumer(
        for session: DictationSessionID,
        _ consumer: @escaping @Sendable (_ firstStep: Int, _ fddt: [Float]) -> Void
    )

    /// Unregisters `session`'s live mark consumer if and only if `session` is
    /// still active. Late teardown of an older take never unregisters a newer one.
    func unregisterLiveMarkConsumer(for session: DictationSessionID)
}

public extension ThreeMicLiveSession {
    func joinedAgain(first _: Int) -> [Float]? { nil }
    @discardableResult
    func enrollQuietOwnerDirection() -> Bool { false }
    @discardableResult
    func enrollQuietOwnerDirection(expectedGeneration _: UInt64?) -> Bool {
        enrollQuietOwnerDirection()
    }
}

public extension ThreeMicSession {
    var needsVoiceLockMarks: Bool { true }
    var joinsWhispers: Bool { false }
    var joinsPieces: Bool { false }
    func joinedWithSigns(planar: [[Float]], fddt: [Float]?) -> (sound: [Float], signs: AimSigns?)? {
        joinOffline(planar: planar, fddt: fddt).map { ($0, nil) }
    }
    @discardableResult
    func enrollQuietOwnerDirection(planar _: [[Float]]) -> Bool { false }
    @discardableResult
    func enrollQuietOwnerDirection(planar: [[Float]], expectedGeneration _: UInt64?) -> Bool {
        enrollQuietOwnerDirection(planar: planar)
    }
}

public extension ThreeMicCaptureProvider {
    func wantsThreeMicrophones() -> Bool { true }
    func wantsThemAtOnce() -> Bool { wantsThreeMicrophones() }
    func heard(_: [Float], signs _: [AimSigns]) {}

    func isWhisperOwnerEnabled() -> Bool { false }
    func registerRawAudioDiscard(
        for _: DictationSessionID,
        _: @escaping @Sendable () -> Void
    ) {}
    func unregisterRawAudioDiscard(for _: DictationSessionID) {}
    func joinMode() -> ThreeMicJoinMode { .live }
    func openLiveSession(sampleRate _: Int, channels _: Int) -> (any ThreeMicLiveSession)? { nil }
    func registerLiveMarkConsumer(
        for _: DictationSessionID,
        _: @escaping @Sendable (_ firstStep: Int, _ fddt: [Float]) -> Void
    ) {}
    func unregisterLiveMarkConsumer(for _: DictationSessionID) {}
}
