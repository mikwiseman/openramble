@testable import DictationCore
import Foundation

/// One case: a dictionary, a setting, and something that was said.
///
/// The expected output is not written here. It is whatever the shipping macOS
/// pipeline produces — recording it by hand would only pin down what someone
/// believed it did.
struct Case: Codable {
    let name: String
    var dictionary: [Entry] = []
    var snippets: [Snippet]?
    var allowPressReturnCommand = false
    var phoneticMatching = true
    /// Absent means on, as in the shipping dictation path.
    var spokenCorrections: Bool?
    /// "prose" or "verbatim"; absent means verbatim, the safe default.
    var mode: String?
    /// Optional context-gate settings for Stage 4.6 cases.
    var context: Context?
    /// Optional tone profile ("casual", "prose", "codeTerminal", "literal").
    var toneProfile: String?
    var pause: Pause?
    let input: String

    struct Snippet: Codable {
        let trigger: String
        let expansion: String
    }

    /// Word starts in ms, with quiet from 1 to 3 seconds, shortened on the second listen.
    struct Pause: Codable {
        let starts: [Int]
        let again: String
        let againStarts: [Int]

        func settled(_ input: String) async -> ASRResult {
            func heard(_ text: String, _ starts: [Int]) -> ASRResult {
                let parts = text.split(separator: " ")
                precondition(parts.count == starts.count)
                let words = zip(parts, starts).map { part, ms in
                    let start = Double(ms) / 1000
                    return ASRResult.Word(text: String(part), start: start, end: start + 0.3)
                }
                return ASRResult(text: text, words: words, audioDuration: 0, processingDuration: 0)
            }
            let take = heard(input, starts)
            let second = heard(again, againStarts)
            let listener = PauseListener { _ in second }
            var samples = [Float](repeating: 0.2, count: 5 * 16_000)
            samples[16_000..<48_000] = ArraySlice(repeating: 0, count: 32_000)
            await listener.listen(to: take, samples: samples, baseOffset: 0, isKept: false) { true }
            return listener.settled(take)
        }
    }

    struct Entry: Codable {
        let spoken: String
        let written: String
        var inflects = true
        var allowsPhoneticMatching = true
    }

    struct Context: Codable {
        var fieldTerms: [String]?
        var appCategory: String?
        var recentTerms: [String]?
        var useBuiltInPack: Bool?
        var leavesYoOut: Bool?
        var writesYouLarge: Bool?
        /// Earlier dictations, newest first, for the names found in them.
        var earlierTakes: [String]?
    }
}

struct Fixture: Codable {
    let name: String
    let dictionary: [Case.Entry]
    let snippets: [Case.Snippet]?
    let allowPressReturnCommand: Bool
    let phoneticMatching: Bool
    let spokenCorrections: Bool?
    let mode: String?
    let context: Case.Context?
    let toneProfile: String?
    /// What `OwnNames` found in the earlier dictations.
    let ownNames: [String]?
    let pause: Case.Pause?
    let input: String
    let text: String
    let command: String?
    let afterDictionary: String
    let spans: [Span]

    struct Span: Codable {
        let kind: String
        let start: Int
        let end: Int
        let text: String
    }
}

let arguments = CommandLine.arguments
guard arguments.count == 3 else {
    FileHandle.standardError.write(Data("usage: GenerateFixtures <corpus.json> <out.json>\n".utf8))
    exit(2)
}

let corpusData = try Data(contentsOf: URL(fileURLWithPath: arguments[1]))
let cases = try JSONDecoder().decode([Case].self, from: corpusData)

var fixtures: [Fixture] = []
for testCase in cases {
    let replacements = testCase.dictionary.map { entry in
        DictionaryReplacement(
            spoken: entry.spoken,
            written: entry.written,
            inflects: entry.inflects,
            allowsPhoneticMatching: entry.allowsPhoneticMatching
        )
    }
    let ownNames = testCase.context?.earlierTakes.map(OwnNames.found)
    let dictationContext: DictationContext
    if let ctx = testCase.context {
        dictationContext = DictationContext(
            fieldTerms: ctx.fieldTerms ?? [],
            appCategory: ctx.appCategory.flatMap(ContextAppCategory.init(rawValue:)) ?? .general,
            recentTerms: ctx.recentTerms ?? [],
            useBuiltInPack: ctx.useBuiltInPack ?? false,
            leavesYoOut: ctx.leavesYoOut ?? false,
            writesYouLarge: ctx.writesYouLarge ?? false,
            ownNames: ownNames ?? []
        )
    } else {
        dictationContext = .empty
    }
    let pipeline = TextPipeline(
        replacements: replacements,
        snippets: (testCase.snippets ?? []).map { VoiceSnippet(trigger: $0.trigger, expansion: $0.expansion) },
        allowPressReturnCommand: testCase.allowPressReturnCommand,
        phoneticMatching: testCase.phoneticMatching,
        spokenCorrections: testCase.spokenCorrections ?? true,
        mode: testCase.mode.flatMap(PromptMode.init(rawValue:)) ?? .verbatim,
        context: dictationContext,
        toneProfile: testCase.toneProfile.flatMap(ToneProfile.init(rawValue:))
    )
    let run: TextPipeline.Run
    if let settled = await testCase.pause?.settled(testCase.input) {
        let timed = settled.words.map {
            TimedWordSpan(text: $0.text, startMs: Int64(($0.start * 1000).rounded()), endMs: Int64(($0.end * 1000).rounded()))
        }
        run = pipeline.run(settled.text, timedWords: timed, scoreSpan: nil)
    } else {
        run = pipeline.run(testCase.input)
    }
    fixtures.append(Fixture(
        name: testCase.name,
        dictionary: testCase.dictionary,
        snippets: testCase.snippets,
        allowPressReturnCommand: testCase.allowPressReturnCommand,
        phoneticMatching: testCase.phoneticMatching,
        spokenCorrections: testCase.spokenCorrections,
        mode: testCase.mode,
        context: testCase.context,
        toneProfile: testCase.toneProfile,
        ownNames: ownNames,
        pause: testCase.pause,
        input: testCase.input,
        text: run.output.text,
        command: run.output.command?.rawValue,
        afterDictionary: run.provenance.afterDictionary,
        spans: run.provenance.spans.map {
            Fixture.Span(kind: $0.kind.rawValue, start: $0.range.lowerBound, end: $0.range.upperBound, text: $0.text)
        }
    ))
}

/// The starter dictionary, recorded rather than hand-copied.
///
/// Its entries carry flags that were measured, not guessed — which terms must
/// stay out of the acoustic prompt, which must never be phonetic candidates —
/// and a second hand-maintained copy would drift from those measurements
/// silently. Generating it keeps one source of truth.
struct StarterEntry: Codable {
    let spoken: String
    let written: String
    let inflects: Bool
    let noAcousticBoost: Bool
    let allowsPhoneticMatching: Bool
}

let starter = StarterDictionary.developer.map {
    StarterEntry(
        spoken: $0.spoken,
        written: $0.written,
        inflects: $0.inflects,
        noAcousticBoost: $0.noAcousticBoost,
        allowsPhoneticMatching: $0.allowsPhoneticMatching
    )
}

let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
try encoder.encode(fixtures).write(to: URL(fileURLWithPath: arguments[2]))
FileHandle.standardError.write(Data("wrote \(fixtures.count) fixtures\n".utf8))

let starterURL = URL(fileURLWithPath: arguments[2])
    .deletingLastPathComponent()
    .appendingPathComponent("starter-dictionary.json")
try encoder.encode(starter).write(to: starterURL)
FileHandle.standardError.write(Data("wrote \(starter.count) starter entries\n".utf8))

/// One Voice Lock conformance case: inputs only. Expected verdicts are recorded
/// from `DictationCore`'s shipping `VoiceLockGate.viterbiFilterWords`.
struct VoiceLockCase: Codable {
    let name: String
    let enabled: Bool
    let profileReady: Bool
    let enrolledSeconds: Double
    let enrolledDeviceUID: String?
    let activeDeviceUID: String?
    let stats: Stats
    let words: [[Double]]
    let wholeSimilarity: Double?
    let stepSimilarities: [Double]?

    struct Stats: Codable {
        let rmsDBFS: Double
        let voicingRatio: Double
        let spectralFlatness: Double
        let voicedSeconds: Double
    }
}

func jsonString(_ value: String) -> String {
    var out = "\""
    for scalar in value.unicodeScalars {
        switch scalar {
        case "\"": out += "\\\""
        case "\\": out += "\\\\"
        case "\n": out += "\\n"
        case "\r": out += "\\r"
        case "\t": out += "\\t"
        default: out.unicodeScalars.append(scalar)
        }
    }
    out += "\""
    return out
}

func jsonOptString(_ value: String?) -> String {
    value.map(jsonString) ?? "null"
}

func jsonNumber(_ value: Double) -> String {
    let normalized = value == 0 ? 0.0 : value
    var s = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), normalized)
    while s.last == "0" { s.removeLast() }
    if s.last == "." { s.append("0") }
    return s
}

func jsonOptNumber(_ value: Double?) -> String {
    value.map(jsonNumber) ?? "null"
}

func jsonNumberArray(_ values: [Double]?) -> String {
    guard let values else { return "null" }
    return "[" + values.map(jsonNumber).joined(separator: ",") + "]"
}

func jsonWords(_ words: [[Double]]) -> String {
    "[" + words.map { "[" + $0.map(jsonNumber).joined(separator: ",") + "]" }.joined(separator: ",") + "]"
}

func jsonOptIntArray(_ values: [Int]?) -> String {
    guard let values else { return "null" }
    return "[" + values.map(String.init).joined(separator: ",") + "]"
}

let voiceLockCorpusURL = URL(fileURLWithPath: arguments[1])
    .deletingLastPathComponent()
    .appendingPathComponent("corpus-voice-lock.json")
let voiceLockFixtureURL = URL(fileURLWithPath: arguments[2])
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appendingPathComponent("voice-lock.jsonl")

