import DictationCore
import Foundation
import RambleCore

/// The game as the page sees it.
@MainActor
protocol GameRunning: AnyObject {
    /// The stories in the app's language, and the one that is open or comes next.
    var stories: [FfiStory] { get }
    var story: Int { get }
    /// `nil` on the front page.
    var view: FfiGameView? { get }
    /// Known once the scene is `.over`.
    var outcome: FfiGameOutcome? { get }
    /// So many kept pages are still being written.
    var writing: Int { get }
    /// Begin or go on was pressed, and the microphone isn't open yet.
    var isStarting: Bool { get }
    /// Why the microphone didn't open or went away, as a sentence the app already has.
    var problem: String? { get }

    /// Another story, on the front page.
    func choose(_ story: Int)
    /// Opens the microphone and begins. After the end it begins the next story.
    func begin()
    func say(_ wish: GameWish)
    /// Once, at the end.
    func overTheGoose() async -> GooseTexts?
    /// Closes the microphone and the loudspeaker, forgets all sound.
    func leave()

    /// Both 0...1, asked for every picture.
    func wind() -> Double
    func loud(_ guest: FfiGuest) -> Double
}

enum GameWish: Equatable, Hashable, Sendable {
    case again, next, alone, halt, resume
}

struct GooseTexts: Equatable, Sendable {
    let withVoice: String
    let without: String
}

/// Everything the page reads from `GameRunning`, without `wind`.
/// Comparing two snapshots keeps 20 Hz wind frames from rebuilding the page.
struct GameSnapshot: Equatable, Sendable {
    let stories: [FfiStory]
    let story: Int
    let scene: FfiGameScene?
    let page: UInt32
    let of: UInt32
    let guests: [FfiGuest]
    let isNoisy: Bool
    let inked: UInt32
    let hint: String?
    let lines: [FfiGameLine]
    let outcome: FfiGameOutcome?
    let writing: Int
    let isStarting: Bool
    let problem: String?

    init(
        stories: [FfiStory] = [],
        story: Int = 0,
        view: FfiGameView? = nil,
        outcome: FfiGameOutcome? = nil,
        writing: Int = 0,
        isStarting: Bool = false,
        problem: String? = nil
    ) {
        self.stories = stories
        self.story = story
        self.scene = view?.scene
        self.page = view?.page ?? 0
        self.of = view?.of ?? 0
        self.guests = view?.guests ?? []
        self.isNoisy = view?.isNoisy ?? false
        self.inked = view?.inked ?? 0
        self.hint = view?.hint
        self.lines = view?.lines ?? []
        self.outcome = outcome
        self.writing = writing
        self.isStarting = isStarting
        self.problem = problem
    }

    var currentStory: FfiStory? {
        guard !stories.isEmpty else { return nil }
        return stories[max(0, min(stories.count - 1, story))]
    }

    /// Reconstructs a `FfiGameView` with `wind = 0` when a story is underway.
    var gameView: FfiGameView? {
        guard let scene else { return nil }
        return FfiGameView(
            scene: scene,
            page: page,
            of: of,
            guests: guests,
            isNoisy: isNoisy,
            inked: inked,
            hint: hint,
            wind: 0,
            lines: lines
        )
    }
}

/// What the game page shows now: words, face, buttons, stage and state for
/// VoiceOver. Plain values and no SwiftUI.
struct GameScreen: Equatable, Sendable {
    enum Scene: Equatable, Sendable {
        case front, room, comes, missing, page, done, paused, over
    }

    enum FrontItem: Equatable, Sendable {
        case text(String)
        case story(String)
    }

    struct Word: Equatable, Sendable {
        let text: String
        let isWord: Bool
        let isInk: Bool
    }

    enum ButtonKind: Equatable, Sendable {
        case ink, soft, quiet
    }

    enum Action: Equatable, Sendable {
        case begin, leave, again, next, alone, resume, nextStory, keepPicture
    }

    struct Button: Equatable, Sendable, Identifiable {
        let id: String
        let kind: ButtonKind
        let action: Action
        var isBusy = false
        var isDisabled = false
    }

    struct Count: Equatable, Sendable {
        let id: String
        let n: Int?
        let of: Int?

