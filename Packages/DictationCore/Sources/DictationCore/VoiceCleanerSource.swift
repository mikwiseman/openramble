import Foundation

/// Who a dictation asks to clean other voices out of the sound when Voice Lock
/// is on and the hidden cleaner setting is enabled.
///
/// Whatever goes wrong — missing file, broken file, timeout, or deletion of the
/// owner voice — the plain reading stands untouched.
public struct VoiceCleanerSource: Sendable {
    /// Maximum wait after key-up for cleaning, marks/likeness, and re-reading.
    /// Exceeding this falls back immediately to the plain text.
    public static let postKeyUpLimit: Duration = .milliseconds(1500)
    /// What of it is kept for the usual text steps, the paste, and a timer that
    /// comes late: a Mac may let one wait a tenth longer.
    static let timeToInsert: Duration = .milliseconds(200)

    private let startForSession: @Sendable (DictationSessionID) -> (any VoiceCleanerTakeRunning)?

    /// Starts tracking one take while the person speaks. Returns `nil` when
    /// cleaning is not active for this take.
    public var startTake: @Sendable () -> (any VoiceCleanerTakeRunning)? {
        { [startForSession] in startForSession(DictationSessionID()) }
    }

    public init(startTake: @escaping @Sendable () -> (any VoiceCleanerTakeRunning)?) {
        self.startForSession = { _ in startTake() }
    }

    public init(
        startTakeForSession: @escaping @Sendable (DictationSessionID) -> (any VoiceCleanerTakeRunning)?
    ) {
        self.startForSession = startTakeForSession
    }

    /// Starts tracking one take bound to its `DictationSessionID` so live marks
    /// computed for this take can never steer a newer take.
    public func startTake(session: DictationSessionID) -> (any VoiceCleanerTakeRunning)? {
        startForSession(session)
    }
}

/// Replacement reading produced by the voice cleaner, along with the levelled
/// cleaned samples (kept in memory only, passed to `SecondEar` when used, and
/// discarded right after).
public struct CleanedTakeReading: Sendable, Equatable {
    public let result: ASRResult
    public let cleanedSamples: [Float]
    /// Where the camera helped to read it.
    public let lips: Lips?

    public struct Lips: Sendable, Equatable {
        /// `EyesDoor.score` of the recorded take. Where that door is shut, the
        /// other one was open: somebody else speaks as well.
        public let door: Float?

        public init(door: Float?) { self.door = door }
    }

    public init(result: ASRResult, cleanedSamples: [Float], lips: Lips? = nil) {
        self.result = result
        self.cleanedSamples = cleanedSamples
        self.lips = lips
    }

    /// Keep symbols and dictionary entries written as punctuation, but reject
    /// bare recognizer punctuation ("...") and standalone hesitations.
    static func hasContent(in run: TextPipeline.Run, from recognized: String) -> Bool {
        let text = run.output.text
        if text.contains(where: \.isSymbol) { return true }
        // Removing a sign must not turn a single answer ("Uh-uh") into two fillers.
        let words = text.filter { $0.isLetter || $0.isNumber || $0.isWhitespace }
        if words.contains(where: { !$0.isWhitespace }) { return !CleanVerbatim.isOnlyHesitation(words) }
        return text.contains(where: \.isPunctuation) && recognized.contains { $0.isLetter || $0.isNumber }
            && !run.provenance.afterDictionary.contains { $0.isLetter || $0.isNumber }
    }
}

/// One running take's live cleaner handle, owned by `DictationController`.
public protocol VoiceCleanerTakeRunning: AnyObject, Sendable {
    /// Called in order from the capture lane as 16 kHz mono frames arrive.
    /// Must return immediately without blocking the audio thread.
    func hear(_ samples: [Float])

    /// Evaluates the finished take after plain recognition produced non-empty
    /// text. Returns a replacement reading only when `VoiceCleaning` accepts
    /// it, or `nil` to keep the plain reading. Stops promptly when cancelled.
    ///
    /// With `RecognitionHints` the lips read the take instead, also where the
    /// plain reading is empty: if it is one for them (`EyesDoor`), whatever they
    /// read is the answer, and it may be nothing at all. Without them an empty
    /// one is only read again where `readsWordlessTakes` says so.
    func finish(
        plainSamples: [Float],
        plainResult: ASRResult
    ) async -> CleanedTakeReading?