if FileManager.default.fileExists(atPath: voiceLockCorpusURL.path) {
    let vlData = try Data(contentsOf: voiceLockCorpusURL)
    let vlCases = try JSONDecoder().decode([VoiceLockCase].self, from: vlData)
    let gate = VoiceLockGate()
    let config = VoiceLockWordFilterConfig()
    var unitEmbedding = [Float](repeating: 0, count: VoiceLockGate.embeddingDimension)
    unitEmbedding[0] = 1

    let lines: [String] = vlCases.map { tc in
        let stats = VoiceLockAudioStats(
            rmsDBFS: tc.stats.rmsDBFS,
            voicingRatio: tc.stats.voicingRatio,
            spectralFlatness: tc.stats.spectralFlatness,
            voicedSeconds: tc.stats.voicedSeconds
        )
        let profile: VoiceLockProfile? = tc.profileReady
            ? VoiceLockProfile(
                embedding: unitEmbedding,
                enrolledSeconds: tc.enrolledSeconds,
                sampleCount: 3,
                enrolledDeviceUID: tc.enrolledDeviceUID,
                updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
            )
            : nil
        let words = tc.words.map { VoiceLockTimedWord(startSeconds: $0[0], endSeconds: $0[1]) }
        let result = gate.viterbiFilterWords(
            enabled: tc.enabled,
            stats: stats,
            activeDeviceUID: tc.activeDeviceUID,
            profile: profile,
            words: words,
            wholeSimilarity: tc.wholeSimilarity.map(Float.init),
            stepSimilarities: tc.stepSimilarities?.map(Float.init),
            config: config
        )

        let expectedKind: String
        let expectedReason: String?
        let expectedKept: [Int]?
        switch result {
        case .passThrough(let reason):
            expectedKind = "passThrough"
            expectedReason = reason.rawValue
            expectedKept = nil
        case .suppressAll:
            expectedKind = "suppressAll"
            expectedReason = nil
            expectedKept = nil
        case .keepSubset(let keptIndices):
            expectedKind = "keepSubset"
            expectedReason = nil
            expectedKept = keptIndices
        case .unavailable:
            // The app says so when the model is not there. The gate never does.
            expectedKind = "unavailable"
            expectedReason = nil
            expectedKept = nil
        }

        return "{\"name\":\(jsonString(tc.name))," +
            "\"enabled\":\(tc.enabled ? "true" : "false")," +
            "\"profileReady\":\(tc.profileReady ? "true" : "false")," +
            "\"enrolledSeconds\":\(jsonNumber(tc.enrolledSeconds))," +
            "\"enrolledDeviceUID\":\(jsonOptString(tc.enrolledDeviceUID))," +
            "\"activeDeviceUID\":\(jsonOptString(tc.activeDeviceUID))," +
            "\"stats\":{\"rmsDBFS\":\(jsonNumber(tc.stats.rmsDBFS))," +
            "\"voicingRatio\":\(jsonNumber(tc.stats.voicingRatio))," +
            "\"spectralFlatness\":\(jsonNumber(tc.stats.spectralFlatness))," +
            "\"voicedSeconds\":\(jsonNumber(tc.stats.voicedSeconds))}," +
            "\"words\":\(jsonWords(tc.words))," +
            "\"wholeSimilarity\":\(jsonOptNumber(tc.wholeSimilarity))," +
            "\"stepSimilarities\":\(jsonNumberArray(tc.stepSimilarities))," +
            "\"expectedKind\":\(jsonString(expectedKind))," +
            "\"expectedReason\":\(jsonOptString(expectedReason))," +
            "\"expectedKept\":\(jsonOptIntArray(expectedKept))}"
    }
    try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: voiceLockFixtureURL)
    FileHandle.standardError.write(Data("wrote \(lines.count) voice-lock fixtures\n".utf8))
}

struct VoiceLockPolicyCase: Codable {
    let name: String
    let hasSpeakerCond: Bool
    let voiceLockEnabled: Bool
}

let policyCorpusURL = URL(fileURLWithPath: arguments[1])
    .deletingLastPathComponent()
    .appendingPathComponent("corpus-voice-lock-policy.json")
let policyFixtureURL = URL(fileURLWithPath: arguments[2])
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appendingPathComponent("voice-lock-policy.jsonl")

if FileManager.default.fileExists(atPath: policyCorpusURL.path) {
    let policyData = try Data(contentsOf: policyCorpusURL)
    let policyCases = try JSONDecoder().decode([VoiceLockPolicyCase].self, from: policyData)
    let policyLines: [String] = policyCases.map { tc in
        let mode = VoiceLockFilterMode(
            hasSpeakerConditioning: tc.hasSpeakerCond,
            voiceLockEnabled: tc.voiceLockEnabled
        )
        return "{\"name\":\(jsonString(tc.name))," +
            "\"hasSpeakerCond\":\(tc.hasSpeakerCond ? "true" : "false")," +
            "\"voiceLockEnabled\":\(tc.voiceLockEnabled ? "true" : "false")," +
            "\"useNativeCond\":\(mode.useNativeConditioning ? "true" : "false")," +
            "\"usePostFilter\":\(mode.usePostFilter ? "true" : "false")}"
    }
    try Data((policyLines.joined(separator: "\n") + "\n").utf8).write(to: policyFixtureURL)
    FileHandle.standardError.write(Data("wrote \(policyLines.count) voice-lock policy fixtures\n".utf8))
}

/// Which known voice a take on a microphone is compared with.
struct VoiceLockReferenceCase: Codable {
    let name: String
    let profiles: [Profile]
    let activeDeviceUID: String?

    struct Profile: Codable {
        let enrolledDeviceUID: String?
        let enrolledSeconds: Double
        let updatedAt: String
    }
}

let referenceCorpus = URL(fileURLWithPath: arguments[1])
    .deletingLastPathComponent()
    .appendingPathComponent("corpus-voice-lock-reference.json")
let referenceOutput = URL(fileURLWithPath: arguments[2])
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appendingPathComponent("voice-lock-reference.jsonl")
let referenceCases = try JSONDecoder().decode([VoiceLockReferenceCase].self, from: Data(contentsOf: referenceCorpus))
let referenceLines: [String] = referenceCases.map { tc in
    var embedding = [Float](repeating: 0, count: VoiceLockGate.embeddingDimension)
    embedding[0] = 1
    let known = Dictionary(uniqueKeysWithValues: tc.profiles.map { known in
        (VoiceLockProfileStore.deviceKey(for: known.enrolledDeviceUID), VoiceLockProfile(
            embedding: embedding, enrolledSeconds: known.enrolledSeconds, sampleCount: 3,
            enrolledDeviceUID: known.enrolledDeviceUID,
            updatedAt: ISO8601DateFormatter().date(from: known.updatedAt)!
        ))
    })
    let chosen = VoiceLockReference.choose(from: known, key: VoiceLockProfileStore.deviceKey(for: tc.activeDeviceUID))
    let profiles = tc.profiles.map {
        "{\"enrolledDeviceUID\":\(jsonOptString($0.enrolledDeviceUID))," +
            "\"enrolledSeconds\":\(jsonNumber($0.enrolledSeconds))," +
            "\"updatedAt\":\(jsonString($0.updatedAt))}"
    }
    return "{\"name\":\(jsonString(tc.name))," +
        "\"profiles\":[\(profiles.joined(separator: ","))]," +
        "\"activeDeviceUID\":\(jsonOptString(tc.activeDeviceUID))," +
        "\"expectedKey\":\(jsonOptString(chosen.map { VoiceLockProfileStore.deviceKey(for: $0.enrolledDeviceUID) }))}"
}
try Data((referenceLines.joined(separator: "\n") + "\n").utf8).write(to: referenceOutput)
FileHandle.standardError.write(Data("wrote \(referenceLines.count) voice-lock reference fixtures\n".utf8))

/// Handicapped multi-mark selection, whisper/other-language enrollment, and
/// whisper-aware Viterbi conformance cases.
struct VoiceLockMarksCorpus: Codable {
    struct StepCase: Codable {
        let name: String
        let shortSimilarities: [Double]
        let longSimilarities: [Double]
        let handicaps: [Double]
    }
    /// What tells a whisper, where a case is about more than the plain numbers.
    struct Signs: Codable {
        let voiceBandDBFS: Double
        let voicingRatio: Double
        let breathRiseDB: Double
        var pitch: Double?
    }
    struct SoundCase: Codable {
        let name: String
        let hum: Double
        let breath: Double
        let voice: Double
    }
    struct WhisperAudioCase: Codable {
        let name: String
        let hum: Double
        let brown: Double
        let breath: Double
        let voice: Double
        let f0: Double
        let jitter: Double
        let fan: Double
    }
    struct EnrollChunk: Codable {
        let stats: VoiceLockCase.Stats
        let signs: Signs?
        let cosAnchor: Double
        let axis: Int
        /// A whisper of this lesson was refused before.
        let again: Bool?
    }
    struct EnrollmentCase: Codable {
        let name: String
        let spokenVoicingRatio: Double?
        let mode: VoiceLockExtraMark
        let chunks: [EnrollChunk]
    }
    struct ViterbiWhisperCase: Codable {
        let name: String
        let hasWhisperedMark: Bool
        let stats: VoiceLockCase.Stats
        let words: [[Double]]
        let wholeSimilarity: Double
        let stepSimilarities: [Double]
    }
    let soundCases: [SoundCase]
    let whisperAudioCases: [WhisperAudioCase]
    let stepCases: [StepCase]
    let enrollmentCases: [EnrollmentCase]
    let viterbiWhisperCases: [ViterbiWhisperCase]
}

struct VoiceLockMarksFixture: Codable {
    struct StepFixture: Codable {
        let name: String
        let shortSimilarities: [Double]
        let longSimilarities: [Double]
        let handicaps: [Double]
        let expectedShort: Double
        let expectedLong: Double
        let expectedIndex: Int
    }
    struct SoundFixture: Codable {
        let name: String
        let hum: Double
        let breath: Double
        let voice: Double
        let expected: VoiceLockMarksCorpus.Signs
    }
    struct WhisperAudioFixture: Codable {
        let name: String
        let hum: Double
        let brown: Double
        let breath: Double
        let voice: Double
        let f0: Double
        let jitter: Double
        let fan: Double
        let expectedIsWhisperAudio: Bool
        let expectedLegacyIsWhisperAudio: Bool
        let expectedEnrollmentRejection: String?
        let expectedPrecheckReason: String?
    }
    struct EnrollmentFixture: Codable {
        let name: String
        let spokenVoicingRatio: Double?
        let mode: VoiceLockExtraMark
        let chunks: [VoiceLockMarksCorpus.EnrollChunk]
        let expectedOutcome: String
        let expectedRejection: String?
        let expectedSlot: String?
        let expectedKind: String?
        let expectedHandicap: Double?
        let expectedProtoCount: Int?
    }
    struct ViterbiWhisperFixture: Codable {
        let name: String
        let hasWhisperedMark: Bool
        let stats: VoiceLockCase.Stats
        let words: [[Double]]
        let wholeSimilarity: Double
        let stepSimilarities: [Double]
        let expectedKind: String
        let expectedReason: String?
    }
    let soundCases: [SoundFixture]
    let whisperAudioCases: [WhisperAudioFixture]
    let stepCases: [StepFixture]
    let enrollmentCases: [EnrollmentFixture]
    let viterbiWhisperCases: [ViterbiWhisperFixture]
}