        init(id: String, n: Int? = nil, of: Int? = nil) {
            self.id = id
            self.n = n
            self.of = of
        }
    }

    struct Goose: Equatable, Sendable {
        let withLabel: String
        let withText: String
        let withoutLabel: String
        let withoutText: String
    }

    struct Stage: Equatable, Sendable {
        let guests: [FfiGuest]
        let playing: [FfiGuest]
        let peeks: [FfiGuest: Double]
    }

    var scene: Scene = .front
    var face: GameFace?
    var cue: String?
    var h1: String?
    var beaten: String?
    var text: String?
    var texts: [FrontItem] = []
    var pageIndex: Int?
    var pageText = ""
    var words: [Word] = []
    var hint: String?
    var hasHintRoom = false
    var showPages = false
    var showCornerLeave = false
    var of = 12
    var lines: [FfiGameLine] = []
    var isCounting = false
    var count: Count?
    var unwritten: Count?
    var goose: Goose?
    var buttons: [Button] = []
    var small: String?
    var isLive = false
    var stage = Stage(guests: [], playing: [], peeks: [:])
    var problem: String?
    var verdict: FfiVerdict?
    var guest: FfiGuest?
}

/// The words and figures placed on the saved picture.
struct GameCardContent: Equatable, Sendable {
    let lines: [FfiGameLine]
    let beaten: [FfiGuest]
    let title: String
    let head: String
    let text: String
    let game: String
}

/// What the game page decides, without SwiftUI: doors, scenes, words, buttons,
/// VoiceOver announcements and picture text. Port of `game-rules.mjs`.
enum GameRules {
    /// Who makes noise, in the order in which they join in.
    static let guests: [FfiGuest] = [.radio, .cafe, .neighbours, .band, .goose]
    /// Seconds to wait at the end while a page is still being written.
    static let countingWait: TimeInterval = 10

    private static let cachedWords = GameWordCache()
    private static let sentenceStops: Set<Character> = [".", "?", "!", "…"]

    /// Only English and Russian have stories and words.
    static func supports(_ language: AppLanguage) -> Bool {
        language == .english || language == .russian
    }

    /// Whether either door to the game is shown: the voice is known, both
    /// models are ready, and the app speaks English or Russian.
    static func mayPlay(
        knowsVoice: Bool,
        voiceModelReady: Bool,
        speechModelReady: Bool,
        language: AppLanguage
    ) -> Bool {
        knowsVoice && voiceModelReady && speechModelReady && supports(language)
    }

    /// Every string the game says in `language`, cached per language from `gameWords`.
    static func words(for language: AppLanguage) -> [String: String] {
        guard supports(language) else { return [:] }
        return cachedWords[language]
    }

    /// The label of the door to the game, or `nil` in languages without stories.
    static func doorLabel(language: AppLanguage) -> String? {
        guard supports(language), let label = words(for: language)["door"], !label.isEmpty else { return nil }
        return label
    }

    /// The key suffix used for `guest` in `gameWords` (`comes.*`, `missing.*`, `beaten.*`).
    static func key(of guest: FfiGuest) -> String {
        switch guest {
        case .radio: "radio"
        case .cafe: "cafe"
        case .neighbours: "neighbours"
        case .band: "band"
        case .goose: "goose"
        }
    }

    static func beatenKey(_ beaten: FfiBeaten) -> String {
        switch beaten {
        case .quiet: "beaten.quiet"
        case let .by(guest): "beaten.\(key(of: guest))"
        }
    }

    /// Whether every guest was out-read.
    static func isAllBeaten(_ beaten: [FfiGuest]) -> Bool {
        guests.allSatisfy(beaten.contains)
    }

    /// The heading at the end: all five beaten, all but the goose, or anything else.
    static func endHeading(beaten: [FfiGuest]) -> String {
        if isAllBeaten(beaten) { return "endAll" }
        if guests.dropLast().allSatisfy(beaten.contains), !beaten.contains(.goose) { return "endGoose" }
        return "endSome"
    }