    /// The whole take half cleaned, half as recorded (`HalfCleaned`), at the
    /// usual loudness: what the second recognizer writes an English take from.
    /// Nothing where nobody else speaks in it or the cleaning failed.
    func mix(_ samples: [Float]) async -> [Float]?

    /// An existing unlevelled HalfCleaned mix, only for an exact match of this
    /// take's recording with what the cleaner actually heard. Never starts work.
    func exactWhisperMix(_ samples: [Float]) async -> [Float]?

    /// Voice Lock on the exact matching half-cleaned, unlevelled take.
    /// Do not start cleaning or accept a borrowed prefix.
    func spokenMix(_ samples: [Float], used: [Float]) async -> LeadingEarSource.Voice?

    /// Whether somebody else speaks in the take, too (`VoiceCleaning`). That is
    /// known before the recognizer has its first words.
    func hearsOthers(_ samples: [Float]) async -> Bool

    /// A stretch of it while the person still speaks, or nothing where the
    /// cleaner isn't there yet: it works in pieces and looks ahead, so the last
    /// one to three seconds are missing. Waits for no more speech.
    func mixSoFar(_ stretch: Range<Int>) async -> [Float]?

    /// The take half cleaned, with the Lock's numbers for that sound, and how much
    /// of the person the cleaner has found. Nothing where nobody else speaks. Voice
    /// 5.1 reads nothing here. A Russian take asks for it where the first recognizer
    /// hears nobody, and where somebody else is heard over the person.
    func halfCleaned(_ samples: [Float]) async -> HalfCleanedTake?

    /// What Voice Lock found in the half-cleaned mix (`HalfCleaned`), when
    /// other voices were heard in the take. Nothing where nobody else spoke,
    /// the take was whispered, or the cleaner isn't there.
    func mixVoice(of samples: [Float]) async -> LeadingEarSource.Voice?

    /// What Voice Lock found in the recorded take (`[T * 4]` FDDT rows), when known.
    func recordedVoice(of samples: [Float]) async -> LeadingEarSource.Voice?

    /// Reads one stretch `range` (in 16 kHz samples of `samples`) of the
    /// half-cleaned sound with Voice 5.1 and Voice Lock (`LostWords`).
    /// Returned word timestamps are relative to `range.lowerBound`.
    func readCleanedStretch(_ range: Range<Int>, of samples: [Float]) async -> ASRResult?

    /// How like the person the whole take is, as recorded or cleaned, whichever is
    /// more (`OtherVoice`). Nothing where that isn't known for certain: somebody
    /// whispers, or another voice is heard and the cleaning failed. Another look at
    /// a sound only where the recorded one falls short. Holds after `cancel` too,
    /// for a sound cleaned by then.
    func likeness(of samples: [Float]) async -> Float?

    /// Whether a take in which Voice 5.1 with the Lock heard no word is read once
    /// more, half cleaned and with the Lock again: the person may only have been
    /// too quiet beside somebody else. Not in use before other people's takes have
    /// decided.
    var readsWordlessTakes: Bool { get }

    /// The preference and the taught voice can change while processing text.
    var isOwnerValid: Bool { get }

    /// True once this take has invoked the speech recognizer on cleaned audio,
    /// invalidating any cached plain-take acoustic session for `scoreSpan`.
    var touchedRecognizer: Bool { get }

    /// True ONLY once the whole-take voice look has already settled and proved
    /// both doors shut (no cleaning will happen, even with camera hints).
    var isKnownNotToClean: Bool { get }

    /// Stops live mark checks once the key goes up so background speaker checks
    /// cannot contend with plain recognition on the speaker engine.
    func stopLiveChecks()

    /// The key is up and these are all the samples of the take. What is left to
    /// clean is cleaned beside the plain recognition instead of after it.
    /// `isReadWhole` where the recognizer still has all of it to read, so that
    /// one look at the voices serves both.
    func takeIsOver(_ samples: [Float], isReadWhole: Bool)

    /// Cancels any live work and discards state without blocking.
    func cancel()
}

