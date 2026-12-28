import AppKit
import SwiftUI
import DictationCore
import RambleCore
import XCTest

final class GameLineTests: XCTestCase {
    func testOneLineIsAnOptionalShortcutBesideTheWholeWhisperGame() throws {
        for language in [AppLanguage.english, .russian] {
            let sets = gameWhisperSets(language: language.rawValue)
            XCTAssertEqual(sets.count, 2)
            for set in sets {
                XCTAssertEqual(set.pages.count, 6)
                let page = GameRules.whisperView(of: nil, set: set)
                XCTAssertEqual(page.buttons.map(\.id), ["begin", "oneLine", "notNow"])
                XCTAssertEqual(page.buttons.first?.action, .begin)
                XCTAssertEqual(page.buttons.first?.kind, .ink)
                XCTAssertEqual(page.buttons.first { $0.id == "oneLine" }?.kind, .soft)
                XCTAssertFalse(page.isLive)
                XCTAssertEqual(page.small, "frontPrivacy")
                let busy = GameRules.whisperView(of: nil, set: set, isStarting: true)
                XCTAssertTrue(busy.buttons.first { $0.id == "oneLine" }?.isBusy == true)
            }
        }
        XCTAssertFalse(GameRules.whisperView(of: nil, set: nil).buttons.contains { $0.id == "oneLine" })
    }

    func testTheTwoReadingsUseTheVerySameShortInstructionFromEachDeck() throws {
        for (language, prompts) in [
            ("en", ["Walk past the sleeping badger.", "Open the fridge with zero rattle."]),
            ("ru", ["Пройди мимо спящего барсука.", "Открой холодильник без единого скрипа."]),
        ] {
            let decks = gameWhisperSets(language: language)
            XCTAssertEqual(decks.count, prompts.count)
            for (set, prompt) in zip(decks, prompts) {
                let pair = try XCTUnwrap(WhisperPair(set: set))
                XCTAssertEqual(pair.page.text, prompt)
                XCTAssertNotEqual(set.pages.first?.id, pair.page.id)
                XCTAssertNil(pair.aloud)
                XCTAssertNil(pair.whispered)
                let game = FfiWhisperGame(pages: [pair.page], language: language)
                let room = GameRules.whisperView(of: game.view(), set: set, oneLine: pair)
                XCTAssertEqual(room.of, 2)
                XCTAssertEqual(room.text, "oneLineHow")
                frames(game, count: 42)
                for take: UInt32 in [0, 1] {
                    let screen = GameRules.whisperView(of: game.view(), set: set, oneLine: pair)
                    XCTAssertEqual(screen.pageText, prompt)
                    XCTAssertEqual(screen.cue, take == 0 ? "whisperSayAloud" : "whisperNow")
                    frames(game, count: 40, level: take == 0 ? -22 : -34, voiced: take == 0)
                    _ = game.step(event: .next)
                    _ = game.step(event: .written(take: take, words: prompt))
                    frames(game, count: 20)
                }
                XCTAssertEqual(game.view().scene, .over)
                XCTAssertEqual(game.view().lines.count, 2)
                XCTAssertEqual(game.view().lines.map(\.verdict), [.spoken, .slept])
                for line in game.view().lines {
                    XCTAssertEqual(line.understood, Array(repeating: true, count: prompt.split(separator: " ").count))
                }
                XCTAssertEqual(GameRules.whisperView(of: nil, set: set).of, 12, "full game is still six pairs")
            }
        }
    }

    func testShortcutRequiresOneShortPromptAndIsNeverTheDefaultAction() {
        let set = FfiWhisperSet(id: "no", title: "Long", language: "en",
                                pages: [FfiWhisperPage(id: "p", text: "A long story that reaches well past the limit, then ends.")])
        XCTAssertNil(WhisperPair(set: set))
        XCTAssertFalse(GameRules.whisperView(of: nil, set: set).buttons.contains { $0.action == .oneLine })
        let noise = GameRules.view(of: nil, story: nil, offersOneLine: true)
        XCTAssertEqual(noise.buttons.map(\.action), [.begin, .oneLine, .leave])
        XCTAssertEqual(GameRules.view(of: nil, story: nil).buttons.map(\.action), [.begin, .leave])
    }

