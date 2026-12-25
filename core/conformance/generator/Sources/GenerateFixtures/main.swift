import DictationCore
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
