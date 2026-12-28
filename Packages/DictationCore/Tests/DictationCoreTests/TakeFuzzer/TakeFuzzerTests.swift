import Foundation
import XCTest
@testable import DictationCore

/// Fast, deterministic self-tests for the TakeFuzzer machinery (PRNG, generator, runner, laws, shrinker, emitter).
@MainActor
final class TakeFuzzerSelfTests: XCTestCase {
    func testSeededGeneratorIsDeterministic() {
        let a = TakeGenerator.generate(seed: 42_001)
        let b = TakeGenerator.generate(seed: 42_001)
        XCTAssertEqual(a, b)
    }

    func testGeneratorCoversAllLanguagesAndModes() {
        var langs = Set<TakeLanguageKind>()
        var acoustics = Set<AcousticProfile>()
        var hasLong = false
        var hasStreamed = false
        var hasAllRight = false
        var hasSilentHelpers = false
        var hasCamera = false
        var hasCleaner = false
        var hasWhisper = false

        for seed in UInt64(1)...500 {
            let spec = TakeGenerator.generate(seed: seed)
            langs.insert(spec.truth.language)
            acoustics.insert(spec.truth.acoustic)
            if spec.truth.isLongTake { hasLong = true }
            if spec.truth.isStreamed { hasStreamed = true }
            if spec.allReadersRight { hasAllRight = true }
            if spec.allHelpersSilent { hasSilentHelpers = true }
            if spec.script.camera != nil { hasCamera = true }
            if spec.script.cleaner != nil { hasCleaner = true }
            if spec.script.whisper != nil { hasWhisper = true }
        }
        XCTAssertEqual(langs.count, TakeLanguageKind.allCases.count)
        XCTAssertEqual(acoustics.count, AcousticProfile.allCases.count)
        XCTAssertTrue(hasLong && hasStreamed && hasAllRight && hasSilentHelpers && hasCamera && hasCleaner && hasWhisper)
    }

    func testCleanTakePassesAllNineLaws() async {
        let words = [
            TruthWord(id: 0, text: "please", speaker: .owner, isRussian: false, kind: .ordinary, start: 0.0, end: 0.3),
            TruthWord(id: 1, text: "bring", speaker: .owner, isRussian: false, kind: .ordinary, start: 0.4, end: 0.7),
            TruthWord(id: 2, text: "the", speaker: .owner, isRussian: false, kind: .ordinary, start: 0.8, end: 1.1),
            TruthWord(id: 3, text: "green", speaker: .owner, isRussian: false, kind: .ordinary, start: 1.2, end: 1.5),
            TruthWord(id: 4, text: "lantern", speaker: .owner, isRussian: false, kind: .ordinary, start: 1.6, end: 1.9),
        ]
        let sw = words.map { ScriptWord($0.text, $0.start, $0.end, confidence: 0.95) }
        let truth = TakeTruth(
            language: .english, acoustic: .ownerQuiet, lockMode: .nativeConditioned,
            realism: .ordinary, durationSeconds: 3.0, words: words, segments: [],
            refusedSampleRanges: [], isLongTake: false, isStreamed: false
        )
        let script = ReaderScript(
            voice51Whole: ASRReplyScript(text: "please bring the green lantern", words: sw, usedSpeakerConditioning: true),
            voice51Segments: [], voice51Tail: nil, preliminaryFirstListen: nil, pauseRelisten: nil,
            voiceLockFilter: .none, voiceLockGate: .none,
            englishWriter: EnglishWriterScript(pieceReplies: ["Please bring the green lantern."]),
            englishPlain: PlainReaderScript(text: "please bring the green lantern"),
            russianLeading: nil, russianPlain: nil, cleaner: nil, whisper: nil, camera: nil,
            taughtDictionary: [], pipelineMode: .verbatim, allowPressReturn: false,
            otherVoiceWaits: false, streamsUnbroken: false, isEnglishPredicate: true,
            audioAmplitude: 0.25, secondEarLimitMs: 5_000
        )
        let spec = TakeSpec(seed: 1, truth: truth, script: script, allReadersRight: true, allHelpersSilent: false)
        let result = await TakeRunner.run(spec)
        let violations = TakeLawChecker.check(spec, result: result, laws: TakeLaw.all)
        XCTAssertTrue(violations.isEmpty, "clean take failed laws: \(violations) | paste=\(result.pastedText)")
    }

