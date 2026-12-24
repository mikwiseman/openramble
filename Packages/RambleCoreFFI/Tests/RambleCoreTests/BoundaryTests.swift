import RambleCore
import XCTest

/// Does Swift actually reach the shared core, and does it get the same answers?
///
/// The conformance fixtures already prove the Rust pipeline reproduces the Swift
/// one. This proves the *boundary* — that the same logic survives being called
/// across a language edge, with the strings and offsets intact. Those are
/// different claims, and the second is where a migration goes wrong.
final class BoundaryTests: XCTestCase {
    func testTheTextPipelineAnswersThroughTheBoundary() {
        let result = processText(
            recognized: "  привет ,  мир  ",
            replacements: [],
            allowPressReturnCommand: false,
            phoneticMatching: true,
            spokenCorrections: true,
            mode: .verbatim
        )
        XCTAssertEqual(result.text, "Привет, мир")
        XCTAssertNil(result.command)
    }

    /// Offsets cross as characters, not bytes. A Cyrillic prefix is where that
    /// distinction stops being academic.
    func testSpanOffsetsAreCharactersNotBytes() {
        let result = processText(
            recognized: "смотри TextPipeline.Output",
            replacements: [],
            allowPressReturnCommand: false,
            phoneticMatching: true,
            spokenCorrections: true,
            mode: .verbatim
        )
        XCTAssertEqual(result.spans.count, 1)
        XCTAssertEqual(result.spans[0].kind, .identifier)
        // Seven characters of Cyrillic and a space — not the fourteen bytes
        // they occupy.
        XCTAssertEqual(result.spans[0].start, 7)
        XCTAssertEqual(result.spans[0].text, "TextPipeline.Output")
    }

    func testADictionaryReplacementCrosses() {
        let entry = FfiReplacement(
            id: "1",
            spoken: "сентри",
            written: "Sentry",
            inflects: true,
            noAcousticBoost: true,
            allowsPhoneticMatching: false
        )
        let result = processText(
            recognized: "ошибка в сентри",
            replacements: [entry],
            allowPressReturnCommand: false,
            phoneticMatching: true,
            spokenCorrections: true,
            mode: .verbatim
        )
        XCTAssertEqual(result.text, "Ошибка в Sentry")
    }

    func testSessionPoliciesAnswerThroughTheBoundary() {
        XCTAssertTrue(stateIsCapturing(state: .listening))
        XCTAssertFalse(stateIsCapturing(state: .preparing))
        XCTAssertEqual(decideStop(state: .preparing, isHandsFree: false), .deferUntilListening)
        XCTAssertFalse(canCancel(state: .inserting))
    }

    /// The deadline is a number the Mac already depends on; it must not change
    /// meaning by crossing the boundary.
    func testTheDeadlineIsTheSameNumberOnBothSides() {
        XCTAssertEqual(deadlineForAudio(audio: .seconds(30)), .seconds(120))
        XCTAssertEqual(deadlineForAudio(audio: .seconds(90)), .seconds(180))
    }

    func testTheGestureMachineKeepsItsStateAcrossCalls() {
        let machine = FfiGestureMachine(doubleTapWindow: .milliseconds(350))
        XCTAssertEqual(
            machine.handle(isHotkeyKey: true, isHotkeyDown: true, isExclusive: true, at: .zero),
            .press
        )
        XCTAssertEqual(
            machine.handle(
                isHotkeyKey: true, isHotkeyDown: false, isExclusive: false,
                at: .milliseconds(50)
            ),
            .release(after: .milliseconds(300))
        )
        XCTAssertFalse(machine.isHeld())
    }