let marksCorpusURL = URL(fileURLWithPath: arguments[1])
    .deletingLastPathComponent()
    .appendingPathComponent("corpus-voice-lock-marks.json")
let marksFixtureURL = URL(fileURLWithPath: arguments[2])
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .appendingPathComponent("voice-lock-marks.json")

if FileManager.default.fileExists(atPath: marksCorpusURL.path) {
    let corpus = try JSONDecoder().decode(VoiceLockMarksCorpus.self, from: Data(contentsOf: marksCorpusURL))
    let gate = VoiceLockGate()
    let config = VoiceLockWordFilterConfig()
    let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

    func vecAtCosine(_ cosToE0: Float, axis: Int) -> [Float] {
        var v = [Float](repeating: 0, count: VoiceLockGate.embeddingDimension)
        let c = min(1.0, max(-1.0, cosToE0))
        v[0] = c
        v[axis] = sqrt(max(0.0, 1.0 - c * c))
        return v
    }

    let anchor = vecAtCosine(1.0, axis: 1)
    let baseProfile = VoiceLockProfile(
        embedding: anchor,
        enrolledSeconds: 14.0,
        sampleCount: 4,
        enrolledDeviceUID: "mic-a",
        updatedAt: baseDate,
        prototypes: [
            VoiceLockPrototype(
                slot: .anchorClean,
                embedding: anchor,
                voicedSeconds: 14.0,
                rmsDBFS: -22.0,
                immutable: true,
                updatedAt: baseDate
            ),
        ]
    )

    /// 3.5 s of a room, made in the same way by the tests on both sides.
    func roomSignal(hum: Double, breath: Double, voice: Double) -> [Float] {
        var state: UInt64 = 0x1234_5678_9ABC_DEF0
        var last = 0.0
        return (0..<56_000).map { i in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let white = Double((state >> 33) & 0x7FFF_FFFF) / Double(0x7FFF_FFFF) * 2 - 1
            let hiss = white - 0.65 * last
            last = white
            let turn = 2 * Double.pi * Double(i) / 16_000
            let burst = pow(max(0, sin(turn * 1.3)), 2)
            let folds = sin(turn * 150) + 0.5 * sin(turn * 300) + 0.02 * sin(turn * 2_100)
            return Float(
                hum * (1 + 0.2 * sin(turn * 0.7)) * sin(turn * 120)
                    + (0.0004 + breath * burst) * hiss + voice * burst * folds
            )
        }
    }
    /// Nine digits after the point. Two Macs can differ in the last digit of a Double, and the files are compared letter by letter.
    func recorded(_ value: Double) -> Double { (value * 1e9).rounded() / 1e9 }
    let soundFixtures: [VoiceLockMarksFixture.SoundFixture] = corpus.soundCases.map { tc in
        let signs = VoiceLockGate.whisperSigns(samples: roomSignal(hum: tc.hum, breath: tc.breath, voice: tc.voice))
        return .init(
            name: tc.name, hum: tc.hum, breath: tc.breath, voice: tc.voice,
            expected: .init(
                voiceBandDBFS: recorded(signs.voiceBandDBFS), voicingRatio: recorded(signs.voicingRatio),
                breathRiseDB: recorded(signs.breathRiseDB)
            )
        )
    }

    /// 3.5 s of synthetic MacBook room audio (60 + 120 Hz hum, brown noise, shaped
    /// whisper breath, optional voiced harmonics and fan), matching Rust conformance.
    func macBookRoomSound(
        hum: Double, brown: Double, breath: Double, voice: Double, f0: Double, jitter: Double, fan: Double
    ) -> [Float] {
        let count = 56_000
        var state: UInt64 = 0x1234_5678_9ABC_DEF0
        var prevW = 0.0, b1 = 0.0, b2 = 0.0, bHP = 0.0, lp1 = 0.0
        var y1 = 0.0, y2 = 0.0, f1_1 = 0.0, f1_2 = 0.0, ph = 0.0
        let a1_2 = -2.0 * 0.90 * cos(2.0 * Double.pi * 1_800.0 / 16_000.0), a2_2 = 0.90 * 0.90
        let a1_1 = -2.0 * 0.88 * cos(2.0 * Double.pi * 650.0 / 16_000.0), a2_1 = 0.88 * 0.88
        let harmonics: [(Double, Double)] = [
            (1.0, 1.0), (2.0, 0.72), (3.0, 0.48), (4.0, 0.34), (5.0, 0.24), (6.0, 0.16), (7.0, 0.10),
        ]
        var out = [Float](repeating: 0, count: count)
        for i in 0..<count {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let w = Double((state >> 33) & 0x7FFF_FFFF) / Double(0x7FFF_FFFF) * 2.0 - 1.0
            let hp = w - 0.85 * prevW
            prevW = w
            lp1 = 0.55 * lp1 + 0.45 * hp
            let y = 0.25 * lp1 - a1_2 * y1 - a2_2 * y2
            (y2, y1) = (y1, y)
            let z = 0.16 * lp1 - a1_1 * f1_1 - a2_1 * f1_2
            (f1_2, f1_1) = (f1_1, z)
            b1 = 0.96 * b1 + 0.04 * w
            b2 = 0.96 * b2 + 0.04 * b1
            bHP = 0.992 * bHP + 0.008 * b2
            let bn = (b2 - bHP) * 14.0
            let turn = 2.0 * Double.pi * Double(i) / 16_000.0
            let burst = pow(max(0.0, sin(turn * 1.5)), 2.0)
            let hm = 0.55 * sin(turn * 60.0) + 0.83 * sin(turn * 120.0 + 0.7)
            ph += 2.0 * Double.pi * f0 * (1.0 + 0.06 * sin(turn * 0.7) + jitter * w) / 16_000.0
            let folds = voice == 0.0 ? 0.0 : 0.5 * harmonics.reduce(0.0) { $0 + $1.1 * sin($1.0 * ph) }
            out[i] = Float(
                hum * hm + brown * bn + (0.0002 + breath * burst) * (y + z)
                    + voice * burst * folds + fan * (0.8 * w + 0.35 * sin(turn * 180.0))
            )
        }
        return out
    }
    let whisperAudioFixtures: [VoiceLockMarksFixture.WhisperAudioFixture] = corpus.whisperAudioCases.map { tc in
        let samples = macBookRoomSound(
            hum: tc.hum, brown: tc.brown, breath: tc.breath, voice: tc.voice,
            f0: tc.f0, jitter: tc.jitter, fan: tc.fan
        )
        let stats = VoiceLockGate.analyzeAudio(samples: samples)
        return .init(
            name: tc.name, hum: tc.hum, brown: tc.brown, breath: tc.breath, voice: tc.voice,
            f0: tc.f0, jitter: tc.jitter, fan: tc.fan,
            expectedIsWhisperAudio: VoiceLockGate.isWhisperAudio(samples: samples),
            expectedLegacyIsWhisperAudio: gate.isWhisperAudio(stats: stats),
            expectedEnrollmentRejection: gate.diagnoseEnrollmentCandidate(stats: stats, samples: samples)?.rawValue,
            expectedPrecheckReason: gate.precheckFailOpen(
                stats: stats, activeDeviceUID: "mic-a", profile: baseProfile
            )?.rawValue
        )
    }

    let stepFixtures: [VoiceLockMarksFixture.StepFixture] = corpus.stepCases.map { tc in
        let selected = VoiceLockGate.selectStepMarks(
            shortSimilarities: tc.shortSimilarities.map(Float.init),
            longSimilarities: tc.longSimilarities.map(Float.init),
            handicaps: tc.handicaps.map(Float.init)
        )!
        return .init(
            name: tc.name,
            shortSimilarities: tc.shortSimilarities,
            longSimilarities: tc.longSimilarities,
            handicaps: tc.handicaps,
            expectedShort: Double(selected.simShort),
            expectedLong: Double(selected.simLong),
            expectedIndex: selected.bestIndex
        )
    }

    let enrollmentFixtures: [VoiceLockMarksFixture.EnrollmentFixture] = corpus.enrollmentCases.map { tc in
        var pending: VoiceLockPendingMark?
        var completed: VoiceLockProfile?
        var rejection: VoiceLockEnrollmentRejection?
        var teacher = baseProfile
        teacher.spokenVoicingRatio = tc.spokenVoicingRatio
        for chunk in tc.chunks {
            let stats = VoiceLockAudioStats(
                rmsDBFS: chunk.stats.rmsDBFS,
                voicingRatio: chunk.stats.voicingRatio,
                spectralFlatness: chunk.stats.spectralFlatness,
                voicedSeconds: chunk.stats.voicedSeconds
            )
            let emb = vecAtCosine(Float(chunk.cosAnchor), axis: chunk.axis)
            switch gate.enrollExtraMarkChecked(
                mode: tc.mode,
                anchorProfile: teacher,
                pending: pending,
                embedding: emb,
                stats: stats,
                signs: chunk.signs.map {
                    .init(
                        voiceBandDBFS: $0.voiceBandDBFS, voicingRatio: $0.voicingRatio,
                        breathRiseDB: $0.breathRiseDB, pitch: $0.pitch
                    )
                } ?? .init(stats),
                again: chunk.again ?? false,
                now: baseDate.addingTimeInterval(60)
            ) {
            case let .success(step):
                pending = step.pending
                completed = step.completedProfile
            case let .failure(reason):
                rejection = reason
                break
            }
            if rejection != nil || completed != nil { break }
        }
        if let rejection {
            return .init(
                name: tc.name, spokenVoicingRatio: tc.spokenVoicingRatio, mode: tc.mode, chunks: tc.chunks,
                expectedOutcome: "reject", expectedRejection: rejection.rawValue,
                expectedSlot: nil, expectedKind: nil, expectedHandicap: nil, expectedProtoCount: nil
            )
        }
        if let completed, let added = completed.mark(in: tc.mode.slot) {
            return .init(
                name: tc.name, spokenVoicingRatio: tc.spokenVoicingRatio, mode: tc.mode, chunks: tc.chunks,
                expectedOutcome: "completed", expectedRejection: nil,
                expectedSlot: added.slot.rawValue, expectedKind: added.kind.rawValue,
                expectedHandicap: Double(added.handicap), expectedProtoCount: completed.prototypes.count
            )
        }
        return .init(
            name: tc.name, spokenVoicingRatio: tc.spokenVoicingRatio, mode: tc.mode, chunks: tc.chunks,
            expectedOutcome: "accumulating", expectedRejection: nil,
            expectedSlot: nil, expectedKind: nil, expectedHandicap: nil, expectedProtoCount: nil
        )
    }

    let viterbiFixtures: [VoiceLockMarksFixture.ViterbiWhisperFixture] = corpus.viterbiWhisperCases.map { tc in
        let profile: VoiceLockProfile
        if tc.hasWhisperedMark {
            profile = baseProfile.withMark(
                VoiceLockPrototype(
                    slot: .whispered,
                    embedding: vecAtCosine(0.25, axis: 2),
                    voicedSeconds: 10.5,
                    rmsDBFS: -42.0,
                    immutable: false,
                    updatedAt: baseDate.addingTimeInterval(60)
                ),
                now: baseDate.addingTimeInterval(60)
            )
        } else {
            profile = baseProfile
        }
        let stats = VoiceLockAudioStats(
            rmsDBFS: tc.stats.rmsDBFS,
            voicingRatio: tc.stats.voicingRatio,
            spectralFlatness: tc.stats.spectralFlatness,
            voicedSeconds: tc.stats.voicedSeconds
        )
        let words = tc.words.map { VoiceLockTimedWord(startSeconds: $0[0], endSeconds: $0[1]) }
        let result = gate.viterbiFilterWords(
            enabled: true,
            stats: stats,
            activeDeviceUID: "mic-a",
            profile: profile,
            words: words,
            wholeSimilarity: Float(tc.wholeSimilarity),
            stepSimilarities: tc.stepSimilarities.map(Float.init),
            config: config
        )
        let kind: String
        let reason: String?
        switch result {
        case let .passThrough(r):
            kind = "passThrough"
            reason = r.rawValue
        case .suppressAll:
            kind = "suppressAll"
            reason = nil
        case .keepSubset:
            kind = "keepSubset"
            reason = nil
        case .unavailable:
            kind = "unavailable"
            reason = nil
        }
        return .init(
            name: tc.name,
            hasWhisperedMark: tc.hasWhisperedMark,
            stats: tc.stats,
            words: tc.words,
            wholeSimilarity: tc.wholeSimilarity,
            stepSimilarities: tc.stepSimilarities,
            expectedKind: kind,
            expectedReason: reason
        )
    }

    let marksFixture = VoiceLockMarksFixture(
        soundCases: soundFixtures,
        whisperAudioCases: whisperAudioFixtures,
        stepCases: stepFixtures,
        enrollmentCases: enrollmentFixtures,
        viterbiWhisperCases: viterbiFixtures
    )
    let marksEncoder = JSONEncoder()
    marksEncoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    var marksData = try marksEncoder.encode(marksFixture)
    marksData.append(0x0A)
    try marksData.write(to: marksFixtureURL)
    let totalMarks = soundFixtures.count + whisperAudioFixtures.count + stepFixtures.count
        + enrollmentFixtures.count + viterbiFixtures.count
    FileHandle.standardError.write(Data("wrote \(totalMarks) voice-lock marks fixtures\n".utf8))
}

