import DictationCore
import LocalASR
@testable import OpenRamble
import SwiftUI
import UIKit
import XCTest

/// What Settings opens does not work out a whole page for one letter or one
/// sound. Counted, not timed: how often a part was drawn.
@MainActor
final class StaysFastPagesTests: XCTestCase {
    private var folder = URL.temporaryDirectory

    override func setUp() async throws {
        folder = URL.temporaryDirectory.appending(path: "pages-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: - The dictionary

    func testTheDictionaryOpensWithTheRowsOnTheScreen() throws {
        let stage = Stage()
        defer { stage.close() }
        Drawn.startOver()
        stage.show(NavigationStack { WordsView() }.environment(filled(words: 1_000)))
        Stage.run(0.5)
        XCTAssertGreaterThan(drawn("dictionary row"), 3, "the words are on the page")
        XCTAssertLessThan(drawn("dictionary row"), 100, "and not all thousand of them")
        XCTAssertEqual(drawn("dictionary file"), 0, "nobody has shared it yet")
    }

    func testALetterDrawsNoRowsAndWritesNoFile() throws {
        let book = filled(words: 1_000)
        let stage = Stage()
        defer { stage.close() }
        stage.show(NavigationStack { WordsView() }.environment(book))
        let field = try XCTUnwrap(stage.find(UITextField.self))
        field.becomeFirstResponder()
        // The keyboard comes up, and rows move with it.
        Stage.run(1)

        Drawn.startOver()
        field.insertText("a")
        stage.draw()
        Stage.run(0.3)
        XCTAssertGreaterThan(drawn("dictionary page"), 0, "the letter arrived")
        XCTAssertEqual(field.text, "a")
        XCTAssertLessThan(drawn("dictionary row"), 100)
        XCTAssertEqual(drawn("dictionary file"), 0)

        // The list still follows the dictionary, and leaves the letter alone.
        Drawn.startOver()
        XCTAssertTrue(book.add(spoken: "", written: "A new word"))
        stage.draw()
        Stage.run(0.5)
        XCTAssertGreaterThan(drawn("dictionary row"), 0, "the new word is on the page")
        XCTAssertEqual(field.text, "a")
    }

    /// The lists look as they did when every row was made at once.
    func testTheListsLookAsTheyDid() throws {
        let book = filled(words: 9)
        func picture(_ list: some View) throws -> UIImage {
            try inThreeTurns {
                let renderer = ImageRenderer(content: list.environment(book).frame(width: 353).background(.white))
                renderer.scale = 3
                return renderer.uiImage
            }
        }
        let words = try picture(WordsList()), wordsBefore = try picture(EveryWord())
        XCTAssertGreaterThan(words.size.height, 9 * 60, "nine rows")
        XCTAssertEqual(words.pngData(), wordsBefore.pngData())
        let snippets = try picture(SnippetsList()), snippetsBefore = try picture(EverySnippet())
        XCTAssertGreaterThan(snippets.size.height, 4 * 60, "four rows")
        XCTAssertEqual(snippets.pngData(), snippetsBefore.pngData())
    }

    func testTheSharedFileIsTheOneTheDictionaryWrites() async throws {
        let book = filled(words: 50)
        let file = WordsFile(entries: book.entries, snippets: book.snippets)
        let shared = try await file.exported(as: .json)
        XCTAssertEqual(shared, try book.exported())
    }

    /// Every third word has a second way it is heard.
    private func filled(words: Int) -> WordBook {
        let book = WordBook(fileURL: folder.appending(path: "words.json"))
        var entries: [DictionaryReplacement] = []
        for index in 0..<words {
            entries.append(DictionaryReplacement(spoken: "Name \(index)", written: "Name \(index)"))
            if index % 3 == 0 { entries.append(DictionaryReplacement(spoken: "имя \(index)", written: "Name \(index)")) }
        }
        let snippets = (0..<4).map { VoiceSnippet(trigger: "my page \($0)", expansion: "https://example.com/\($0)") }
        _ = book.merge(bundle: DictionaryTransfer.BundleContent(replacements: entries, snippets: snippets))
        return book
    }

    // MARK: - Teaching Voice Lock

    func testASoundWhileTeachingDrawsTheBarsAndNotTheLesson() throws {
        let microphone = SteppedMicrophone(), store = TakeStore(root: folder)
        let dictation = Dictation(
            store: store,
            writer: Writer(transcriber: LocalTranscriber(engine: FakeEngine())),
            recorder: microphone, liveActivity: nil,
            defaults: try XCTUnwrap(UserDefaults(suiteName: folder.lastPathComponent)),
            keyboardContainer: folder.appending(path: "group", directoryHint: .isDirectory),
            spotlight: FakeSpotlight().shelf,
            oldVault: folder.appending(path: "vault", directoryHint: .isDirectory),
            autoCopy: { _ in }
        )
        defer { dictation.resetVoiceLockTeachingUI() }
        let stage = Stage()
        defer { stage.close() }
        stage.show(
            VoiceLockTeachingView(fresh: true, onSkip: {}, onCompleted: {})
                .environment(dictation).environment(store).environment(ModelSetup(store: nil, byteCount: 0))
                .environment(DiarizationSetup(store: nil, byteCount: 0))
        )
        func isListening() -> Bool {
            if case .listening = dictation.voiceLockTeachingState { true } else { false }
        }
        dictation.startVoiceLockTeaching(fresh: true)
        Stage.run(until: isListening)
        XCTAssertTrue(isListening())
        stage.draw()
        Stage.run(0.3)

        Drawn.startOver()
        // Two seconds of sound, before Ramble has enough to learn from.
        for _ in 0..<24 {
            microphone.hear()
            Stage.run(0.02)
            stage.draw()
        }
        XCTAssertTrue(isListening())
        XCTAssertGreaterThan(drawn("level bars"), 12, "the bars follow the voice")
        XCTAssertLessThan(drawn("lesson"), 5, "and nothing else does")

        // Without its model the lesson ends here, and the page says so.
        Drawn.startOver()
        for _ in 0..<24 { microphone.hear() }
        Stage.run(until: { !isListening() })
        stage.draw()
        Stage.run(0.1)
        XCTAssertEqual(dictation.voiceLockTeachingState, .failed(.modelUnavailable))
        XCTAssertGreaterThan(drawn("lesson"), 0, "the lesson follows what happens in it")
    }

    private func drawn(_ part: String) -> Int { Drawn.counts[part, default: 0] }
}

/// The words as they were listed before: every row at once.
private struct EveryWord: View {
    @Environment(WordBook.self) private var book

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(DictionaryWordGroup.group(book.entries).reversed())) { group in
                ListRow(remove: "Remove \(group.written)", action: {}) {
                    Text(group.written)
                        .typeset(Bauspiel.Typography.words)
                        .foregroundStyle(Bauspiel.Palette.ink)
                    if !group.variants.isEmpty {
                        let heard = group.variants.map { String(localized: "“\($0.spoken)”") }.joined(separator: ", ")
                        Text("Heard as \(heard)")
                            .typeset(Bauspiel.Typography.note)
                            .foregroundStyle(Bauspiel.Palette.grey)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}

private struct EverySnippet: View {
    @Environment(WordBook.self) private var book

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(book.snippets.reversed()) { snippet in
                ListRow(remove: "Remove \(snippet.trigger)", action: {}) {
                    Text("“\(snippet.trigger)”")
                        .typeset(Bauspiel.Typography.label)
                        .foregroundStyle(Bauspiel.Palette.ink)
                    Text(snippet.expansion)
                        .typeset(Bauspiel.Typography.note)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .lineLimit(3)
                }
            }
        }
    }
}

/// Hears a twelfth of a second of speech when the test says so, each time as
/// loud as it was not a moment ago.
@MainActor
private final class SteppedMicrophone: VoiceRecording {
    var onInterruption: (() -> Void)?
    var preferBuiltInMicOverAirPods = false
    var duckBackgroundAudio = true
    let isAllowed = true
    let isPaused = false
    let activeInputDeviceUID: String? = "iPhoneBuiltInMic"
    private var heard = 0
    private var sound: AsyncStream<[Float]>.Continuation?

    func start(to url: URL) async throws -> AsyncStream<[Float]> {
        let (stream, sound) = AsyncStream<[Float]>.makeStream()
        self.sound = sound
        return stream
    }

    func hear() {
        heard += 1
        sound?.yield(speech(seconds: 1.0 / 12))
    }

    func decibels() -> Float { [-45, -35, -25, -15][heard % 4] }
    func setPaused(_ paused: Bool) {}
    func stop() -> TimeInterval { 0 }
    func discard() { sound?.finish() }
}