    func testSpeechAndWhisperShowActualWordsWithIndependentScoresAndAnActionableRetry() throws {
        let set = try XCTUnwrap(gameWhisperSets(language: "en").first)
        var pair = try XCTUnwrap(WhisperPair(set: set, previousMatches: 1))
        pair.aloud = "Walk past the sleeping badger today."
        pair.whispered = "Walk past a purple badger."
        let end = Self.result(aloud: [true, true, true, true, true], whisper: [true, true, false, false, true])
        let screen = GameRules.whisperView(of: end, set: set, oneLine: pair)
        XCTAssertEqual(screen.h1, "whisperSlept")
        XCTAssertEqual(screen.pageText, pair.page.text)
        XCTAssertEqual(screen.readings.map(\.heard), [pair.aloud, pair.whispered])
        XCTAssertEqual(screen.readings.map(\.matches?.n), [5, 3])
        XCTAssertEqual(screen.readings.map(\.matches?.of), [5, 5])
        XCTAssertEqual(screen.readings.map(\.previous), [nil, 1])
        XCTAssertEqual(screen.text, "oneLineCloser")
        XCTAssertEqual(screen.buttons.map(\.action), [.oneLine, .leave])
        XCTAssertFalse(screen.isLive)
        let again = GameRules.whisperView(of: end, set: set, oneLine: nil)
        XCTAssertTrue(again.readings.isEmpty)
        XCTAssertEqual(again.buttons.map(\.action), [.nextStory, .leave])

        for language in [AppLanguage.english, .russian] {
            let words = GameRules.words(for: language)
            for key in ["oneLine", "oneLineHow", "oneLineCloser", "pairAloud", "pairWhisper", "pairLast", "pairEmpty", "pairFailed"] {
                XCTAssertFalse(GameRules.say(key, in: words).isEmpty, key)
            }
            let spoken = try XCTUnwrap(GameRules.announce(from: nil, to: screen, words: words))
            XCTAssertTrue(spoken.contains("3"))
            XCTAssertFalse(spoken.contains("purple"))
            XCTAssertFalse(spoken.contains("today"))
            XCTAssertNil(GameRules.announce(from: screen, to: screen, words: words))
        }
    }

    func testASRFailureIsNotZeroAndTheGooseIsIndependentOfASR() throws {
        let set = try XCTUnwrap(gameWhisperSets(language: "en").first)
        var pair = try XCTUnwrap(WhisperPair(set: set))
        pair.aloud = ""
        let pending = Self.result(aloud: Array(repeating: false, count: 5), whisper: nil)
        let waiting = GameRules.whisperView(of: pending, set: set, oneLine: pair, writing: 1)
        XCTAssertTrue(waiting.isCounting)
        XCTAssertTrue(waiting.readings.isEmpty)
        let timeout = GameRules.whisperView(of: pending, set: set, oneLine: pair, writing: 1, isTimedOut: true)
        XCTAssertFalse(timeout.isCounting)
        XCTAssertEqual(timeout.readings.map(\.matches?.n), [0, nil])
        XCTAssertEqual(timeout.readings.map(\.placeholder), ["pairEmpty", "pairFailed"])
        XCTAssertNil(timeout.text)
        let failed = GameRules.whisperView(of: pending, set: set, oneLine: pair)
        XCTAssertEqual(failed, timeout)
        XCTAssertEqual(failed.h1, "whisperSlept")
        pair.whispered = pair.page.text
        let awake = Self.result(aloud: Array(repeating: false, count: 5), whisper: Array(repeating: true, count: 5), asleep: false)
        let loud = GameRules.whisperView(of: awake, set: set, oneLine: pair)
        XCTAssertEqual(loud.readings.last?.matches?.n, 5)
        XCTAssertEqual(loud.h1, "whisperWoke")
        XCTAssertEqual(loud.text, "whisperHint.woke")
        XCTAssertFalse(loud.stage.peeks.isEmpty)
        XCTAssertNotNil(GameRules.announce(from: timeout, to: loud, words: GameRules.words(for: .english)))
    }

    private func frames(_ game: FfiWhisperGame, count: Int, level: Double = -62, voiced: Bool = false) {
        for _ in 0..<count {
            _ = game.step(event: .frame(level: level, clipped: 0, voicing: voiced ? 0.9 : 0, isVoiced: voiced))
        }
    }