    /// Cuts a template at `{name}` so a placeholder can become a control or value.
    static func splitTemplate(_ template: String) -> [String] {
        var pieces: [String] = []
        var literalStart = template.startIndex
        var cursor = template.startIndex

        while cursor < template.endIndex {
            if template[cursor] == "{" {
                var nameEnd = template.index(after: cursor)
                while nameEnd < template.endIndex, isPlaceholderCharacter(template[nameEnd]) {
                    nameEnd = template.index(after: nameEnd)
                }
                if nameEnd > template.index(after: cursor),
                   nameEnd < template.endIndex,
                   template[nameEnd] == "}"
                {
                    if literalStart < cursor {
                        pieces.append(String(template[literalStart..<cursor]))
                    }
                    let afterBrace = template.index(after: nameEnd)
                    pieces.append(String(template[cursor..<afterBrace]))
                    cursor = afterBrace
                    literalStart = afterBrace
                    continue
                }
            }
            cursor = template.index(after: cursor)
        }
        if literalStart < template.endIndex {
            pieces.append(String(template[literalStart..<template.endIndex]))
        }
        return pieces
    }

    /// Replaces each `{name}` placeholder with its value in a single pass.
    static func fill(_ template: String, _ values: [String: String]) -> String {
        guard !values.isEmpty else { return template }
        return splitTemplate(template).map { piece in
            guard piece.hasPrefix("{"), piece.hasSuffix("}"), piece.count > 2 else { return piece }
            let name = String(piece.dropFirst().dropLast())
            return values[name] ?? piece
        }.joined()
    }

    static func say(_ id: String, in words: [String: String], values: [String: String] = [:]) -> String {
        let raw = words[id] ?? ""
        return values.isEmpty ? raw : fill(raw, values)
    }

    static func formatCount(
        _ part: GameScreen.Count?,
        in words: [String: String],
        number: (Int) -> String = { String($0) }
    ) -> String {
        guard let part else { return "" }
        var values: [String: String] = [:]
        if let n = part.n { values["n"] = number(n) }
        if let of = part.of { values["of"] = number(of) }
        return say(part.id, in: words, values: values)
    }

