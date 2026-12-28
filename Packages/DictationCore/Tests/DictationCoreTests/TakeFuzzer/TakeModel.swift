import Foundation
@testable import DictationCore

/// How realistic a generated take is, used to rank findings into often / seldom / only in contrived takes.
public enum RealismTier: String, Sendable, Equatable, CaseIterable, Comparable {
    case ordinary
    case noisy
    case edge
    case contrived

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rank < rhs.rank
    }

    private var rank: Int {
        switch self {
        case .ordinary: 0
        case .noisy: 1
        case .edge: 2
        case .contrived: 3
        }
    }
}

public enum Speaker: String, Sendable, Equatable {
    case owner
    case stranger
    case both
}

public enum TakeLanguageKind: String, Sendable, Equatable, CaseIterable {
    case english
    case russian
    case mixed
    case silence
    case strangerOnly
}

public enum AcousticProfile: String, Sendable, Equatable, CaseIterable {
    case ownerQuiet
    case ownerNoisy
    case ownerAndStrangerSeparate
    case ownerAndStrangerOverlap
    case strangerOnly
    case ownerWhispered
    case strangerWhispered
    case silence
}

public enum WordKind: String, Sendable, Equatable {
    case ordinary
    case negation
    case logicWord     // "or", "only", "или", "только"
    case code          // 4-8 digit codes, hyphenated or plain
    case phone         // phone numbers, with or without leading "+"
    case year          // 4-digit years like 2024, 2025
    case time          // 14:30, 9:15
    case price         // $45, 350, 19.99
    case shortNumber   // 2, 3, 12, 25, 99, один, два
    case name          // made-up proper / taught names
    case shortAnswer   // yes, no, okay, да, нет, готово
    case hesitation    // um, uh, эм
}

public enum VoiceLockMode: String, Sendable, Equatable {
    case nativeConditioned
    case postHocWordFilter
    case wholeTakeGate
    case unlocked
}

public struct TruthWord: Sendable, Equatable {
    public var id: Int
    public var text: String
    public var speaker: Speaker
    public var isRussian: Bool
    public var kind: WordKind
    public var start: Double
    public var end: Double
    public var refusedByLock: Bool

    public init(
        id: Int,
        text: String,
        speaker: Speaker,
        isRussian: Bool,
        kind: WordKind,
        start: Double,
        end: Double,
        refusedByLock: Bool = false
    ) {
        self.id = id
        self.text = text
        self.speaker = speaker
        self.isRussian = isRussian
        self.kind = kind
        self.start = start
        self.end = end
        self.refusedByLock = refusedByLock
    }
}

public struct SegmentSpec: Sendable, Equatable {
    public var sampleRange: Range<Int>
    public var tagValue: Float
    public var isOverlapped: Bool
    public var overlapSamples: Int
    public var endedUnbroken: Bool
    public var isRefusedByLock: Bool

    public init(
        sampleRange: Range<Int>,
        tagValue: Float,
        isOverlapped: Bool = false,
        overlapSamples: Int = 0,
        endedUnbroken: Bool = false,
        isRefusedByLock: Bool = false
    ) {
        self.sampleRange = sampleRange
        self.tagValue = tagValue
        self.isOverlapped = isOverlapped
        self.overlapSamples = overlapSamples
        self.endedUnbroken = endedUnbroken
        self.isRefusedByLock = isRefusedByLock
    }
}

public struct TakeTruth: Sendable, Equatable {
    public var language: TakeLanguageKind
    public var acoustic: AcousticProfile
    public var lockMode: VoiceLockMode
    public var realism: RealismTier
    public var durationSeconds: Double
    public var words: [TruthWord]
    public var segments: [SegmentSpec]
    /// Sample ranges explicitly refused by Voice Lock (for Law 1).
    public var refusedSampleRanges: [Range<Int>]
    /// Optional quiet-audio pause range (samples set to 0.0) to trigger PauseListener ("listening again").
    public var quietPauseRange: Range<Int>? = nil
    public var isLongTake: Bool
    public var isStreamed: Bool

    public var totalSamples: Int {
        max(1, Int((durationSeconds * 16_000).rounded()))
    }