    private static func result(aloud: [Bool]?, whisper: [Bool]?, asleep: Bool = true) -> FfiWhisperView {
        FfiWhisperView(
            scene: .over, take: 1, of: 2, page: 0, pageCount: 1, delivery: .whispered,
            reedsAsleep: asleep, inked: 0, hint: nil, wind: 0,
            lines: [
                FfiWhisperLine(page: 0, delivery: .spoken, verdict: .spoken, height: 0.85, voicingRatio: 0.75, understood: aloud),
                FfiWhisperLine(page: 0, delivery: .whispered, verdict: asleep ? .slept : .woke,
                               height: asleep ? 0.92 : 0.45, voicingRatio: asleep ? 0.02 : 0.70, understood: whisper),
            ]
        )
    }

    /// Optional QA pictures. This fixture cannot open input or play sound,
    /// and the AppKit window never enters the window order.
    @MainActor
    func testOneLineOffscreenPictures() async throws {
        guard let path = ProcessInfo.processInfo.environment["RAMBLE_GAME_PICTURES"], !path.isEmpty else { return }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fixture = LinePicture()
        for language in [AppLanguage.english, .russian] {
            let ru = language == .russian
            fixture.whisperSets = gameWhisperSets(language: language.rawValue)
            fixture.stories = gameStories(language: language.rawValue)
            fixture.round = ru ? .whisper : .noise
            fixture.whisperView = nil
            fixture.oneLine = nil
            let width: CGFloat = ru ? 540 : 900
            let height: CGFloat = ru ? 650 : 770
            let shape = WindowShape(width: width, isListHidden: true, page: .game)
            let size = NSSize(width: width, height: height)
            let page = GamePage(game: fixture, leave: {}, shortcut: { _ in nil }, language: language, announcer: fixture)
                .frame(width: width, height: height)
                .background(Bauspiel.Palette.sheet)
                .environment(\.windowShape, shape)
                .environment(\.locale, language.locale)
                .environment(\.colorScheme, ru ? .dark : .light)
            let host = NSHostingView(rootView: page)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: ru ? .darkAqua : .aqua)
            window.contentView = host
            window.setContentSize(size)
            defer { window.contentView = nil }

            func draw(_ name: String) async throws {
                try await Task.sleep(for: .milliseconds(280))
                host.layoutSubtreeIfNeeded()
                XCTAssertFalse(window.isVisible)
                let picture = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: picture)
                let data = try XCTUnwrap(picture.representation(using: .png, properties: [:]))
                try data.write(to: folder.appending(path: "\(language.rawValue)-\(name).png"))
            }

            try await draw("front")
            let deck = try XCTUnwrap(fixture.whisperSets.first)
            var pair = try XCTUnwrap(WhisperPair(set: deck, previousMatches: 2))
            fixture.oneLine = pair
            fixture.round = .whisper
            let game = FfiWhisperGame(pages: [pair.page], language: deck.language)
            frames(game, count: 42)
            frames(game, count: 40, level: -22, voiced: true)
            _ = game.step(event: .next)
            _ = game.step(event: .written(take: 0, words: pair.page.text))
            frames(game, count: 20)
            fixture.whisperView = game.view()
            try await draw("whisper")
            pair.aloud = pair.page.text
            pair.whispered = ru ? "Пройди мимо барсука." : "Walk past a purple badger."
            frames(game, count: 40, level: -34)
            _ = game.step(event: .next)
            _ = game.step(event: .written(take: 1, words: pair.whispered))
            frames(game, count: 20)
            fixture.oneLine = pair
            fixture.whisperView = game.view()
            try await draw("comparison")
            pair.whispered = nil
            fixture.oneLine = pair
            fixture.whisperView = Self.result(aloud: Array(repeating: true, count: ru ? 4 : 5), whisper: nil)
            try await draw("unavailable")
        }
    }
}

@MainActor
@Observable
private final class LinePicture: GameRunning, AccessibilityAnnouncing {
    var round: GameRound = .whisper
    var stories: [FfiStory] = []
    var whisperSets: [FfiWhisperSet] = []
    var whisperView: FfiWhisperView?
    var oneLine: WhisperPair?
    let story = 0
    let view: FfiGameView? = nil
    let outcome: FfiGameOutcome? = nil
    let writing = 0
    let isStarting = false
    let problem: String? = nil
    func choose(_ story: Int) {}
    func begin() { XCTFail("This fixture never records") }
    func say(_ wish: GameWish) {}
    func overTheGoose() async -> GooseTexts? { nil }
    func leave() {}
    func wind() -> Double { 0 }
    func loud(_ guest: FfiGuest) -> Double { 0 }
    func announce(_ message: String, urgent: Bool) {}
    func playCue() {}
}