public extension VoiceCleanerTakeRunning {
    var readsWordlessTakes: Bool { false }
    var isOwnerValid: Bool { true }
    var touchedRecognizer: Bool { true }
    var isKnownNotToClean: Bool { false }
    func stopLiveChecks() {}
    func takeIsOver(_: [Float], isReadWhole _: Bool) { stopLiveChecks() }
    func mix(_: [Float]) async -> [Float]? { nil }
    func exactWhisperMix(_: [Float]) async -> [Float]? { nil }
    func spokenMix(_: [Float], used _: [Float]) async -> LeadingEarSource.Voice? { nil }
    func hearsOthers(_: [Float]) async -> Bool { false }
    func likeness(of _: [Float]) async -> Float? { nil }
    func mixSoFar(_: Range<Int>) async -> [Float]? { nil }
    func halfCleaned(_: [Float]) async -> HalfCleanedTake? { nil }
    func mixVoice(of _: [Float]) async -> LeadingEarSource.Voice? { nil }
    func recordedVoice(of _: [Float]) async -> LeadingEarSource.Voice? { nil }
    func readCleanedStretch(_: Range<Int>, of _: [Float]) async -> ASRResult? { nil }
}

/// What voice cleaning did for one take, in numbers only (never text, words, or paths).
public struct VoiceCleanerReport: Sendable, Equatable {
    public let audio: Duration
    public let waited: Duration
    public let usedCleaned: Bool
    public let timedOut: Bool

    public init(audio: Duration, waited: Duration, usedCleaned: Bool, timedOut: Bool) {
        self.audio = audio
        self.waited = waited
        self.usedCleaned = usedCleaned
        self.timedOut = timedOut
    }
}

/// 192-float WeSep ECAPA owner vector stored beside the Voice Lock profile.
/// Excluded from backups; deleted together with the voice print. It is good only
/// for the voice print and the microphone of the lesson it was made from.
public struct VoiceCleanerOwner: Codable, Sendable, Equatable {
    public static let dimension = 192

    public let embedding: [Float]
    public let voicePrint: [Float]
    public let deviceUID: String?
    public let updatedAt: Date

    public init?(embedding: [Float], of profile: VoiceLockProfile, updatedAt: Date = Date()) {
        guard embedding.count == Self.dimension,
              embedding.allSatisfy(\.isFinite) else {
            return nil
        }
        self.embedding = embedding
        voicePrint = profile.embedding
        deviceUID = profile.enrolledDeviceUID
        self.updatedAt = updatedAt
    }

    public func belongs(to profile: VoiceLockProfile) -> Bool {
        voicePrint == profile.embedding && deviceUID == profile.enrolledDeviceUID
    }

    /// A saved owner is useful to the batch check only with the very lesson
    /// it came from. Never pair it with the first ready profile on another mic.
    public func profile(in profiles: [String: VoiceLockProfile]) -> VoiceLockProfile? {
        guard let deviceUID, !deviceUID.isEmpty,
              let profile = profiles[VoiceLockProfileStore.deviceKey(for: deviceUID)],
              profile.isReady, belongs(to: profile) else { return nil }
        return profile
    }

    public var isValid: Bool {
        embedding.count == Self.dimension && embedding.allSatisfy(\.isFinite)
    }
}

/// Strictly on-device persistence for the 192-float voice cleaner owner vector
/// (`voice-cleaner-owner.json`, stored beside `voice-lock-profile.json`).
/// Never read when the hidden setting is off; deleted whenever Voice Lock is reset.
public struct VoiceCleanerOwnerStore: Sendable {
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func load() -> VoiceCleanerOwner? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        LocalFile.hardenPrivateFile(at: fileURL)
        guard let data = FileManager.default.contents(atPath: fileURL.path) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let owner = try? decoder.decode(VoiceCleanerOwner.self, from: data),
              owner.isValid else {
            return nil
        }
        return owner
    }

    public func save(_ owner: VoiceCleanerOwner) throws {
        guard owner.isValid else { throw CocoaError(.fileWriteUnknown) }
        let folder = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try LocalFile.writeOutOfBackup(encoder.encode(owner), to: fileURL)
    }

    public func clear() throws {
        try LocalFile.removeWithLeftovers(at: fileURL)
    }
}