// The Shape recipes that need no language model, over their own texts, beside
// the pipeline's fixtures.
struct ShapeCase: Codable { let input: String }

struct ShapeFixture: Codable {
    let input: String
    let shaped: [String: String]
}

let shapeCorpus = URL(fileURLWithPath: arguments[1]).deletingLastPathComponent().appendingPathComponent("corpus-shape.json")
let shapeFixtures = try JSONDecoder().decode([ShapeCase].self, from: Data(contentsOf: shapeCorpus)).map { testCase in
    ShapeFixture(
        input: testCase.input,
        shaped: Dictionary(uniqueKeysWithValues: ShapeRecipe.offered(withLanguageModel: false).map {
            ($0.recipeID, DeterministicRecipeShaper.shape(testCase.input, recipe: $0))
        })
    )
}
let shapeOutput = URL(fileURLWithPath: arguments[2]).deletingLastPathComponent().appendingPathComponent("shape.json")
let shapeEncoder = JSONEncoder()
shapeEncoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
var shapeData = try shapeEncoder.encode(shapeFixtures)
shapeData.append(0x0A)
try shapeData.write(to: shapeOutput)

// The second ear: what the shipping rule makes of a take, another
// recognizer's text and a dictionary.
struct SecondEarCase: Codable {
    let name: String
    let text: String
    /// Word, start, end.
    let words: [Word]
    /// Piece, certainty.
    let pieces: [Piece]
    let other: String
    /// Whether the other one read the take piece by piece; left out where not.
    let inPieces: Bool?
    let taught: [Entry]
    /// Whose second recognizer answered. Absent means Russian.
    let language: SecondEar.Language?
    /// Given where the first recognizer is the judge.
    let ear: Ear?

    /// What the first recognizer finds in the sound.
    struct Ear: Codable {
        /// How long the take is, in milliseconds.
        let length: Int64
        /// A text and how likely it is, for each frame. Any other text has no
        /// score.
        let scores: [String: Float]
    }

    struct Entry: Codable {
        let spoken: String
        let written: String
        let inflects: Bool
    }

    struct Word: Codable {
        let text: String, start: Double, end: Double

        init(text: String, start: Double, end: Double) {
            (self.text, self.start, self.end) = (text, start, end)
        }

        init(from decoder: any Decoder) throws {
            var list = try decoder.unkeyedContainer()
            text = try list.decode(String.self)
            start = try list.decode(Double.self)
            end = try list.decode(Double.self)
        }

        func encode(to encoder: any Encoder) throws {
            var list = encoder.unkeyedContainer()
            try list.encode(text)
            try list.encode(start)
            try list.encode(end)
        }
    }

    struct Piece: Codable {
        let text: String, certainty: Double

        init(from decoder: any Decoder) throws {
            var list = try decoder.unkeyedContainer()
            text = try list.decode(String.self)
            certainty = try list.decode(Double.self)
        }

        func encode(to encoder: any Encoder) throws {
            var list = encoder.unkeyedContainer()
            try list.encode(text)
            try list.encode(certainty)
        }
    }
}

struct SecondEarFixture: Codable {
    let take: SecondEarCase
    let asks: Bool
    /// Who may be asked when the system takes the text for English.
    let language: SecondEar.Language?
    let kept: [Int]
    let text: String
    let words: [SecondEarCase.Word]
    /// From, to in the words that came in, then in the words that go out.
    let changes: [[Int]]
    let heardOther: Bool
    /// What the first recognizer was asked to score, in this order; left out
    /// where it isn't the judge.
    let questions: [Question]?

    struct Question: Codable {
        let text: String, from: Int64, to: Int64
    }
}

/// Answers for the first recognizer and writes down what it was asked.
final class Judge: @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [SecondEarFixture.Question] = []
    var questions: [SecondEarFixture.Question] { lock.withLock { asked } }

    func score(_ text: String, _ from: Int64, _ to: Int64, _ scores: [String: Float]) -> Float? {
        lock.withLock { asked.append(.init(text: text, from: from, to: to)) }
        return scores[text]
    }
}

let earCorpus = URL(fileURLWithPath: arguments[1]).deletingLastPathComponent().appendingPathComponent("corpus-second-ear.json")
let earFixtures = try JSONDecoder().decode([SecondEarCase].self, from: Data(contentsOf: earCorpus)).map { take in
    let taught = take.taught.map {
        DictionaryReplacement(spoken: $0.spoken, written: $0.written, inflects: $0.inflects, allowsPhoneticMatching: $0.inflects)
    }
    let after = TextPipeline(replacements: taught).run(take.text).provenance.afterDictionary
    let kept = SecondEar.keeping(in: take.text, afterDictionary: after, taught: taught)
    let judge = Judge()
    let outcome = SecondEar.respell(
        take.text,
        words: take.words.map { ASRResult.Word(text: $0.text, start: $0.start, end: $0.end) },
        pieces: take.pieces.map { SecondEar.Piece(text: $0.text, certainty: $0.certainty) },
        other: take.other,
        language: take.language ?? .russian,
        keeping: kept,
        inPieces: take.inPieces ?? false,
        listener: take.ear.map { ear in
            SecondEar.Listener(length: ear.length) { judge.score($0, $1, $2, ear.scores) }
        }
    )
    return SecondEarFixture(
        take: take,
        asks: SecondEar.asks(take.text),
        language: SecondEar.language(of: take.text) { _ in true },
        kept: kept.sorted(),
        text: outcome.text,
        words: outcome.words.map { SecondEarCase.Word(text: $0.text, start: $0.start, end: $0.end) },
        changes: outcome.changes.map { [$0.was.lowerBound, $0.was.upperBound, $0.now.lowerBound, $0.now.upperBound] },
        heardOther: outcome.heardOther,
        questions: take.ear == nil ? nil : judge.questions
    )
}
let earOutput = URL(fileURLWithPath: arguments[2]).deletingLastPathComponent().appendingPathComponent("second-ear.json")
var earData = try shapeEncoder.encode(earFixtures)
earData.append(0x0A)
try earData.write(to: earOutput)
FileHandle.standardError.write(Data("wrote \(earFixtures.count) second-ear fixtures\n".utf8))

// The leading ear: the second recognizer's words, guarded by the first one's.
struct LeadingEarCase: Codable {
    let name: String
    let second: [Word]
    let first: [Word]
    /// How many rows, then the four numbers of the Lock in each of them.
    let lock: [[Float]]
    let today: String
    let todaysWords: [Word]
    /// How long the take is, in seconds.
    let length: Double
    /// The second one's words piece by piece; without them `second` is one piece.
    let heard: [[Word]]?
    /// The places of the first one's words that must stand.
    let keeping: [Int]?
    /// The longest piece, in seconds; 30 where nothing is said.
    let longest: Double?

    /// Text, start, end, certainty or null.
    struct Word: Codable {
        let word: ASRResult.Word

        init(_ word: ASRResult.Word) { self.word = word }