    public var ownerWords: [TruthWord] {
        words.filter { $0.speaker != .stranger && !$0.refusedByLock }
    }

    public var refusedStrangerWords: [TruthWord] {
        words.filter { $0.speaker == .stranger && $0.refusedByLock }
    }
}

// MARK: - Scripted Reader Replies

public struct ScriptWord: Sendable, Equatable {
    public var text: String
    public var start: Double
    public var end: Double
    public var confidence: Double?

    public init(_ text: String, _ start: Double, _ end: Double, confidence: Double? = 0.95) {
        self.text = text
        self.start = start
        self.end = end
        self.confidence = confidence
    }

    public var asrWord: ASRResult.Word {
        ASRResult.Word(text: text, start: start, end: end, confidence: confidence)
    }
}

public enum TimingCoverage: String, Sendable, Equatable {
    case full
    case partialPrefix  // text has all words, words array only has a subset
    case empty          // text is non-empty, words array is empty
}

public struct ASRReplyScript: Sendable, Equatable {
    public var text: String
    public var words: [ScriptWord]
    public var usedSpeakerConditioning: Bool
    public var timingCoverage: TimingCoverage
    public var engineRun: UInt64?

    public init(
        text: String,
        words: [ScriptWord],
        usedSpeakerConditioning: Bool,
        timingCoverage: TimingCoverage = .full,
        engineRun: UInt64? = 1
    ) {
        self.text = text
        self.words = words
        self.usedSpeakerConditioning = usedSpeakerConditioning
        self.timingCoverage = timingCoverage
        self.engineRun = engineRun
    }

    public func makeResult(duration: Double) -> ASRResult {
        let emittedWords: [ASRResult.Word]
        switch timingCoverage {
        case .full:
            emittedWords = words.map(\.asrWord)
        case .partialPrefix:
            emittedWords = words.map(\.asrWord)
        case .empty:
            emittedWords = []
        }
        return ASRResult(
            text: text,
            words: emittedWords,
            audioDuration: duration,
            processingDuration: 0.001,
            usedSpeakerConditioning: usedSpeakerConditioning,
            engineRun: engineRun
        )
    }
}

public enum VoiceLockFilterScript: Sendable, Equatable {
    case none
    case passThrough
    case suppressAll
    case keepIndices([Int])
    /// Used in streamed refusal takes: returns suppressAll when `filterVoiceLockWords` is called
    /// for a collapsed/refused segment.
    case suppressRefusedSegment
}

public enum VoiceLockGateScript: Sendable, Equatable {
    case none
    case keep
    case suppressStranger
}

public struct EnglishWriterScript: Sendable, Equatable {
    public var isTaught: Bool
    /// Lock rows used when `isTaught == true`.
    public var lockRows: [Float]
    /// Replies mapped by piece index (0 for whole take or first piece, 1 for second piece, ...).
    /// `nil` element means the reader returned `nil` for that piece.
    public var pieceReplies: [String?]
    /// Optional taught (person != nil) reply when `isTaught == true`.
    public var taughtReply: String?
    /// If true, patience is `.zero` so the writer times out immediately (simulates late without sleeping).
    public var isLate: Bool
    public var door: LeadingEnglishSource.Door

    public init(
        isTaught: Bool = false,
        lockRows: [Float] = [],
        pieceReplies: [String?],
        taughtReply: String? = nil,
        isLate: Bool = false,
        door: LeadingEnglishSource.Door = .early
    ) {
        self.isTaught = isTaught
        self.lockRows = lockRows
        self.pieceReplies = pieceReplies
        self.taughtReply = taughtReply
        self.isLate = isLate
        self.door = door
    }
}

public struct RussianLeadingScript: Sendable, Equatable {
    public var lockRows: [Float]
    /// Words heard by the Russian taught ear across the take (filtered by requested piece sample range).
    public var words: [ScriptWord]
    /// If true, `read` returns `nil` (failed/silent).
    public var returnsNil: Bool
    /// If true, `voice` returns `nil`.
    public var voiceReturnsNil: Bool
    /// If true, `patience` is `.zero`.
    public var isLate: Bool