    func testAcousticSpanScorerCallbackCrossesTheBoundary() {
        final class MockScorer: FfiAcousticSpanScorer {
            let qwenScore: Float
            init(qwenScore: Float) { self.qwenScore = qwenScore }
            func scoreSpan(text: String, startMs _: Int64, endMs _: Int64) -> Float? {
                text == "Qwen" ? qwenScore : -1.0
            }
        }

        let context = FfiDictationContext(
            fieldTerms: ["Qwen"],
            appCategory: .codeEditor,
            recentTerms: [],
            useBuiltInPack: true,
            ownNames: []
        )
        let words = [
            FfiTimedWordSpan(text: "Try", startMs: 0, endMs: 180),
            FfiTimedWordSpan(text: "Queen", startMs: 200, endMs: 600),
            FfiTimedWordSpan(text: "next.", startMs: 620, endMs: 900),
        ]

        let accepted = processTextWithAcoustic(
            recognized: "Try Queen next.",
            replacements: [],
            snippets: [],
            allowPressReturnCommand: false,
            phoneticMatching: true,
            spokenCorrections: true,
            mode: .verbatim,
            context: context,
            timedWords: words,
            scorer: MockScorer(qwenScore: -2.0)
        )
        XCTAssertEqual(accepted.text, "Try Qwen next.")

        let rejected = processTextWithAcoustic(
            recognized: "Try Queen next.",
            replacements: [],
            snippets: [],
            allowPressReturnCommand: false,
            phoneticMatching: true,
            spokenCorrections: true,
            mode: .verbatim,
            context: context,
            timedWords: words,
            scorer: MockScorer(qwenScore: -5.5)
        )
        XCTAssertEqual(rejected.text, "Try Queen next.")
    }
}

private extension TimeInterval {
    static func seconds(_ value: Double) -> TimeInterval { value }
    static func milliseconds(_ value: Double) -> TimeInterval { value / 1000 }
    static var zero: TimeInterval { 0 }
}

/// The two stores the Mac would migrate onto next, checked against the trees the
/// Swift app actually wrote on this machine.
///
/// Skipped where there is nothing installed: an absent model is not a defect in
/// this code, and a test that fails on a clean checkout teaches people to ignore
/// failures.
final class StoreBoundaryTests: XCTestCase {
    private var supportRoot: URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appending(path: "Library/Application Support/OpenRamble", directoryHint: .isDirectory)
    }

    private var manifestJSON: String? {
        let path = "Packages/LocalASR/Sources/LocalASR/Resources/model-manifest.json"
        for base in [FileManager.default.currentDirectoryPath, "../..", "../../.."] {
            let url = URL(fileURLWithPath: base).appending(path: path)
            if let text = try? String(contentsOf: url, encoding: .utf8) { return text }
        }
        return nil
    }

    func testTheStoreRecognisesTheInstallSwiftWrote() throws {
        guard let manifest = manifestJSON else {
            throw XCTSkip("the shipping manifest is not reachable from here")
        }
        let models = supportRoot.appending(path: "Models", directoryHint: .isDirectory)
        guard FileManager.default.fileExists(atPath: models.path) else {
            throw XCTSkip("no models directory on this machine")
        }

        let report = try inspectModel(manifestJson: manifest, root: models.path)
        guard report.state == .ready else {
            throw XCTSkip("no complete install here: \(report.state)")
        }
        // The whole point of matching the layout: an existing install is adopted
        // rather than downloaded again.
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: report.engineDirectory),
            "the recogniser directory does not exist: \(report.engineDirectory)"
        )
        XCTAssertEqual(report.totalByteCount, 894238180)
    }

    func testHistoryWrittenBySwiftReadsThroughTheBoundary() throws {
        struct Entry: Encodable {
            let id = UUID()
            let date: Date
            let text: String
            let audioFileName: String?
        }
        let history = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: history, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: history) }

        // An interrupted take can be audio-only. Do not depend on the latest
        // dictation (or even a Ramble install) on the machine running tests.
        let when = Date(timeIntervalSinceReferenceDate: 800_000_000.125)
        let written = [
            Entry(date: when, text: "", audioFileName: "recover.wav"),
            Entry(date: when.addingTimeInterval(-30), text: "До завтра.", audioFileName: nil),
        ]
        try JSONEncoder().encode(written).write(to: history.appending(path: "history.json"))
        let entries = loadHistory(directory: history.path)
        XCTAssertEqual(entries.map(\.id), written.map { $0.id.uuidString })
        XCTAssertEqual(entries.map(\.text), written.map(\.text))
        XCTAssertEqual(entries.map(\.audioFileName), written.map(\.audioFileName))
        XCTAssertEqual(entries.map { Date(timeIntervalSinceReferenceDate: $0.date) }, written.map(\.date))
    }
}