        init(from decoder: any Decoder) throws {
            var list = try decoder.unkeyedContainer()
            word = ASRResult.Word(
                text: try list.decode(String.self), start: try list.decode(Double.self),
                end: try list.decode(Double.self), confidence: try list.decode(Double?.self)
            )
        }

        func encode(to encoder: any Encoder) throws {
            var list = encoder.unkeyedContainer()
            try list.encode(word.text)
            try list.encode(word.start)
            try list.encode(word.end)
            try list.encode(word.confidence)
        }
    }
}

struct LeadingEarFixture: Codable {
    let take: LeadingEarCase
    let text: String
    let words: [LeadingEarCase.Word]
    let reason: LeadingEar.Reason
    /// From and to in seconds: what the second recognizer reads.
    let pieces: [[Double]]
    let cut: [[Double]]
    let prepared: [LeadingEarCase.Word]
    let isFor: Bool
    let isQuiet: Bool
}

let leadCorpus = URL(fileURLWithPath: arguments[1]).deletingLastPathComponent().appendingPathComponent("corpus-leading-ear.json")
let leadFixtures = try JSONDecoder().decode([LeadingEarCase].self, from: Data(contentsOf: leadCorpus)).map { take in
    let first = take.first.map(\.word)
    let lock = take.lock.flatMap { run in (0..<Int(run[0])).flatMap { _ in run[1...] } }
    let outcome = LeadingEar.write(
        second: take.second.map(\.word),
        first: first,
        lock: lock,
        today: take.today,
        todaysWords: take.todaysWords.map(\.word)
    )
    return LeadingEarFixture(
        take: take,
        text: outcome.text,
        words: outcome.words.map(LeadingEarCase.Word.init),
        reason: outcome.reason,
        pieces: LeadingEar.pieces(of: first, length: take.length).map { [$0.lowerBound, $0.upperBound] },
        cut: LeadingEar.pieces(of: first, length: take.length, longest: take.longest ?? 30)
            .map { [$0.lowerBound, $0.upperBound] },
        prepared: LeadingEar.prepared(
            (take.heard ?? [take.second]).map { $0.map(\.word) }, by: first, keeping: Set(take.keeping ?? [])
        ).map(LeadingEarCase.Word.init),
        isFor: LeadingEar.isFor(first),
        isQuiet: LeadingEar.isQuiet(lock)
    )
}
let leadOutput = URL(fileURLWithPath: arguments[2]).deletingLastPathComponent().appendingPathComponent("leading-ear.json")
var leadData = try shapeEncoder.encode(leadFixtures)
leadData.append(0x0A)
try leadData.write(to: leadOutput)
FileHandle.standardError.write(Data("wrote \(leadFixtures.count) leading-ear fixtures\n".utf8))

// Whisper Mode pure policy fixtures (43-speaker held-out measured rules).
struct WhisperModeCorpus: Codable {
    struct DecisionCase: Codable {
        let name: String
        let hasWhisperedMark: Bool
        let steps: [WhisperMode.Step]
        let firstText: String
        let secondText: String?
    }
    struct LeaderCase: Codable {
        let name: String
        let language: SecondEar.Language
        let hasEnglishScribe: Bool
        let hasRussianTaughtEar: Bool
        let hasRussianEar: Bool
    }
    let decisionCases: [DecisionCase]
    let leaderCases: [LeaderCase]
}

struct WhisperModeFixture: Codable {
    struct DecisionFixture: Codable {
        let name: String
        let hasWhisperedMark: Bool
        let steps: [WhisperMode.Step]
        let firstText: String
        let secondText: String?
        let expectedIsWhisperMode: Bool
        let expectedSource: WhisperMode.Source
        let expectedReason: WhisperMode.Reason
        let expectedText: String
        let expectedMargin: Double
        let expectedMeanWhisperedLong: Double
        let expectedPersonSteps: Int
    }
    struct LeaderFixture: Codable {
        let name: String
        let language: SecondEar.Language
        let hasEnglishScribe: Bool
        let hasRussianTaughtEar: Bool
        let hasRussianEar: Bool
        let expectedLeader: WhisperMode.Leader?
    }
    let decisionCases: [DecisionFixture]
    let leaderCases: [LeaderFixture]
}

let whisperCorpusURL = URL(fileURLWithPath: arguments[1])
    .deletingLastPathComponent()
    .appendingPathComponent("corpus-whisper-mode.json")
if FileManager.default.fileExists(atPath: whisperCorpusURL.path) {
    let corpus = try JSONDecoder().decode(WhisperModeCorpus.self, from: Data(contentsOf: whisperCorpusURL))
    let decisionFixtures: [WhisperModeFixture.DecisionFixture] = corpus.decisionCases.map { tc in
        let d = WhisperMode.decide(
            hasWhisperedMark: tc.hasWhisperedMark,
            steps: tc.steps,
            firstText: tc.firstText,
            secondText: tc.secondText
        )
        return .init(
            name: tc.name,
            hasWhisperedMark: tc.hasWhisperedMark,
            steps: tc.steps,
            firstText: tc.firstText,
            secondText: tc.secondText,
            expectedIsWhisperMode: d.isWhisperMode,
            expectedSource: d.source,
            expectedReason: d.reason,
            expectedText: d.text,
            expectedMargin: d.assessment.margin,
            expectedMeanWhisperedLong: d.assessment.meanWhisperedLong,
            expectedPersonSteps: d.assessment.personSteps
        )
    }
    let leaderFixtures: [WhisperModeFixture.LeaderFixture] = corpus.leaderCases.map { lc in
        let chosen = WhisperMode.leader(
            for: lc.language,
            hasEnglishScribe: lc.hasEnglishScribe,
            hasRussianTaughtEar: lc.hasRussianTaughtEar,
            hasRussianEar: lc.hasRussianEar
        )
        return .init(
            name: lc.name,
            language: lc.language,
            hasEnglishScribe: lc.hasEnglishScribe,
            hasRussianTaughtEar: lc.hasRussianTaughtEar,
            hasRussianEar: lc.hasRussianEar,
            expectedLeader: chosen
        )
    }
    let whisperOutput = URL(fileURLWithPath: arguments[2])
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("whisper-mode.json")
    var whisperData = try shapeEncoder.encode(
        WhisperModeFixture(decisionCases: decisionFixtures, leaderCases: leaderFixtures)
    )
    whisperData.append(0x0A)
    try whisperData.write(to: whisperOutput)
    FileHandle.standardError.write(
        Data("wrote \(decisionFixtures.count + leaderFixtures.count) whisper-mode fixtures\n".utf8)
    )
}

// MARK: - Desktop voice-cleaning + half-cleaned + leading-english + chain-settle conformance

/// Decodes either a JSON number or `"NaN"` / `"Inf"` / `"-Inf"` so IEEE-754
/// non-finite refusal cases stay valid RFC 8259 JSON.
struct FlexFloat: Codable {
    let value: Float

    init(_ value: Float) { self.value = value }

    init(from decoder: any Decoder) throws {
        let single = try decoder.singleValueContainer()
        if let s = try? single.decode(String.self) {
            switch s {
            case "NaN": value = .nan
            case "Inf", "+Inf", "Infinity": value = .infinity
            case "-Inf", "-Infinity": value = -.infinity
            default:
                throw DecodingError.dataCorruptedError(in: single, debugDescription: "bad float token \(s)")
            }
        } else {
            value = Float(try single.decode(Double.self))
        }
    }

    func encode(to encoder: any Encoder) throws {
        var single = encoder.singleValueContainer()
        if value.isNaN {
            try single.encode("NaN")
        } else if value == .infinity {
            try single.encode("Inf")
        } else if value == -.infinity {
            try single.encode("-Inf")
        } else {
            try single.encode(Double(value))
        }
    }
}

let conformanceRoot = URL(fileURLWithPath: arguments[1]).deletingLastPathComponent()
let textFixturesDir = URL(fileURLWithPath: arguments[2]).deletingLastPathComponent()
let rootFixturesDir = textFixturesDir.deletingLastPathComponent()

// 1. VoiceCleaning + VoiceCleaningAudit
struct VoiceCleaningCase: Codable {
    let name: String
    let marksRuns: [[FlexFloat]]?
    let rawMarks: [FlexFloat]?
    let plainText: String
    let cleanedText: String
    let plainLikeness: FlexFloat?
    let cleanedLikeness: FlexFloat?
    let auditMinRun: Int
}

struct VoiceCleaningFixture: Codable {
    let name: String
    let marksRuns: [[FlexFloat]]?
    let rawMarks: [FlexFloat]?
    let plainText: String
    let cleanedText: String
    let plainLikeness: FlexFloat?
    let cleanedLikeness: FlexFloat?
    let auditMinRun: Int
    let voicedSteps: Int
    let otherVoiceSteps: Int
    let otherVoiceShare: Double?
    let shouldStart: Bool
    let shouldClean: Bool
    let isNearer: Bool
    let shouldUseCleaned: Bool
    let longestLostWordRun: Int
    let hasLostWordRun: Bool
}

let vcCorpusURL = conformanceRoot.appendingPathComponent("corpus-voice-cleaning.json")
if FileManager.default.fileExists(atPath: vcCorpusURL.path) {
    let vcCases = try JSONDecoder().decode([VoiceCleaningCase].self, from: Data(contentsOf: vcCorpusURL))
    let vcFixtures: [VoiceCleaningFixture] = vcCases.map { tc in
        let marks: [Float]
        if let raw = tc.rawMarks {
            marks = raw.map(\.value)
        } else if let runs = tc.marksRuns {
            marks = runs.flatMap { run in
                (0..<Int(run[0].value)).flatMap { _ in run[1...].map(\.value) }
            }
        } else {
            marks = []
        }
        let summary = VoiceCleaning.summarize(marks: marks)
        let plainLike = tc.plainLikeness?.value
        let cleanedLike = tc.cleanedLikeness?.value
        return VoiceCleaningFixture(
            name: tc.name,
            marksRuns: tc.marksRuns,
            rawMarks: tc.rawMarks,
            plainText: tc.plainText,
            cleanedText: tc.cleanedText,
            plainLikeness: tc.plainLikeness,
            cleanedLikeness: tc.cleanedLikeness,
            auditMinRun: tc.auditMinRun,
            voicedSteps: summary.voicedSteps,
            otherVoiceSteps: summary.otherVoiceSteps,
            otherVoiceShare: summary.otherVoiceShare,
            shouldStart: VoiceCleaning.shouldStart(marks: marks),
            shouldClean: summary.shouldClean,
            isNearer: VoiceCleaning.isNearer(cleaned: cleanedLike, plain: plainLike),
            shouldUseCleaned: VoiceCleaning.shouldUseCleaned(
                plainMarks: marks,
                plainText: tc.plainText,
                cleanedText: tc.cleanedText,
                plainLikeness: plainLike,
                cleanedLikeness: cleanedLike
            ),
            longestLostWordRun: VoiceCleaningAudit.longestLostWordRun(plain: tc.plainText, cleaned: tc.cleanedText),
            hasLostWordRun: VoiceCleaningAudit.hasLostWordRun(
                plain: tc.plainText, cleaned: tc.cleanedText, minimumRun: tc.auditMinRun
            )
        )
    }
    var vcData = try shapeEncoder.encode(vcFixtures)
    vcData.append(0x0A)
    try vcData.write(to: rootFixturesDir.appendingPathComponent("voice-cleaning.json"))
    FileHandle.standardError.write(Data("wrote \(vcFixtures.count) voice-cleaning fixtures\n".utf8))
}