    func testEmitterProducesStandaloneXCTest() async {
        // Verify XCTestEmitter renders a complete standalone @MainActor XCTest without relying on any specific bug staying unfixed.
        let spec = TakeGenerator.generate(seed: 1_154)
        let res = await TakeRunner.run(spec)
        let violation = LawViolation(
            law: .refusedStrangerNeverLeaks,
            detail: "refused stranger token \"saffron\" leaked into paste",
            tag: "refused_stranger_word"
        )
        let cause = CauseKey(
            id: "SAMPLE_STRANGER_LEAK",
            title: "Sample stranger leak",
            location: "LeadingEnglish.swift:37",
            law: .refusedStrangerNeverLeaks
        )
        let finding = TakeShrinker.ShrunkFinding(
            originalSeed: spec.seed, spec: spec, result: res,
            violation: violation, cause: cause, shrinkSteps: 0
        )
        let rendered = XCTestEmitter.render(finding)
        XCTAssertTrue(rendered.contains("@MainActor"))
        XCTAssertTrue(rendered.contains("DictationController("))
        XCTAssertTrue(rendered.contains("XCTAssertEqual(saved"))
    }
}

/// Seeded parallel fuzz campaigns over all 9 laws (`Laws 1–9`).
///
/// Run on Linux via `ask/N.txt`:
/// - Full 100,000 takes (4 parallel shards x 25,000): `whole Fuzz100k/testS0|Fuzz100k/testS1|Fuzz100k/testS2|Fuzz100k/testS3`
/// - Fast 20,000-seed regression check (4 x 5,000): `whole Fuzz100k/test20k0|Fuzz100k/test20k1|Fuzz100k/test20k2|Fuzz100k/test20k3`
/// - Quick 4,000-take smoke check (4 x 1,000): `whole Fuzz100k/testSmoke0|Fuzz100k/testSmoke1|Fuzz100k/testSmoke2|Fuzz100k/testSmoke3`
@MainActor
final class Fuzz100k: XCTestCase {
    /// Only by name: `swift test --filter Fuzz100k/test20k0`. A run of all tests has nothing
    /// to do with these: they take minutes and report every known fault as red. A parallel
    /// run names each test to its own process, so on Linux the one that started it is asked.
    private static let isAskedFor: Bool = {
        #if os(Linux)
        let started = (try? Data(contentsOf: URL(fileURLWithPath: "/proc/\(getppid())/cmdline"))) ?? Data()
        return String(decoding: started, as: UTF8.self).contains("Fuzz100k")
        #else
        return CommandLine.arguments.contains { $0.contains("Fuzz100k") }
        #endif
    }()

    private func runShard(_ shard: Int, count: Int) async throws {
        try XCTSkipUnless(Self.isAskedFor, "only by name")
        let startSeed = UInt64(1 + shard * count)
        let report = await FuzzCampaign.run(startSeed: startSeed, count: count, laws: TakeLaw.all)
        let lines = report.compactSummaryLines()
        for line in lines {
            print("[A\(shard)] \(line)")
        }
        for (law, seeds) in report.seedsByLaw.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            print("SEEDS \(shard) \(law.rawValue.prefix(2)) \(seeds.map(String.init).joined(separator: " "))")
        }
        if !report.buckets.isEmpty {
            let shortLaws = TakeLaw.allCases.compactMap { law -> String? in
                guard let c = report.lawCounts[law], c > 0 else { return nil }
                return "\(law.rawValue.prefix(2))=\(c)"
            }.joined(separator: " ")
            XCTFail("[S\(shard)] n=\(count) fail=\(report.totalFailingTakes) causes=\(report.buckets.count) sec=\(String(format: "%.1f", report.elapsedSeconds)) rate=\(String(format: "%.0f", report.takesPerSecond))/s | \(shortLaws)")
            // Pack 3 causes per line so all 4 shards fit completely in ask/N.out without truncation.
            let chunks = stride(from: 0, to: report.buckets.count, by: 3).map { i in
                report.buckets[i..<min(i + 3, report.buckets.count)]
            }
            for (ci, chunk) in chunks.enumerated() {
                let packed = chunk.map { b in
                    "\(b.cause.id)=\(b.totalCount)(\(b.ordinaryCount)/\(b.noisyCount)/\(b.edgeCount)/\(b.contrivedCount))@\(b.shortestSeed)[\(b.cause.law.rawValue.prefix(2))]"
                }.joined(separator: " ; ")
                XCTFail("[S\(shard).\(ci)] \(packed)")
            }
        }
    }

    func testS0() async throws { try await runShard(0, count: 25_000) }
    func testS1() async throws { try await runShard(1, count: 25_000) }
    func testS2() async throws { try await runShard(2, count: 25_000) }
    func testS3() async throws { try await runShard(3, count: 25_000) }

    func test20k0() async throws { try await runShard(0, count: 5_000) }
    func test20k1() async throws { try await runShard(1, count: 5_000) }
    func test20k2() async throws { try await runShard(2, count: 5_000) }
    func test20k3() async throws { try await runShard(3, count: 5_000) }

    func testSmoke0() async throws { try await runShard(0, count: 1_000) }
    func testSmoke1() async throws { try await runShard(1, count: 1_000) }
    func testSmoke2() async throws { try await runShard(2, count: 1_000) }
    func testSmoke3() async throws { try await runShard(3, count: 1_000) }
}