    public init(
        lockRows: [Float],
        words: [ScriptWord],
        returnsNil: Bool = false,
        voiceReturnsNil: Bool = false,
        isLate: Bool = false
    ) {
        self.lockRows = lockRows
        self.words = words
        self.returnsNil = returnsNil
        self.voiceReturnsNil = voiceReturnsNil
        self.isLate = isLate
    }
}

public struct PlainReaderScript: Sendable, Equatable {
    /// Text returned for the whole take.
    public var text: String?
    /// When `hasPrefixOverride` is true, `prefixText` (including `nil`) is returned for shorter prefix slices.
    public var hasPrefixOverride: Bool
    public var prefixText: String?
    public var isLate: Bool

    public init(text: String?, hasPrefixOverride: Bool = false, prefixText: String? = nil, isLate: Bool = false) {
        self.text = text
        self.hasPrefixOverride = hasPrefixOverride
        self.prefixText = prefixText
        self.isLate = isLate
    }
}

public struct CleanerScript: Sendable, Equatable {
    public var finishResult: ASRReplyScript?
    public var plainLikeness: Float
    public var cleanedLikeness: Float
    public var voicedSteps: Int
    public var otherVoiceSteps: Int
    public var readsWordlessTakes: Bool
    public var isOwnerValid: Bool
    public var hearsOthers: Bool
    public var halfCleanedLikeness: Float?
    public var halfCleanedLockRows: [Float]
    public var mixVoiceLockRows: [Float]
    public var otherVoiceLikeness: Float?
    /// Optional lips reading returned when `RecognitionHints.current != nil`.
    public var lipsResult: ASRReplyScript?

    public init(
        finishResult: ASRReplyScript? = nil,
        plainLikeness: Float = 0.35,
        cleanedLikeness: Float = 0.50,
        voicedSteps: Int = 200,
        otherVoiceSteps: Int = 90,
        readsWordlessTakes: Bool = false,
        isOwnerValid: Bool = true,
        hearsOthers: Bool = false,
        halfCleanedLikeness: Float? = nil,
        halfCleanedLockRows: [Float] = [],
        mixVoiceLockRows: [Float] = [],
        otherVoiceLikeness: Float? = nil,
        lipsResult: ASRReplyScript? = nil
    ) {
        self.finishResult = finishResult
        self.plainLikeness = plainLikeness
        self.cleanedLikeness = cleanedLikeness
        self.voicedSteps = voicedSteps
        self.otherVoiceSteps = otherVoiceSteps
        self.readsWordlessTakes = readsWordlessTakes
        self.isOwnerValid = isOwnerValid
        self.hearsOthers = hearsOthers
        self.halfCleanedLikeness = halfCleanedLikeness
        self.halfCleanedLockRows = halfCleanedLockRows
        self.mixVoiceLockRows = mixVoiceLockRows
        self.otherVoiceLikeness = otherVoiceLikeness
        self.lipsResult = lipsResult
    }
}

public struct WhisperScript: Sendable, Equatable {
    public var steps: [WhisperMode.Step]
    public var spokenWholeSimilarity: Float?
    public var ordinaryRetry: ASRReplyScript?
    /// Whether whisperVoice is installed directly on controller (even without secondEar).
    public var onControllerDirectly: Bool

    public init(
        steps: [WhisperMode.Step],
        spokenWholeSimilarity: Float? = nil,
        ordinaryRetry: ASRReplyScript? = nil,
        onControllerDirectly: Bool = false
    ) {
        self.steps = steps
        self.spokenWholeSimilarity = spokenWholeSimilarity
        self.ordinaryRetry = ordinaryRetry
        self.onControllerDirectly = onControllerDirectly
    }
}

public struct CameraScript: Sendable, Equatable {
    public var guardScore: Float
    public var faces: Int
    public var eyesText: String?
    public var hisText: String?
    public var everybodyText: String?
    public var lipsText: String?
    public var mouthMatch: Double?
    public var lockRows: [Float]

    public init(
        guardScore: Float = 2.0,
        faces: Int = 25,
        eyesText: String? = nil,
        hisText: String? = nil,
        everybodyText: String? = nil,
        lipsText: String? = nil,
        mouthMatch: Double? = nil,
        lockRows: [Float] = []
    ) {
        self.guardScore = guardScore
        self.faces = faces
        self.eyesText = eyesText
        self.hisText = hisText
        self.everybodyText = everybodyText
        self.lipsText = lipsText
        self.mouthMatch = mouthMatch
        self.lockRows = lockRows
    }
}