// 2. HalfCleaned
struct HalfCleanedCase: Codable {
    let name: String
    let recorded: [FlexFloat]
    let cleaned: [FlexFloat]
    let stretch: [Int]?
}

struct HalfCleanedFixture: Codable {
    let name: String
    let recorded: [FlexFloat]
    let cleaned: [FlexFloat]
    let stretch: [Int]?
    let mixed: [FlexFloat]?
}

let hcCorpusURL = conformanceRoot.appendingPathComponent("corpus-half-cleaned.json")
if FileManager.default.fileExists(atPath: hcCorpusURL.path) {
    let hcCases = try JSONDecoder().decode([HalfCleanedCase].self, from: Data(contentsOf: hcCorpusURL))
    let hcFixtures: [HalfCleanedFixture] = hcCases.map { tc in
        let rec = tc.recorded.map(\.value)
        let cln = tc.cleaned.map(\.value)
        let mixed: [Float]?
        if let st = tc.stretch, st.count == 2 {
            if st[0] <= st[1] {
                mixed = HalfCleaned.mix(rec, with: cln, in: st[0]..<st[1])
            } else {
                mixed = nil
            }
        } else {
            mixed = HalfCleaned.mix(rec, with: cln)
        }
        return HalfCleanedFixture(
            name: tc.name,
            recorded: tc.recorded,
            cleaned: tc.cleaned,
            stretch: tc.stretch,
            mixed: mixed?.map(FlexFloat.init)
        )
    }
    var hcData = try shapeEncoder.encode(hcFixtures)
    hcData.append(0x0A)
    try hcData.write(to: rootFixturesDir.appendingPathComponent("half-cleaned.json"))
    FileHandle.standardError.write(Data("wrote \(hcFixtures.count) half-cleaned fixtures\n".utf8))
}

// 3. LeadingEnglish + parted + place + keeping + mayLead + hasContent
struct LeadingEnglishCorpus: Codable {
    struct Step: Codable {
        let kind: String
        let time: Double?
        let text: String?
        let isLocked: Bool?
        let isTaught: Bool?
        let ending: String?
        let allSecond: [String]?
        let failIndex: Int?
    }
    struct TakeCase: Codable {
        let name: String
        let first: [LeadingEarCase.Word]
        let length: Double
        let steps: [Step]
        let keeping: [Int]
    }
    struct PartedCase: Codable {
        let name: String
        let first: [LeadingEarCase.Word]
        let text: String
    }
    struct PlaceCase: Codable {
        let name: String
        let start: Double
        let end: Double
        let count: Int
    }
    struct DictItem: Codable {
        let spoken: String
        let written: String
        let inflects: Bool
    }
    struct KeepingCase: Codable {
        let name: String
        let text: String
        let words: [LeadingEarCase.Word]
        let afterDictionary: String
        let taught: [DictItem]
    }
    struct MayLeadCase: Codable {
        let name: String
        let mode: String
        let allowReturn: Bool
        let dict: [DictItem]
        let firstText: String
        let secondText: String
    }
    struct HasContentCase: Codable {
        let name: String
        let dict: [DictItem]
        let recognized: String
    }
    struct TaughtNearCase: Codable {
        let name: String
        let text: String
        let first: [String]
    }
    struct TaughtVoiceCase: Codable {
        let name: String
        let text: String
        let lockRuns: [[Float]]
    }
    struct MixedCase: Codable {
        let name: String
        let words: [String]
    }
    let takes: [TakeCase]
    let parted: [PartedCase]
    let place: [PlaceCase]
    let keeping: [KeepingCase]
    let mayLead: [MayLeadCase]
    let hasContent: [HasContentCase]
    let taughtNear: [TaughtNearCase]?
    let taughtVoice: [TaughtVoiceCase]?
    let mixedRuEn: [MixedCase]?
}

struct LeadingEnglishFixtures: Codable {
    struct TakeFixture: Codable {
        let take: LeadingEnglishCorpus.TakeCase
        let pieceRanges: [[Int]]
        let text: String?
        let words: [LeadingEarCase.Word]?
        let reason: LeadingEar.Reason?
    }
    struct PartedFixture: Codable {
        let name: String
        let first: [LeadingEarCase.Word]
        let text: String
        let sentences: String?
        let rest: String?
        let at: Double?
    }
    struct PlaceFixture: Codable {
        let name: String
        let start: Double
        let end: Double
        let count: Int
        let range: [Int]
    }
    struct KeepingFixture: Codable {
        let name: String
        let text: String
        let words: [LeadingEarCase.Word]
        let afterDictionary: String
        let taught: [LeadingEnglishCorpus.DictItem]
        let kept: [Int]?
    }
    struct MayLeadFixture: Codable {
        let name: String
        let mode: String
        let allowReturn: Bool
        let dict: [LeadingEnglishCorpus.DictItem]
        let firstText: String
        let secondText: String
        let mayLead: Bool
    }
    struct HasContentFixture: Codable {
        let name: String
        let dict: [LeadingEnglishCorpus.DictItem]
        let recognized: String
        let hasContent: Bool
    }
    struct TaughtNearFixture: Codable {
        let name: String
        let text: String
        let first: [String]
        let isNear: Bool
    }
    struct TaughtVoiceFixture: Codable {
        let name: String
        let text: String
        let lockRuns: [[Float]]
        let likeness: Double?
        let isSomebodyElses: Bool
    }
    struct MixedFixture: Codable {
        let name: String
        let words: [String]
        let isMixed: Bool
    }
    let takes: [TakeFixture]
    let parted: [PartedFixture]
    let place: [PlaceFixture]
    let keeping: [KeepingFixture]
    let mayLead: [MayLeadFixture]
    let hasContent: [HasContentFixture]
    let taughtNear: [TaughtNearFixture]
    let taughtVoice: [TaughtVoiceFixture]
    let mixedRuEn: [MixedFixture]
}

func parseBorder(_ raw: String?) -> LeadingEnglish.Border {
    switch raw {
    case "sentence": .sentence
    case "cut": .cut
    default: .open
    }
}