    /// The label of the story chooser, taken from `words.story` without its placeholder.
    static func storyLabel(_ template: String) -> String {
        var text = template
        while let range = text.range(of: "{word}") {
            var start = range.lowerBound
            while start > text.startIndex, text[text.index(before: start)].isWhitespace {
                start = text.index(before: start)
            }
            var end = range.upperBound
            while end < text.endIndex, text[end].isWhitespace {
                end = text.index(after: end)
            }
            text.removeSubrange(start..<end)
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = text.last, last == ":" || last == "：" || last.isWhitespace {
            text.removeLast()
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Tokens of a story page, keeping spaces intact. While reading, the first
    /// `inked` words are ink; once done, understood words stay ink and the rest
    /// go pale (before recognition finishes, a page that came through is all ink).
    static func pageWords(
        _ text: String,
        scene: GameScreen.Scene = .page,
        verdict: FfiVerdict? = nil,
        inked: Int = 0,
        understood: [Bool]? = nil
    ) -> [GameScreen.Word] {
        var tokens: [GameScreen.Word] = []
        var wordIndex = 0
        var start = text.startIndex

        while start < text.endIndex {
            let isSpace = text[start].isWhitespace
            var end = text.index(after: start)
            while end < text.endIndex, text[end].isWhitespace == isSpace {
                end = text.index(after: end)
            }
            let part = String(text[start..<end])
            if isSpace {
                tokens.append(GameScreen.Word(text: part, isWord: false, isInk: false))
            } else {
                var isInk = wordIndex < inked
                if scene == .done {
                    if let understood {
                        isInk = wordIndex < understood.count ? understood[wordIndex] : false
                    } else if verdict == .through {
                        isInk = true
                    }
                }
                tokens.append(GameScreen.Word(text: part, isWord: true, isInk: isInk))
                wordIndex += 1
            }
            start = end
        }
        return tokens
    }

    /// The two texts at the end, as in the café after the lesson: what Ramble
    /// wrote with the voice over the goose, and what it wrote of the same sound
    /// without.
    static func gooseDisplay(_ goose: GooseTexts?) -> GameScreen.Goose? {
        guard let goose, hasWords(goose.withVoice) else { return nil }
        if hasWords(goose.without) {
            return GameScreen.Goose(
                withLabel: "endWith",
                withText: goose.withVoice,
                withoutLabel: "endWithout",
                withoutText: goose.without
            )
        }
        return GameScreen.Goose(
            withLabel: "endWith",
            withText: goose.withVoice,
            withoutLabel: "endWithoutNothing",
            withoutText: ""
        )
    }

    /// What the page shows now. `view` is the latest `FfiGameView`, or `nil` on
    /// the front page before a story starts.
    static func view(
        of view: FfiGameView?,
        story: FfiStory?,
        outcome: FfiGameOutcome? = nil,
        writing: Int = 0,
        goose: GooseTexts? = nil,
        problem: String? = nil,
        isTimedOut: Bool = false,
        isStarting: Bool = false
    ) -> GameScreen {
        let pages = story?.pages ?? []
        let total = view.map { Int($0.of) } ?? (pages.isEmpty ? 12 : pages.count)
        let lines = view?.lines ?? []
        var screen = GameScreen(of: total, lines: lines)

        guard let view else {
            screen.scene = .front
            screen.h1 = "front"
            screen.texts = [
                .text("frontText"),
                .story("story"),
                .text("frontSpeakers"),
            ]
            screen.small = "frontPrivacy"
            screen.problem = problem
            screen.buttons = [
                GameScreen.Button(id: "begin", kind: .ink, action: .begin, isBusy: isStarting),
                GameScreen.Button(id: "notNow", kind: .quiet, action: .leave),
            ]
            screen.stage = GameScreen.Stage(guests: [.goose], playing: [], peeks: [.goose: 0.94])
            return screen
        }

        let playing = view.isNoisy ? view.guests : []

        switch view.scene {
        case .room:
            screen.scene = .room
            screen.face = .hushes
            screen.cue = "listen"
            screen.h1 = "roomTitle"
            screen.text = "roomText"
            screen.hint = view.hint
            screen.hasHintRoom = true
            screen.showPages = true
            screen.showCornerLeave = true
            screen.isLive = true
            screen.stage = GameScreen.Stage(guests: [], playing: [], peeks: [:])
            return screen

        case let .comes(guest, beaten):
            screen.scene = .comes
            screen.face = .hushes
            screen.cue = "listen"
            screen.guest = guest
            screen.beaten = beaten.map(beatenKey)
            screen.h1 = "comes.\(key(of: guest))"
            screen.hint = view.hint
            screen.hasHintRoom = true
            screen.showPages = true
            screen.showCornerLeave = true
            screen.isLive = true
            screen.stage = GameScreen.Stage(guests: view.guests, playing: playing, peeks: [:])
            return screen

        case let .missing(guest):
            screen.scene = .missing
            screen.face = .sighs
            screen.cue = "trouble"
            screen.guest = guest
            screen.h1 = "missing.\(key(of: guest))"
            screen.text = "missingText"
            screen.hint = view.hint
            screen.hasHintRoom = true
            screen.showPages = true
            screen.showCornerLeave = true
            screen.buttons = [GameScreen.Button(id: "alone", kind: .soft, action: .alone)]
            screen.isLive = true
            screen.stage = GameScreen.Stage(guests: view.guests, playing: playing, peeks: [:])
            return screen

        case .page:
            let pageIndex = pages.isEmpty ? 0 : max(0, min(pages.count - 1, Int(view.page)))
            let pageText = pageIndex < pages.count ? pages[pageIndex] : ""
            screen.scene = .page
            screen.face = .talks
            screen.cue = "readAloud"
            screen.pageIndex = pageIndex
            screen.pageText = pageText
            screen.words = pageWords(pageText, scene: .page, inked: Int(view.inked))
            screen.hint = view.hint
            screen.hasHintRoom = true
            screen.showPages = true
            screen.showCornerLeave = true
            screen.buttons = [
                GameScreen.Button(id: "again", kind: .soft, action: .again),
                GameScreen.Button(id: "next", kind: .soft, action: .next),
            ]
            screen.isLive = true
            screen.stage = GameScreen.Stage(guests: view.guests, playing: playing, peeks: [:])
            return screen

        case let .done(verdict):
            // The page that just finished is always the last entry in `lines`.
            let rawIndex = lines.isEmpty ? Int(view.page) : lines.count - 1
            let pageIndex = pages.isEmpty ? 0 : max(0, min(pages.count - 1, rawIndex))
            let pageText = pageIndex < pages.count ? pages[pageIndex] : ""
            let doneLine: FfiGameLine? = rawIndex < lines.count ? lines[rawIndex] : lines.last
            screen.scene = .done
            screen.face = verdict == .through ? .smiles : .sighs
            screen.cue = verdict == .through ? "through" : "lost"
            screen.verdict = verdict
            screen.pageIndex = pageIndex
            screen.pageText = pageText
            screen.words = pageWords(
                pageText,
                scene: .done,
                verdict: verdict,
                inked: Int(view.inked),
                understood: doneLine?.understood
            )
            screen.hint = view.hint
            screen.hasHintRoom = true
            screen.showPages = true
            screen.showCornerLeave = true
            screen.isLive = true
            screen.stage = GameScreen.Stage(guests: view.guests, playing: playing, peeks: [:])
            return screen

        case .paused:
            screen.scene = .paused
            screen.h1 = "paused"
            screen.text = "pausedText"
            screen.problem = problem
            screen.showPages = true
            screen.buttons = [
                GameScreen.Button(id: "go", kind: .ink, action: .resume, isBusy: isStarting),
                GameScreen.Button(id: "leave", kind: .quiet, action: .leave),
            ]
            screen.stage = GameScreen.Stage(guests: view.guests, playing: [], peeks: [:])
            return screen

        case .over:
            let finalOutcome = outcome ?? FfiGameOutcome(understood: 0, words: 0, unwritten: 0, beaten: [])
            let pending = max(0, writing)
            let isCounting = pending > 0 && !isTimedOut
            // In `FfiGame.outcome()`, `unwritten` already counts every line
            // whose `understood` is `nil` (both failed and still being written).
            // Taking `max` avoids double-counting while still honouring `writing`.
            let missingPages = isCounting ? 0 : max(Int(finalOutcome.unwritten), pending)
            screen.scene = .over
            screen.h1 = endHeading(beaten: finalOutcome.beaten)
            screen.isCounting = isCounting
            if isCounting {
                screen.count = GameScreen.Count(id: "counting")
            } else if finalOutcome.words > 0 {
                screen.count = GameScreen.Count(
                    id: "endText",
                    n: Int(finalOutcome.understood),
                    of: Int(finalOutcome.words)
                )
            }
            if missingPages > 0 {
                screen.unwritten = GameScreen.Count(id: "endUnwritten", n: missingPages)
            }
            screen.goose = gooseDisplay(goose)
            screen.problem = problem
            screen.small = "credits"
            screen.buttons = [
                GameScreen.Button(id: "nextStory", kind: .ink, action: .nextStory, isBusy: isStarting),
                GameScreen.Button(id: "keepPicture", kind: .soft, action: .keepPicture, isDisabled: isCounting),
                GameScreen.Button(id: "done", kind: .quiet, action: .leave),
            ]
            screen.stage = GameScreen.Stage(guests: view.guests, playing: [], peeks: [:])
            return screen
        }
    }

    /// What VoiceOver should hear on the transition from `prev` to `next`, or
    /// `nil` when nothing new should be read (never for individual inked words,
    /// wind or loudness updates).
    static func announce(
        from prev: GameScreen?,
        to next: GameScreen,
        words: [String: String],
        number: (Int) -> String = { String($0) }
    ) -> String? {
        func spoken(_ id: String?) -> String? {
            guard let id else { return nil }
            let text = say(id, in: words)
            return text.isEmpty ? nil : text
        }

        let isNewScene = prev == nil || prev?.scene != next.scene

        switch next.scene {
        case .front:
            if let problem = next.problem, !problem.isEmpty, problem != prev?.problem { return problem }
            return nil

        case .room:
            if isNewScene { return joinSpoken([spoken(next.cue), spoken(next.h1), spoken(next.text)]) }
            if let hint = next.hint, hint != prev?.hint { return spoken(hint) }
            return nil

        case .comes:
            if isNewScene || prev?.guest != next.guest {
                return joinSpoken([spoken(next.cue), spoken(next.beaten), spoken(next.h1)])
            }
            if let hint = next.hint, hint != prev?.hint { return spoken(hint) }
            return nil

        case .missing:
            if isNewScene || prev?.guest != next.guest {
                return joinSpoken([spoken(next.h1), spoken(next.text)])
            }
            if let hint = next.hint, hint != prev?.hint { return spoken(hint) }
            return nil

        case .page:
            if isNewScene || prev?.pageIndex != next.pageIndex {
                return joinSpoken([spoken(next.hint), spoken(next.cue), next.pageText])
            }
            if let hint = next.hint, hint != prev?.hint { return spoken(hint) }
            return nil

        case .done:
            if isNewScene || prev?.verdict != next.verdict || prev?.pageIndex != next.pageIndex {
                return spoken(next.cue)
            }
            return nil

        case .paused:
            if isNewScene {
                let detail = next.problem.flatMap { $0.isEmpty ? nil : $0 } ?? spoken(next.text)
                return joinSpoken([spoken(next.h1), detail])
            }
            if let problem = next.problem, !problem.isEmpty, problem != prev?.problem { return problem }
            return nil

        case .over:
            let counts = joinSpoken([
                formatCount(next.count, in: words, number: number),
                formatCount(next.unwritten, in: words, number: number),
            ])
            if isNewScene { return joinSpoken([spoken(next.h1), counts]) }
            if prev?.isCounting == true, !next.isCounting {
                return joinSpoken([next.h1 != prev?.h1 ? spoken(next.h1) : nil, counts])
            }
            if let problem = next.problem, !problem.isEmpty, problem != prev?.problem { return problem }
            return nil
        }
    }

    /// The words and figures placed on the saved picture.
    static func cardContent(
        outcome: FfiGameOutcome?,
        story: FfiStory?,
        lines: [FfiGameLine],
        words: [String: String],
        number: (Int) -> String = { String($0) }
    ) -> GameCardContent {
        let beaten = outcome?.beaten ?? []
        let head = say(isAllBeaten(beaten) ? "cardAll" : "cardSome", in: words)
        let text: String = if let outcome, outcome.words > 0 {
            say(
                "cardWords",
                in: words,
                values: ["n": number(Int(outcome.understood)), "of": number(Int(outcome.words))]
            )
        } else {
            ""
        }
        return GameCardContent(
            lines: lines,
            beaten: beaten,
            title: story?.title ?? "",
            head: head,
            text: text,
            game: say("title", in: words)
        )
    }

    /// Default filename offered when saving the end-of-story picture.
    static func pictureFileName(game: String) -> String {
        let cleaned = game
            .replacingOccurrences(of: "/", with: " ")
            .replacingOccurrences(of: ":", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(cleaned.isEmpty ? "Ramble" : cleaned).png"
    }

    private static func hasWords(_ text: String) -> Bool {
        text.contains { $0.isLetter || $0.isNumber }
    }

    private static func isPlaceholderCharacter(_ character: Character) -> Bool {
        guard character.isASCII else { return false }
        return character.isLetter || character.isNumber || character == "_"
    }

    /// Joins pieces for VoiceOver, ending bare cues with a stop so they don't
    /// run into the next sentence.
    private static func joinSpoken(_ parts: [String?]) -> String? {
        let clean = parts
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !clean.isEmpty else { return nil }
        return clean.enumerated().map { index, piece in
            if index < clean.count - 1, let last = piece.last, !sentenceStops.contains(last) {
                return piece + "."
            }
            return piece
        }.joined(separator: " ")
    }
}

/// Caches `gameWords(language:)` per language so SwiftUI renders never
/// cross the FFI boundary repeatedly. Same pattern as `LanguageBundles`.
private final class GameWordCache: @unchecked Sendable {
    private let lock = NSLock()
    private var found: [AppLanguage: [String: String]] = [:]

    subscript(language: AppLanguage) -> [String: String] {
        lock.lock()
        defer { lock.unlock() }
        if let known = found[language] { return known }
        let loaded = gameWords(language: language.rawValue)
        found[language] = loaded
        return loaded
    }
}