public struct ReaderScript: Sendable, Equatable {
    /// Whole-take Voice 5.1 reply (when not streamed, or as fallback).
    public var voice51Whole: ASRReplyScript
    /// Per-segment Voice 5.1 replies when streamed (matched by segment index, plus final tail reply).
    public var voice51Segments: [ASRReplyScript]
    /// Tail reply when streamed (re-decoded tail or combined last+tail).
    public var voice51Tail: ASRReplyScript?
    /// Optional preliminary FirstListen reply before final Voice 5.1 reply.
    public var preliminaryFirstListen: ASRReplyScript?
    /// Optional pause re-listen reply if PauseListener calls transcribeSamples.
    public var pauseRelisten: ASRReplyScript?
    public var voiceLockFilter: VoiceLockFilterScript
    public var voiceLockGate: VoiceLockGateScript
    public var englishWriter: EnglishWriterScript?
    public var englishPlain: PlainReaderScript?
    public var russianLeading: RussianLeadingScript?
    public var russianPlain: PlainReaderScript?
    public var cleaner: CleanerScript?
    public var whisper: WhisperScript?
    public var camera: CameraScript?
    public var taughtDictionary: [DictionaryReplacement]
    public var pipelineMode: PromptMode
    public var allowPressReturn: Bool
    public var otherVoiceWaits: Bool
    public var streamsUnbroken: Bool
    public var isEnglishPredicate: Bool
    /// Audio amplitude for silence vs speech (0.0 for silence, 0.25 for speech).
    public var audioAmplitude: Float
    /// Global SecondEar limit in ms (nil = generous 5000 ms; 0 = immediate timeout).
    public var secondEarLimitMs: Int?
}

public struct TakeSpec: Sendable, Equatable {
    public var seed: UInt64
    public var truth: TakeTruth
    public var script: ReaderScript
    public var allReadersRight: Bool
    public var allHelpersSilent: Bool

    public init(
        seed: UInt64,
        truth: TakeTruth,
        script: ReaderScript,
        allReadersRight: Bool,
        allHelpersSilent: Bool
    ) {
        self.seed = seed
        self.truth = truth
        self.script = script
        self.allReadersRight = allReadersRight
        self.allHelpersSilent = allHelpersSilent
    }
}

// MARK: - Execution Result & Trace

public struct FinishedTakeSnapshot: Sendable, Equatable {
    public let text: String
    public let leftOutByLock: Bool
    public let lockCouldNotCheck: Bool
    public let isOtherVoice: Bool
    public let words: [WordTimestamp]
}

public struct TakeTrace: Sendable, Equatable {
    public var voice51Calls: Int = 0
    public var englishWriterCalls: Int = 0
    public var englishWriterReplies: [String?] = []
    public var englishPlainCalls: Int = 0
    public var russianLeadingCalls: Int = 0
    public var russianPlainCalls: Int = 0
    public var cleanerFinishCalls: Int = 0
    public var cleanerUsed: Bool = false
    public var whisperVoiceCalls: Int = 0
    public var ordinaryRetryCalls: Int = 0
    public var voiceLockFilterCalls: Int = 0
    public var voiceLockFilterRefusedText: String?
    public var cameraEyesCalls: Int = 0
    public var pauseRelistenCalls: Int = 0
}

public struct TakeExecutionResult: Sendable, Equatable {
    public let insertedTexts: [String]
    public let finishedTakes: [FinishedTakeSnapshot]
    public let lastTakeWords: [WordTimestamp]
    public let notices: [String]
    public let reports: [SecondEarReport]
    public let trace: TakeTrace
    public let timedOut: Bool
    public let elapsedMs: Double

    public var pastedText: String { insertedTexts.joined() }
    public var historyText: String { finishedTakes.map(\.text).joined() }
    public var heldByOtherVoice: Bool { finishedTakes.contains(where: \.isOtherVoice) }
    public var emptiedByCleanup: Bool {
        notices.contains { $0.contains("Nothing left to insert after cleanup") }
    }
}