let leCorpusURL = conformanceRoot.appendingPathComponent("corpus-leading-english.json")
if FileManager.default.fileExists(atPath: leCorpusURL.path) {
    let corpus = try JSONDecoder().decode(LeadingEnglishCorpus.self, from: Data(contentsOf: leCorpusURL))
    let takeFixtures: [LeadingEnglishFixtures.TakeFixture] = corpus.takes.map { tc in
        let first = tc.first.map(\.word)
        var writer = LeadingEnglish(first: first, length: tc.length)
        var pieceRanges: [[Int]] = []
        for step in tc.steps {
            let locked = step.isLocked ?? false
            let taught = step.isTaught ?? false
            let ending = parseBorder(step.ending)
            switch step.kind {
            case "piece":
                if let p = writer.piece() {
                    pieceRanges.append([p.words.lowerBound, p.words.upperBound])
                    writer.take(step.text, isLocked: locked, isTaught: taught, ending: ending)
                }
            case "until":
                if let t = step.time, let r = writer.piece(until: t) {
                    pieceRanges.append([r.lowerBound, r.upperBound])
                    writer.take(step.text, isLocked: locked, isTaught: taught, ending: ending)
                }
            case "auto":
                let allSec = step.allSecond ?? []
                let failIdx = step.failIndex ?? -1
                var idx = 0
                while let p = writer.piece() {
                    pieceRanges.append([p.words.lowerBound, p.words.upperBound])
                    let answer: String?
                    if failIdx == -2 || failIdx == idx {
                        answer = nil
                    } else {
                        let s = allSec[p.words].joined(separator: " ")
                        answer = s.hasSuffix(".") ? s : s + "."
                    }
                    writer.take(answer, isLocked: locked, isTaught: taught, ending: .open)
                    idx += 1
                    if idx > 20 { break }
                }
            default:
                break
            }
        }
        let outcome = writer.outcome(keeping: Set(tc.keeping))
        return .init(
            take: tc,
            pieceRanges: pieceRanges,
            text: outcome?.text,
            words: outcome?.words.map(LeadingEarCase.Word.init),
            reason: outcome?.reason
        )
    }

    let partedFixtures: [LeadingEnglishFixtures.PartedFixture] = corpus.parted.map { pc in
        let res = LeadingEnglish.parted(pc.text, of: pc.first.map(\.word))
        return .init(
            name: pc.name,
            first: pc.first,
            text: pc.text,
            sentences: res?.sentences,
            rest: res?.rest,
            at: res?.at
        )
    }

    let placeFixtures: [LeadingEnglishFixtures.PlaceFixture] = corpus.place.map { pc in
        let r = LeadingEnglishSource.place(of: pc.start..<max(pc.start, pc.end), in: pc.count)
        let rActual: Range<Int>
        if pc.start <= pc.end {
            rActual = r
        } else {
            // Replicate Swift's clamped inverted range safely without crashing Range precondition.
            let from = min(max(0, Int((pc.start * 16_000).rounded())), pc.count)
            rActual = from..<max(from, min(Int((pc.end * 16_000).rounded()), pc.count))
        }
        return .init(
            name: pc.name,
            start: pc.start,
            end: pc.end,
            count: pc.count,
            range: [rActual.lowerBound, rActual.upperBound]
        )
    }

    let keepingFixtures: [LeadingEnglishFixtures.KeepingFixture] = corpus.keeping.map { kc in
        let taught = kc.taught.map {
            DictionaryReplacement(spoken: $0.spoken, written: $0.written, inflects: $0.inflects)
        }
        let source = SecondEarSource(taught: taught, readers: [:])
        let kept = source.keeping(in: kc.text, words: kc.words.map(\.word), afterDictionary: kc.afterDictionary)
        return .init(
            name: kc.name,
            text: kc.text,
            words: kc.words,
            afterDictionary: kc.afterDictionary,
            taught: kc.taught,
            kept: kept.map { Array($0).sorted() }
        )
    }

    let mayLeadFixtures: [LeadingEnglishFixtures.MayLeadFixture] = corpus.mayLead.map { mc in
        let replacements = mc.dict.map {
            DictionaryReplacement(spoken: $0.spoken, written: $0.written, inflects: $0.inflects)
        }
        let pipe = TextPipeline(
            replacements: replacements,
            allowPressReturnCommand: mc.allowReturn,
            mode: PromptMode(rawValue: mc.mode) ?? .verbatim
        )
        let firstRun = pipe.run(mc.firstText)
        let secondRun = pipe.run(mc.secondText)
        let unbrokenFirst = mc.firstText.contains(ParagraphBreaks.marker)
            ? pipe.run(mc.firstText.replacingOccurrences(of: String(ParagraphBreaks.marker), with: " "))
            : firstRun
        let unbrokenSecond = mc.secondText.contains(ParagraphBreaks.marker)
            ? pipe.run(mc.secondText.replacingOccurrences(of: String(ParagraphBreaks.marker), with: " "))
            : secondRun
        let ok = SecondEarSource.mayLead(
            secondRun, insteadOf: firstRun, of: mc.firstText,
            unbroken: (second: unbrokenSecond, first: unbrokenFirst)
        )
        return .init(
            name: mc.name,
            mode: mc.mode,
            allowReturn: mc.allowReturn,
            dict: mc.dict,
            firstText: mc.firstText,
            secondText: mc.secondText,
            mayLead: ok
        )
    }

    let hasContentFixtures: [LeadingEnglishFixtures.HasContentFixture] = corpus.hasContent.map { hc in
        let replacements = hc.dict.map {
            DictionaryReplacement(spoken: $0.spoken, written: $0.written, inflects: $0.inflects)
        }
        let pipe = TextPipeline(replacements: replacements, mode: .prose)
        let run = pipe.run(hc.recognized)
        return .init(
            name: hc.name,
            dict: hc.dict,
            recognized: hc.recognized,
            hasContent: CleanedTakeReading.hasContent(in: run, from: hc.recognized)
        )
    }

    let taughtNearFixtures: [LeadingEnglishFixtures.TaughtNearFixture] = (corpus.taughtNear ?? []).map { tc in
        .init(name: tc.name, text: tc.text, first: tc.first, isNear: TaughtEnglish.isNear(tc.text, to: tc.first))
    }

    let taughtVoiceFixtures: [LeadingEnglishFixtures.TaughtVoiceFixture] = (corpus.taughtVoice ?? []).map { tc in
        let lock = tc.lockRuns.flatMap { run in (0..<Int(run[0])).flatMap { _ in Array(run[1...]) } }
        let voice = LeadingEarSource.Voice(mark: [1], lock: lock)
        return .init(
            name: tc.name,
            text: tc.text,
            lockRuns: tc.lockRuns,
            likeness: TaughtEnglish.likeness(of: voice),
            isSomebodyElses: TaughtEnglish.isSomebodyElses(tc.text, voice)
        )
    }

    let mixedFixtures: [LeadingEnglishFixtures.MixedFixture] = (corpus.mixedRuEn ?? []).map { mc in
        let words = mc.words.enumerated().map { idx, tok in
            ASRResult.Word(text: tok, start: Double(idx) * 0.4, end: Double(idx) * 0.4 + 0.3)
        }
        return .init(name: mc.name, words: mc.words, isMixed: MixedEar.isMixed(words))
    }

    let leOutput = textFixturesDir.appendingPathComponent("leading-english.json")
    var leData = try shapeEncoder.encode(LeadingEnglishFixtures(
        takes: takeFixtures,
        parted: partedFixtures,
        place: placeFixtures,
        keeping: keepingFixtures,
        mayLead: mayLeadFixtures,
        hasContent: hasContentFixtures,
        taughtNear: taughtNearFixtures,
        taughtVoice: taughtVoiceFixtures,
        mixedRuEn: mixedFixtures
    ))
    leData.append(0x0A)
    try leData.write(to: leOutput)
    let leTotal = takeFixtures.count + partedFixtures.count + placeFixtures.count
        + keepingFixtures.count + mayLeadFixtures.count + hasContentFixtures.count
        + taughtNearFixtures.count + taughtVoiceFixtures.count + mixedFixtures.count
    FileHandle.standardError.write(Data("wrote \(leTotal) leading-english fixtures\n".utf8))
}

// 4. Chain settle + EnglishWriting + timing limits
struct ChainSettleCorpus: Codable {
    struct Event: Codable {
        let op: String
        let text: String?
        let isLocked: Bool?
        let isFinal: Bool?
        let isFromLips: Bool?
    }
    struct EWCase: Codable {
        let name: String
        let events: [Event]
        let secondText: String?
        let slowMs: Int
        let deadlineMs: Int
    }
    struct LimitCase: Codable {
        let name: String
        let samples: Int
    }
    struct PolicyCase: Codable {
        let name: String
        let kind: String
        let samples: Int?
        let earlyHasBegun: Bool?
        let hasLeadingEnglish: Bool?
        let askedMs: Int?
        let waitingSinceMs: Int?
        let patienceMs: Int?
        let cleanerDeadlineMs: Int?
        let isWordForWord: Bool?
        let cleanerUsed: Bool?
        let isEnglish: Bool?
        let isLocked: Bool?
        let hasLeadingRussian: Bool?
        let text: String?
        let releasedMs: Int?
        let nowMs: Int?
    }
    let englishWriting: [EWCase]
    let secondEarLimits: [LimitCase]
    let policy: [PolicyCase]
}

struct ChainSettleFixtures: Codable {
    struct EWFixture: Codable {
        let name: String
        let events: [ChainSettleCorpus.Event]
        let secondText: String?
        let slowMs: Int
        let deadlineMs: Int
        let accepted: Bool
        let text: String?
        let settledWords: [String]?
    }
    struct LimitFixture: Codable {
        let name: String
        let samples: Int
        let limitMs: Int64
    }
    struct PolicyFixture: Codable {
        let name: String
        let kind: String
        let samples: Int?
        let earlyHasBegun: Bool?
        let hasLeadingEnglish: Bool?
        let askedMs: Int?
        let waitingSinceMs: Int?
        let patienceMs: Int?
        let cleanerDeadlineMs: Int?
        let isWordForWord: Bool?
        let cleanerUsed: Bool?
        let isEnglish: Bool?
        let isLocked: Bool?
        let hasLeadingRussian: Bool?
        let text: String?
        let releasedMs: Int?
        let nowMs: Int?
        let expectedBool: Bool?
        let expectedBool2: Bool?
        let expectedInt: Int64?
        let expectedInt2: Int64?
        let expectedInt3: Int64?
    }
    let englishWriting: [EWFixture]
    let secondEarLimits: [LimitFixture]
    let policy: [PolicyFixture]
}

func durationMs(_ d: Duration) -> Int64 {
    let c = d.components
    return Int64((Double(c.seconds) * 1000.0 + Double(c.attoseconds) / 1e15).rounded())
}

func makeASR(_ text: String, isLocked: Bool) -> ASRResult {
    let words = text.split(separator: " ").enumerated().map { idx, tok in
        ASRResult.Word(text: String(tok), start: Double(idx) * 0.4, end: Double(idx) * 0.4 + 0.3)
    }
    return ASRResult(
        text: text, words: words, audioDuration: 8.0, processingDuration: 0,
        usedSpeakerConditioning: isLocked
    )
}

let csCorpusURL = conformanceRoot.appendingPathComponent("corpus-chain-settle.json")
if FileManager.default.fileExists(atPath: csCorpusURL.path) {
    let corpus = try JSONDecoder().decode(ChainSettleCorpus.self, from: Data(contentsOf: csCorpusURL))
    let samples8s = [Float](repeating: 0.5, count: 8 * 16_000)
    var ewFixtures: [ChainSettleFixtures.EWFixture] = []
    for tc in corpus.englishWriting {
        var source = SecondEarSource(
            taught: [],
            readers: [.english: { _, _ in nil }],
            isEnglish: { !$0.lowercased().contains("oui") }
        )
        let answer = tc.secondText
        let slowMs = tc.slowMs
        source.leadingEnglish = LeadingEnglishSource { _, _ in
            if slowMs > 0 { try? await Task.sleep(for: .milliseconds(slowMs)) }
            return answer
        }
        let writing = EnglishWriting(source, samples: samples8s, early: nil)
        for ev in tc.events {
            switch ev.op {
            case "begin":
                writing.begin(makeASR(ev.text ?? "", isLocked: ev.isLocked ?? true), isFinal: ev.isFinal ?? true)
            case "settle":
                writing.settle(
                    makeASR(ev.text ?? "", isLocked: ev.isLocked ?? true),
                    isFromLips: ev.isFromLips ?? false
                )
            case "wait":
                _ = await writing.isWritten()
            case "cancel":
                writing.cancel()
            default:
                break
            }
        }
        let written = await writing.finish(by: .now + .milliseconds(tc.deadlineMs))
        let outText = written?.writer?.outcome()?.text
        ewFixtures.append(.init(
            name: tc.name,
            events: tc.events,
            secondText: tc.secondText,
            slowMs: tc.slowMs,
            deadlineMs: tc.deadlineMs,
            accepted: outText != nil,
            text: outText,
            settledWords: written?.words.map(\.text)
        ))
    }

    let limitFixtures: [ChainSettleFixtures.LimitFixture] = corpus.secondEarLimits.map { lc in
        .init(name: lc.name, samples: lc.samples, limitMs: durationMs(SecondEarSource.limit(forSamples: lc.samples)))
    }

    let defaultSource = LeadingEnglishSource { _, _ in nil }
    var policyFixtures: [ChainSettleFixtures.PolicyFixture] = []
    for pc in corpus.policy {
        let fx: ChainSettleFixtures.PolicyFixture
        switch pc.kind {
        case "constants":
            let cleanerDeadline = durationMs(VoiceCleanerSource.postKeyUpLimit - VoiceCleanerSource.timeToInsert)
            let patience = durationMs(defaultSource.patience)
            let readsWhole = Int64(EnglishWriting.readsWhole.rounded())
            fx = .init(
                name: pc.name, kind: pc.kind, samples: nil, earlyHasBegun: nil, hasLeadingEnglish: nil,
                askedMs: nil, waitingSinceMs: nil, patienceMs: nil, cleanerDeadlineMs: nil, isWordForWord: nil,
                cleanerUsed: nil, isEnglish: nil, isLocked: nil, hasLeadingRussian: nil, text: nil,
                releasedMs: nil, nowMs: nil,
                expectedBool: nil, expectedBool2: nil,
                expectedInt: cleanerDeadline, expectedInt2: patience, expectedInt3: readsWhole
            )
        case "v140Constants":
            fx = .init(
                name: pc.name, kind: pc.kind, samples: nil, earlyHasBegun: nil, hasLeadingEnglish: nil,
                askedMs: nil, waitingSinceMs: nil, patienceMs: nil, cleanerDeadlineMs: nil, isWordForWord: nil,
                cleanerUsed: nil, isEnglish: nil, isLocked: nil, hasLeadingRussian: nil, text: nil,
                releasedMs: nil, nowMs: nil,
                expectedBool: nil, expectedBool2: nil,
                expectedInt: Int64(LeadingEarSource.longestTake),
                expectedInt2: Int64(DictationController.longestWhisper),
                expectedInt3: durationMs(DictationController.whisperPatience)
            )
        case "lengthGate":
            let n = pc.samples ?? 0
            let earlyBegun = pc.earlyHasBegun ?? false
            let hasLE = pc.hasLeadingEnglish ?? false
            let seconds = Double(n) / 16_000
            let hearAhead = hasLE && (seconds <= EnglishWriting.readsWhole || (seconds <= LeadingEnglish.longest && !earlyBegun))
            let readsWhole = seconds <= EnglishWriting.readsWhole
            fx = .init(
                name: pc.name, kind: pc.kind, samples: pc.samples, earlyHasBegun: pc.earlyHasBegun,
                hasLeadingEnglish: pc.hasLeadingEnglish, askedMs: nil, waitingSinceMs: nil, patienceMs: nil,
                cleanerDeadlineMs: nil, isWordForWord: nil, cleanerUsed: nil, isEnglish: nil,
                isLocked: nil, hasLeadingRussian: nil, text: nil, releasedMs: nil, nowMs: nil,
                expectedBool: hearAhead, expectedBool2: readsWhole,
                expectedInt: nil, expectedInt2: nil, expectedInt3: nil
            )
        case "englishDeadline":
            let asked = Int64(pc.askedMs ?? 0)
            let pat = Int64(pc.patienceMs ?? 0)
            let n = pc.samples
            let since: Int64 = if let n, n > SecondEarSource.longestTake, let w = pc.waitingSinceMs {
                Int64(w)
            } else {
                asked
            }
            let patient = since + pat
            let end = pc.cleanerDeadlineMs.map { min(patient, Int64($0)) } ?? patient
            let mixWait = durationMs(.milliseconds(pat) * 0.7)
            fx = .init(
                name: pc.name, kind: pc.kind, samples: pc.samples, earlyHasBegun: nil, hasLeadingEnglish: nil,
                askedMs: pc.askedMs, waitingSinceMs: pc.waitingSinceMs, patienceMs: pc.patienceMs,
                cleanerDeadlineMs: pc.cleanerDeadlineMs, isWordForWord: nil, cleanerUsed: nil, isEnglish: nil,
                isLocked: nil, hasLeadingRussian: nil, text: nil, releasedMs: nil, nowMs: nil,
                expectedBool: nil, expectedBool2: nil,
                expectedInt: end, expectedInt2: mixWait, expectedInt3: nil
            )
        case "mayLeadRussian":
            let rawText = pc.text ?? ""
            let n = pc.samples ?? 0
            let locked = pc.isLocked ?? true
            let hasLeading = pc.hasLeadingRussian ?? true
            var ruSource = SecondEarSource(
                taught: [],
                readers: [.russian: { _, _ in nil }],
                isEnglish: { _ in false }
            )
            if hasLeading {
                ruSource.leading = LeadingEarSource(voice: { _ in nil }, read: { _, _, _ in nil })
            }
            let words = makeASR(rawText, isLocked: locked).words
            // Without a reading made while he speaks: only the Mac has one.
            let canLead = DictationController.mayLead(
                ruSource, text: rawText, words: words, samples: n, isLocked: locked, early: nil
            )
            let whisperOk = n <= DictationController.longestWhisper
            fx = .init(
                name: pc.name, kind: pc.kind, samples: pc.samples, earlyHasBegun: nil, hasLeadingEnglish: nil,
                askedMs: nil, waitingSinceMs: nil, patienceMs: nil, cleanerDeadlineMs: nil, isWordForWord: nil,
                cleanerUsed: nil, isEnglish: nil, isLocked: pc.isLocked, hasLeadingRussian: pc.hasLeadingRussian,
                text: pc.text, releasedMs: nil, nowMs: nil,
                expectedBool: canLead, expectedBool2: whisperOk,
                expectedInt: nil, expectedInt2: nil, expectedInt3: nil
            )
        case "freshWriting":
            let ok = (pc.hasLeadingEnglish ?? false)
                && !(pc.isWordForWord ?? false)
                && !(pc.cleanerUsed ?? false)
                && (pc.isEnglish ?? false)
            fx = .init(
                name: pc.name, kind: pc.kind, samples: nil, earlyHasBegun: nil,
                hasLeadingEnglish: pc.hasLeadingEnglish, askedMs: nil, waitingSinceMs: nil, patienceMs: nil,
                cleanerDeadlineMs: nil, isWordForWord: pc.isWordForWord, cleanerUsed: pc.cleanerUsed,
                isEnglish: pc.isEnglish, isLocked: nil, hasLeadingRussian: nil, text: nil,
                releasedMs: nil, nowMs: nil,
                expectedBool: ok, expectedBool2: nil,
                expectedInt: nil, expectedInt2: nil, expectedInt3: nil
            )
        case "cleanerDeadline":
            let released = Int64(pc.releasedMs ?? 0)
            let now = Int64(pc.nowMs ?? 0)
            let deadline = released + durationMs(VoiceCleanerSource.postKeyUpLimit - VoiceCleanerSource.timeToInsert)
            fx = .init(
                name: pc.name, kind: pc.kind, samples: nil, earlyHasBegun: nil, hasLeadingEnglish: nil,
                askedMs: nil, waitingSinceMs: nil, patienceMs: nil, cleanerDeadlineMs: nil, isWordForWord: nil,
                cleanerUsed: nil, isEnglish: nil, isLocked: nil, hasLeadingRussian: nil, text: nil,
                releasedMs: pc.releasedMs, nowMs: pc.nowMs,
                expectedBool: now < deadline, expectedBool2: nil,
                expectedInt: deadline, expectedInt2: nil, expectedInt3: nil
            )
        default:
            fatalError("unknown policy case kind: \(pc.kind)")
        }
        policyFixtures.append(fx)
    }

    let csOutput = rootFixturesDir.appendingPathComponent("chain-settle.json")
    var csData = try shapeEncoder.encode(ChainSettleFixtures(
        englishWriting: ewFixtures,
        secondEarLimits: limitFixtures,
        policy: policyFixtures
    ))
    csData.append(0x0A)
    try csData.write(to: csOutput)
    let csTotal = ewFixtures.count + limitFixtures.count + policyFixtures.count
    FileHandle.standardError.write(Data("wrote \(csTotal) chain-settle fixtures\n".utf8))
}

// MARK: - Unified Draft Hold Rule conformance fixtures

struct DraftHoldCorpus: Codable {
    struct Entry: Codable {
        let name: String
        let input: DraftHoldInput
        let config: DraftHoldConfig?
    }
    let cases: [Entry]
}

struct DraftHoldFixtures: Codable {
    struct Entry: Codable {
        let name: String
        let input: DraftHoldInput
        let config: DraftHoldConfig?
        let expectedKind: String
        let expectedReason: DraftHoldReason?
    }
    let cases: [Entry]
}

let draftHoldCorpusURL = URL(fileURLWithPath: arguments[1])
    .deletingLastPathComponent()
    .appendingPathComponent("corpus-draft-hold.json")
if FileManager.default.fileExists(atPath: draftHoldCorpusURL.path) {
    let corpus = try JSONDecoder().decode(DraftHoldCorpus.self, from: Data(contentsOf: draftHoldCorpusURL))
    let generated: [DraftHoldFixtures.Entry] = corpus.cases.map { entry in
        let cfg = entry.config ?? DraftHoldRule.defaultConfig
        let decision = DraftHoldRule.decide(entry.input, config: cfg)
        let kind: String
        let reason: DraftHoldReason?
        switch decision {
        case .paste:
            kind = "paste"
            reason = nil
        case let .holdForReview(holdReason):
            kind = "holdForReview"
            reason = holdReason
        case .silent:
            kind = "silent"
            reason = nil
        }
        return DraftHoldFixtures.Entry(
            name: entry.name,
            input: entry.input,
            config: entry.config,
            expectedKind: kind,
            expectedReason: reason
        )
    }
    let dhOutput = rootFixturesDir.appendingPathComponent("draft-hold.json")
    var dhData = try shapeEncoder.encode(DraftHoldFixtures(cases: generated))
    dhData.append(0x0A)
    try dhData.write(to: dhOutput)
    FileHandle.standardError.write(Data("wrote \(generated.count) draft-hold fixtures\n".utf8))
}

// MARK: - Corrections to a single selection

struct WordFixExample: Codable {
    let text: String
    let index: Int
    let replacement: String
    var corrected: String?
}

let wordFixCorpus = conformanceRoot.appendingPathComponent("corpus-word-fix.json")
let selections = try JSONDecoder().decode([WordFixExample].self, from: Data(contentsOf: wordFixCorpus))
let corrections = selections.map { selection in
    var example = selection
    example.corrected = WordFix.rewrite(in: selection.text, wordIndex: selection.index, to: selection.replacement)
    return example
}
var correctionData = try shapeEncoder.encode(corrections)
correctionData.append(0x0A)
try correctionData.write(to: textFixturesDir.appendingPathComponent("word-fix.json"))
