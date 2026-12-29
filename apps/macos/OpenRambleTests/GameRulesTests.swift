import AppKit
import Carbon.HIToolbox
import DictationCore
import Foundation
import Observation
import RambleCore
import SwiftUI
import XCTest

/// What the page of Reed aloud decides, without SwiftUI: doors, scenes, words,
/// buttons, VoiceOver announcements, card text and window place.
/// Port of `apps/desktop/tests/game-rules.test.mjs`.
final class GameRulesTests: XCTestCase {
    private static let englishWords: [String: String] = [
        "again": "Again",
        "alone": "Go on without noise",
        "beaten.quiet": "Loud and clear.",
        "beaten.radio": "The radio is jealous.",
        "begin": "Begin",
        "cardAll": "The goose respects me now.",
        "cardSome": "I read to the end.",
        "cardWords": "{n} of {of} words, over a goose.",
        "comes.radio": "The radio joins in.",
        "counting": "Ramble is still writing.",
        "credits": "Music: Josh Woodward, CC BY 4.0, shortened.",
        "done": "Done",
        "door": "Out-read a goose",
        "endAll": "The goose respects you now.",
        "endGoose": "The goose won this time.",
        "endSome": "You read to the end.",
        "endText": "Ramble understood {n} of {of} words.",
        "endUnwritten": "It could not write {n} of the pages.",
        "endWith": "Over the goose, Ramble wrote",
        "endWithout": "Without knowing your voice",
        "endWithoutNothing": "Without knowing your voice it would have written nothing.",
        "front": "Can Ramble hear you over a goose?",
        "frontPrivacy": "Your voice stays on this computer and is gone when you leave the page.",
        "frontSpeakers": "It plays noise through your speakers, so take headphones off.",
        "frontText": "Read a silly story aloud. After every second page somebody noisier joins in. It takes about two minutes.",
        "go": "Continue",
        "keepPicture": "Save the picture",
        "leave": "Finish",
        "listen": "Say nothing for a moment",
        "lost": "That one got lost",
        "lost.radio": "The radio was louder. Once more, a little closer.",
        "louder": "A little louder, please.",
        "missing.radio": "I can’t hear the radio.",
        "missingText": "Turn the sound of this device up.",
        "next": "Next",
        "nextStory": "Next story",
        "notNow": "Not now",
        "nudge": "Your turn: read the words above.",
        "paused": "Paused. The microphone is closed.",
        "pausedText": "The page starts again from the top.",
        "readAloud": "Read aloud",
        "roomText": "Talk as you always do. Nobody has to shout here.",
        "roomTitle": "First, a quiet room.",
        "story": "Your story: {word}",
        "through": "That came through",
        "title": "Reed aloud",
        "trouble": "One moment",
    ]

    private static let story = FfiStory(
        id: "lift",
        title: "The goose in the lift",
        pages: [
            "Write to the landlord that there is a goose in the lift.",
            "Add that it isn't aggressive.",
            "Don't call it a problem.",
        ]
    )

    private func makeView(
        scene: FfiGameScene,
        page: UInt32 = 0,
        of: UInt32 = 12,
        guests: [FfiGuest] = [],
        isNoisy: Bool = false,
        inked: UInt32 = 0,
        hint: String? = nil,
        wind: Double = 0,
        lines: [FfiGameLine] = []
    ) -> FfiGameView {
        FfiGameView(
            scene: scene,
            page: page,
            of: of,
            guests: guests,
            isNoisy: isNoisy,
            inked: inked,
            hint: hint,
            wind: wind,
            lines: lines
        )
    }

    // MARK: - The two doors

    func testTheTwoDoorsOpenOnlyWhenVoiceBothModelsAndLanguageAllowIt() {
        XCTAssertTrue(GameRules.mayPlay(
            knowsVoice: true, voiceModelReady: true, speechModelReady: true, language: .english
        ))
        XCTAssertTrue(GameRules.mayPlay(
            knowsVoice: true, voiceModelReady: true, speechModelReady: true, language: .russian
        ))

        XCTAssertFalse(GameRules.mayPlay(
            knowsVoice: false, voiceModelReady: true, speechModelReady: true, language: .english
        ))
        XCTAssertFalse(GameRules.mayPlay(
            knowsVoice: true, voiceModelReady: false, speechModelReady: true, language: .english
        ))
        XCTAssertFalse(GameRules.mayPlay(
            knowsVoice: true, voiceModelReady: true, speechModelReady: false, language: .english
        ))
        for language in AppLanguage.allCases where language != .english && language != .russian {
            XCTAssertFalse(
                GameRules.mayPlay(
                    knowsVoice: true, voiceModelReady: true, speechModelReady: true, language: language
                ),
                language.rawValue
            )
            XCTAssertNil(GameRules.doorLabel(language: language), language.rawValue)
        }
        XCTAssertEqual(GameRules.doorLabel(language: .english), "Out-read a goose")
        XCTAssertEqual(GameRules.doorLabel(language: .russian), "Перечитать гуся")
    }

    // MARK: - The eight scenes

    func testFrontShowsStorySpeakersPrivacyGooseInReedsAndInkBegin() {
        let screen = GameRules.view(of: nil, story: Self.story)
        XCTAssertEqual(screen.scene, .front)
        XCTAssertEqual(screen.h1, "front")
        XCTAssertEqual(screen.texts, [.text("frontText"), .story("story"), .text("frontSpeakers")])
        XCTAssertEqual(screen.small, "frontPrivacy")
        XCTAssertNil(screen.face)
        XCTAssertFalse(screen.showPages)
        XCTAssertFalse(screen.showCornerLeave)
        XCTAssertFalse(screen.isLive)
        XCTAssertEqual(screen.stage, GameScreen.Stage(guests: [.goose], playing: [], peeks: [.goose: 0.94]))
        XCTAssertEqual(screen.buttons, [
            GameScreen.Button(id: "begin", kind: .ink, action: .begin, isBusy: false),
            GameScreen.Button(id: "notNow", kind: .quiet, action: .leave),
        ])
        XCTAssertTrue(GameRules.view(of: nil, story: Self.story, isStarting: true).buttons[0].isBusy)
    }

    func testRoomHushesWithOpenMicrophoneTopReedsAndNoBottomPills() {
        let screen = GameRules.view(of: makeView(scene: .room), story: Self.story)
        XCTAssertEqual(screen.scene, .room)
        XCTAssertEqual(screen.face, .hushes)
        XCTAssertEqual(screen.cue, "listen")
        XCTAssertEqual(screen.h1, "roomTitle")
        XCTAssertEqual(screen.text, "roomText")
        XCTAssertTrue(screen.hasHintRoom)
        XCTAssertTrue(screen.showPages)
        XCTAssertTrue(screen.showCornerLeave)
        XCTAssertTrue(screen.isLive)
        XCTAssertEqual(screen.buttons, [])
        XCTAssertEqual(screen.stage, GameScreen.Stage(guests: [], playing: [], peeks: [:]))
    }

    func testComesShowsTheBeatenLineWhenPresentAndRaisesTheNewGuest() {
        let screen = GameRules.view(
            of: makeView(
                scene: .comes(guest: .radio, beaten: .quiet),
                page: 2,
                guests: [.radio],
                isNoisy: true,
                hint: "louder"
            ),
            story: Self.story
        )
        XCTAssertEqual(screen.scene, .comes)
        XCTAssertEqual(screen.face, .hushes)
        XCTAssertEqual(screen.cue, "listen")
        XCTAssertEqual(screen.beaten, "beaten.quiet")
        XCTAssertEqual(screen.h1, "comes.radio")
        XCTAssertEqual(screen.hint, "louder")
        XCTAssertEqual(screen.stage.guests, [.radio])
        XCTAssertEqual(screen.stage.playing, [.radio])
        XCTAssertTrue(screen.isLive)

        let beatenByRadio = GameRules.view(
            of: makeView(
                scene: .comes(guest: .cafe, beaten: .by(guest: .radio)),
                guests: [.radio, .cafe],
                isNoisy: true
            ),
            story: Self.story
        )
        XCTAssertEqual(beatenByRadio.beaten, "beaten.radio")
        XCTAssertEqual(beatenByRadio.h1, "comes.cafe")

        let withoutBeaten = GameRules.view(
            of: makeView(
                scene: .comes(guest: .cafe, beaten: nil),
                guests: [.radio, .cafe],
                isNoisy: false
            ),
            story: Self.story
        )
        XCTAssertNil(withoutBeaten.beaten)
        XCTAssertEqual(withoutBeaten.stage.playing, [])
    }

    func testMissingOffersOneSoftPillToGoOnWithoutNoise() {
        let screen = GameRules.view(
            of: makeView(scene: .missing(guest: .radio), guests: [.radio], isNoisy: true),
            story: Self.story
        )
        XCTAssertEqual(screen.scene, .missing)
        XCTAssertEqual(screen.face, .sighs)
        XCTAssertEqual(screen.cue, "trouble")
        XCTAssertEqual(screen.h1, "missing.radio")
        XCTAssertEqual(screen.text, "missingText")
        XCTAssertTrue(screen.showPages)
        XCTAssertTrue(screen.showCornerLeave)
        XCTAssertEqual(screen.buttons, [GameScreen.Button(id: "alone", kind: .soft, action: .alone)])
        XCTAssertTrue(screen.isLive)
    }

    func testPageInksWordsByCountReservesHintRoomAndShowsTwoSoftPills() {
        let screen = GameRules.view(
            of: makeView(scene: .page, page: 0, inked: 4, hint: "nudge"),
            story: Self.story
        )
        XCTAssertEqual(screen.scene, .page)
        XCTAssertEqual(screen.face, .talks)
        XCTAssertEqual(screen.cue, "readAloud")
        XCTAssertTrue(screen.hasHintRoom)
        XCTAssertEqual(screen.hint, "nudge")
        XCTAssertTrue(screen.isLive)
        XCTAssertEqual(screen.buttons, [
            GameScreen.Button(id: "again", kind: .soft, action: .again),
            GameScreen.Button(id: "next", kind: .soft, action: .next),
        ])
        let words = screen.words.filter(\.isWord)
        XCTAssertEqual(words.count, 12)
        XCTAssertEqual(
            words.map(\.isInk),
            [true, true, true, true, false, false, false, false, false, false, false, false]
        )
        XCTAssertEqual(screen.words.map(\.text).joined(), Self.story.pages[0])
    }

    func testDoneSmilesOrSighsThenKeepsUnderstoodWordsInkAndTurnsMissedPale() {
        let beforeWords = GameRules.view(
            of: makeView(
                scene: .done(verdict: .through),
                page: 1,
                inked: 3,
                lines: [FfiGameLine(verdict: .through, height: 0.8, guests: [], understood: nil)]
            ),
            story: Self.story
        )
        XCTAssertEqual(beforeWords.face, .smiles)
        XCTAssertEqual(beforeWords.cue, "through")
        XCTAssertEqual(beforeWords.pageIndex, 0, "done shows the page that just finished, even if page moved on")
        XCTAssertTrue(beforeWords.words.filter(\.isWord).allSatisfy(\.isInk), "all ink while waiting for recognition")
        XCTAssertEqual(beforeWords.buttons, [])

        let mask = [true, true, false, true, true, true, false, true, true, true, true, true]
        let afterWords = GameRules.view(
            of: makeView(
                scene: .done(verdict: .through),
                page: 0,
                inked: 12,
                lines: [FfiGameLine(verdict: .through, height: 0.82, guests: [], understood: mask)]
            ),
            story: Self.story
        )
        XCTAssertEqual(afterWords.words.filter(\.isWord).map(\.isInk), mask)

        let lost = GameRules.view(
            of: makeView(
                scene: .done(verdict: .lost),
                page: 1,
                inked: 2,
                lines: [
                    FfiGameLine(verdict: .through, height: 0.9, guests: [], understood: mask),
                    FfiGameLine(verdict: .lost, height: 0.2, guests: [], understood: nil),
                ]
            ),
            story: Self.story
        )
        XCTAssertEqual(lost.face, .sighs)
        XCTAssertEqual(lost.cue, "lost")
        XCTAssertEqual(lost.pageIndex, 1)
        XCTAssertEqual(lost.words.filter(\.isWord).map(\.isInk), [true, true, false, false, false])
    }

    func testPausedClosesMicrophoneShowsTopReedsInkContinueAndProblem() {
        let problem = "Ramble cannot find a microphone."
        let screen = GameRules.view(
            of: makeView(scene: .paused, page: 3, guests: [.radio], isNoisy: true),
            story: Self.story,
            problem: problem
        )
        XCTAssertNil(screen.face)
        XCTAssertEqual(screen.h1, "paused")
        XCTAssertEqual(screen.text, "pausedText")
        XCTAssertEqual(screen.problem, problem)
        XCTAssertTrue(screen.showPages)
        XCTAssertFalse(screen.showCornerLeave)
        XCTAssertFalse(screen.isLive)
        XCTAssertEqual(screen.stage.playing, [])
        XCTAssertEqual(screen.buttons, [
            GameScreen.Button(id: "go", kind: .ink, action: .resume, isBusy: false),
            GameScreen.Button(id: "leave", kind: .quiet, action: .leave),
        ])
    }

    func testEndPicksEndAllEndGooseOrEndSomeFromBeatenGuests() {
        XCTAssertEqual(GameRules.endHeading(beaten: [.radio, .cafe, .neighbours, .band, .goose]), "endAll")
        XCTAssertEqual(GameRules.endHeading(beaten: [.radio, .cafe, .neighbours, .band]), "endGoose")
        XCTAssertEqual(GameRules.endHeading(beaten: [.radio, .cafe, .goose]), "endSome")
        XCTAssertEqual(GameRules.endHeading(beaten: []), "endSome")
    }

    func testEndHandlesCountingTenSecondTimeoutUnwrittenPagesAndGooseTexts() {
        let overView = makeView(scene: .over, page: 11, guests: GameRules.guests)
        // `FfiGame.outcome().unwritten` already counts pages still being written.
        let outcome = FfiGameOutcome(understood: 120, words: 140, unwritten: 2, beaten: GameRules.guests)

        let counting = GameRules.view(of: overView, story: Self.story, outcome: outcome, writing: 2)
        XCTAssertEqual(counting.h1, "endAll")
        XCTAssertTrue(counting.isCounting)
        XCTAssertEqual(counting.count, GameScreen.Count(id: "counting"))
        XCTAssertNil(counting.unwritten)
        XCTAssertFalse(counting.showPages)
        XCTAssertFalse(counting.showCornerLeave)
        XCTAssertEqual(counting.small, "credits")
        XCTAssertFalse(counting.isLive)
        XCTAssertEqual(counting.buttons, [
            GameScreen.Button(id: "nextStory", kind: .ink, action: .nextStory, isBusy: false),
            GameScreen.Button(id: "keepPicture", kind: .soft, action: .keepPicture, isDisabled: true),
            GameScreen.Button(id: "done", kind: .quiet, action: .leave),
        ])

        let timedOut = GameRules.view(of: overView, story: Self.story, outcome: outcome, writing: 2, isTimedOut: true)
        XCTAssertFalse(timedOut.isCounting)
        XCTAssertEqual(timedOut.count, GameScreen.Count(id: "endText", n: 120, of: 140))
        XCTAssertEqual(timedOut.unwritten, GameScreen.Count(id: "endUnwritten", n: 2))
        XCTAssertFalse(timedOut.buttons[1].isDisabled)

        // One failed page plus two still writing: unwritten in FfiGame is 3, never double-counted as 5.
        let mixed = GameRules.view(
            of: overView,
            story: Self.story,
            outcome: FfiGameOutcome(understood: 100, words: 120, unwritten: 3, beaten: GameRules.guests),
            writing: 2,
            isTimedOut: true
        )
        XCTAssertEqual(mixed.unwritten, GameScreen.Count(id: "endUnwritten", n: 3))

        // Synthetic outcome with unwritten == 0 still counts timed-out writing pages.
        let synthetic = GameRules.view(
            of: overView,
            story: Self.story,
            outcome: FfiGameOutcome(understood: 120, words: 140, unwritten: 0, beaten: GameRules.guests),
            writing: 2,
            isTimedOut: true
        )
        XCTAssertEqual(synthetic.unwritten, GameScreen.Count(id: "endUnwritten", n: 2))

        let allUnwritten = GameRules.view(
            of: overView,
            story: Self.story,
            outcome: FfiGameOutcome(understood: 0, words: 0, unwritten: 12, beaten: []),
            writing: 0
        )
        XCTAssertNil(allUnwritten.count)
        XCTAssertEqual(allUnwritten.unwritten, GameScreen.Count(id: "endUnwritten", n: 12))

        XCTAssertNil(GameRules.gooseDisplay(nil))
        XCTAssertNil(GameRules.gooseDisplay(GooseTexts(withVoice: "   ", without: "anything")))
        XCTAssertEqual(
            GameRules.gooseDisplay(GooseTexts(withVoice: "We accept the second goose.", without: "Accept goose.")),
            GameScreen.Goose(
                withLabel: "endWith",
                withText: "We accept the second goose.",
                withoutLabel: "endWithout",
                withoutText: "Accept goose."
            )
        )
        XCTAssertEqual(
            GameRules.gooseDisplay(GooseTexts(withVoice: "We accept the second goose.", without: " ... ")),
            GameScreen.Goose(
                withLabel: "endWith",
                withText: "We accept the second goose.",
                withoutLabel: "endWithoutNothing",
                withoutText: ""
            )
        )
    }

    // MARK: - VoiceOver

    func testScreenReaderHearsCueAndPageNeverEveryInkedWord() {
        let words = Self.englishWords
        let front = GameRules.view(of: nil, story: Self.story)
        XCTAssertNil(GameRules.announce(from: nil, to: front, words: words))

        let frontErr = GameRules.view(of: nil, story: Self.story, problem: "No microphone")
        XCTAssertEqual(GameRules.announce(from: front, to: frontErr, words: words), "No microphone")
        XCTAssertNil(GameRules.announce(from: frontErr, to: frontErr, words: words), "same error is not repeated")

        let room = GameRules.view(of: makeView(scene: .room), story: Self.story)
        XCTAssertEqual(
            GameRules.announce(from: front, to: room, words: words),
            "Say nothing for a moment. First, a quiet room. Talk as you always do. Nobody has to shout here."
        )
        XCTAssertNil(GameRules.announce(from: room, to: room, words: words))

        let p0 = GameRules.view(of: makeView(scene: .page, page: 0, inked: 0), story: Self.story)
        XCTAssertEqual(GameRules.announce(from: room, to: p0, words: words), "Read aloud. \(Self.story.pages[0])")

        // Words turning to ink must stay silent for VoiceOver.
        var prev = p0
        for inked: UInt32 in 1...11 {
            let next = GameRules.view(of: makeView(scene: .page, page: 0, inked: inked), story: Self.story)
            XCTAssertNil(GameRules.announce(from: prev, to: next, words: words), "inked=\(inked)")
            prev = next
        }

        let nudged = GameRules.view(of: makeView(scene: .page, page: 0, inked: 0, hint: "nudge"), story: Self.story)
        XCTAssertEqual(GameRules.announce(from: p0, to: nudged, words: words), words["nudge"])
        XCTAssertNil(GameRules.announce(from: nudged, to: nudged, words: words))

        let done = GameRules.view(
            of: makeView(
                scene: .done(verdict: .through),
                page: 0,
                lines: [FfiGameLine(verdict: .through, height: 0.8, guests: [], understood: nil)]
            ),
            story: Self.story
        )
        XCTAssertEqual(GameRules.announce(from: prev, to: done, words: words), words["through"])

        let doneWritten = GameRules.view(
            of: makeView(
                scene: .done(verdict: .through),
                page: 0,
                lines: [FfiGameLine(verdict: .through, height: 0.9, guests: [], understood: [true, true])]
            ),
            story: Self.story
        )
        XCTAssertNil(
            GameRules.announce(from: done, to: doneWritten, words: words),
            "arriving understood words do not interrupt"
        )

        let comes = GameRules.view(
            of: makeView(scene: .comes(guest: .radio, beaten: .quiet), guests: [.radio], isNoisy: true),
            story: Self.story
        )
        XCTAssertEqual(
            GameRules.announce(from: done, to: comes, words: words),
            "Say nothing for a moment. Loud and clear. The radio joins in."
        )

        let paused = GameRules.view(
            of: makeView(scene: .paused),
            story: Self.story,
            problem: "Ramble cannot find a microphone."
        )
        XCTAssertEqual(
            GameRules.announce(from: comes, to: paused, words: words),
            "Paused. The microphone is closed. Ramble cannot find a microphone."
        )

        let overCounting = GameRules.view(
            of: makeView(scene: .over, guests: GameRules.guests),
            story: Self.story,
            outcome: FfiGameOutcome(
                understood: 100, words: 120, unwritten: 1, beaten: Array(GameRules.guests.prefix(4))
            ),
            writing: 1
        )
        XCTAssertEqual(
            GameRules.announce(from: done, to: overCounting, words: words),
            "The goose won this time. Ramble is still writing."
        )

        let overDone = GameRules.view(
            of: makeView(scene: .over, guests: GameRules.guests),
            story: Self.story,
            outcome: FfiGameOutcome(understood: 151, words: 163, unwritten: 0, beaten: GameRules.guests),
            writing: 0
        )
        XCTAssertEqual(
            GameRules.announce(from: overCounting, to: overDone, words: words),
            "The goose respects you now. Ramble understood 151 of 163 words."
        )

        // The next story can't begin: the end says why and stays.
        let reason = "Dictation is in progress. Wait for it to finish."
        let overBusy = GameRules.view(
            of: makeView(scene: .over, guests: GameRules.guests),
            story: Self.story,
            outcome: FfiGameOutcome(understood: 151, words: 163, unwritten: 0, beaten: GameRules.guests),
            writing: 0,
            problem: reason
        )
        XCTAssertEqual(overBusy.problem, reason)
        XCTAssertEqual(GameRules.announce(from: overDone, to: overBusy, words: words), reason)
        XCTAssertNil(GameRules.announce(from: overBusy, to: overBusy, words: words))
    }

    // MARK: - Postcard, templates, snapshots and window place

    func testPostcardTextFollowsBeatenGuestsAndUnderstoodWords() {
        let all = GameRules.cardContent(
            outcome: FfiGameOutcome(understood: 151, words: 163, unwritten: 0, beaten: GameRules.guests),
            story: Self.story,
            lines: [FfiGameLine(verdict: .through, height: 0.9, guests: [], understood: nil)],
            words: Self.englishWords
        )
        XCTAssertEqual(all.title, Self.story.title)
        XCTAssertEqual(all.head, "The goose respects me now.")
        XCTAssertEqual(all.text, "151 of 163 words, over a goose.")
        XCTAssertEqual(all.game, "Reed aloud")

        let some = GameRules.cardContent(
            outcome: FfiGameOutcome(understood: 0, words: 0, unwritten: 12, beaten: [.radio]),
            story: Self.story,
            lines: [],
            words: Self.englishWords
        )
        XCTAssertEqual(some.head, "I read to the end.")
        XCTAssertEqual(some.text, "")
        XCTAssertEqual(GameRules.pictureFileName(game: all.game), "Reed aloud.png")
        XCTAssertEqual(GameRules.pictureFileName(game: ""), "Ramble.png")
    }

    func testTemplatesSplitAndFillInASinglePass() {
        XCTAssertEqual(GameRules.splitTemplate("Your story: {word}"), ["Your story: ", "{word}"])
        XCTAssertEqual(GameRules.storyLabel("Your story: {word}"), "Your story")
        XCTAssertEqual(GameRules.storyLabel("Ваша история: {word}"), "Ваша история")
        XCTAssertEqual(
            GameRules.fill("{n} of {of}", ["n": "{of}", "of": "12"]),
            "{of} of 12",
            "values are never substituted a second time"
        )
    }

    func testSnapshotIgnoresWindSoTwentyHzFramesDoNotRebuildThePage() {
        let first = GameSnapshot(
            stories: [Self.story],
            story: 0,
            view: makeView(scene: .page, page: 0, inked: 3, wind: 0.1)
        )
        let second = GameSnapshot(
            stories: [Self.story],
            story: 0,
            view: makeView(scene: .page, page: 0, inked: 3, wind: 0.9)
        )
        let third = GameSnapshot(
            stories: [Self.story],
            story: 0,
            view: makeView(scene: .page, page: 0, inked: 4, wind: 0.9)
        )
        XCTAssertEqual(first, second)
        XCTAssertNotEqual(second, third)
    }

    func testGameIsAPassingPageWithoutTheRecordButton() {
        XCTAssertTrue(WindowPage.game.isPassing)
        XCTAssertFalse(WindowPage.game.isAlone)
        XCTAssertFalse(WindowPage.game.hasRecordButton)
        XCTAssertTrue(WindowPage.game.showsRecordQuestion)
        XCTAssertFalse(WindowPage.game.yieldsToAStart)
        XCTAssertFalse(WindowPage.game.yieldsToAnEnd)

        // Opened from the passing voice lesson returns to where the lesson was opened.
        var place = WindowPlace()
        place.go(to: .settings)
        place.go(to: .teachVoice)
        place.go(to: .game)
        place.leave()
        XCTAssertEqual(place.page, .settings)
    }

    func testEveryWordKeyTheGameUsesExistsInEnglishAndRussian() {
        let hints = ["louder", "nudge", "nudgeLoud", "silent", "tooClose", "heardLittle"]
        let keys = [
            "again", "alone", "begin", "cardAll", "cardSome", "cardWords", "counting", "credits",
            "done", "door", "endAll", "endGoose", "endSome", "endText", "endUnwritten", "endWith",
            "endWithout", "endWithoutNothing", "front", "frontPrivacy", "frontSpeakers", "frontText",
            "go", "keepPicture", "leave", "listen", "lost", "missingText", "next", "nextStory", "notNow",
            "paused", "pausedText", "readAloud", "roomText", "roomTitle", "story", "through", "title", "trouble",
            "beaten.quiet",
        ] + hints + GameRules.guests.flatMap { guest in
            let name = GameRules.key(of: guest)
            return ["comes.\(name)", "missing.\(name)", "beaten.\(name)", "lost.\(name)"]
        }

        for language in [AppLanguage.english, .russian] {
            let words = GameRules.words(for: language)
            let missing = keys.filter { words[$0]?.isEmpty ?? true }
            XCTAssertEqual(missing, [], language.rawValue)
            XCTAssertGreaterThan(GameRules.storyLabel(words["story"] ?? "").count, 3, language.rawValue)

            // Every live hint reaches both the visible hint line and VoiceOver.
            let plain = GameRules.view(of: makeView(scene: .page, page: 0), story: Self.story)
            for hint in hints {
                let hinted = GameRules.view(of: makeView(scene: .page, page: 0, hint: hint), story: Self.story)
                let expected = GameRules.say(hint, in: words)
                XCTAssertFalse(expected.isEmpty, "\(language.rawValue): \(hint)")
                XCTAssertEqual(hinted.hint, hint, "\(language.rawValue): \(hint)")
                XCTAssertEqual(
                    GameRules.announce(from: plain, to: hinted, words: words),
                    expected,
                    "\(language.rawValue): \(hint)"
                )
            }
        }
    }

    @MainActor
    func testFakeRunnerSatisfiesGameRunningContract() async {
        let runner = ObservableFakeGame(stories: [Self.story])
        runner.choose(0)
        runner.begin()
        runner.say(.again)
        runner.say(.next)
        runner.say(.alone)
        runner.say(.halt)
        runner.say(.resume)
        let texts = await runner.overTheGoose()
        runner.leave()

        XCTAssertEqual(runner.beginCount, 1)
        XCTAssertEqual(runner.wishes, [.again, .next, .alone, .halt, .resume])
        XCTAssertEqual(texts, GooseTexts(withVoice: "With voice", without: "Without"))
        XCTAssertEqual(runner.leaveCount, 1)
        XCTAssertEqual(runner.wind(), 0.25)
        XCTAssertEqual(runner.loud(.goose), 0.5)
    }
}

@MainActor
final class GamePageWiringTests: XCTestCase {
    private struct Found {
        let role: String
        let name: String
        let isEnabled: Bool
        let element: AXUIElement
    }

    private var harness: AppHarness?
    private var window: NSWindow?
    private var previousLanguage: AppLanguage = .english

    private static let stories: [FfiStory] = [
        FfiStory(
            id: "lift",
            title: "The goose in the lift",
            pages: [
                "Write to the landlord that there is a goose in the lift.",
                "Add that it isn't aggressive.",
                "Don't call it a problem.",
            ]
        ),
        FfiStory(
            id: "grandma",
            title: "Grandma's start-up",
            pages: [
                "Nineteen birds on the roof.",
                "Twenty cups on the counter.",
                "One goose by the door.",
            ]
        ),
    ]

    override class func setUp() {
        super.setUp()
        MainActor.assumeIsolated { NSApplication.shared.finishLaunching() }
    }

    override func setUp() async throws {
        previousLanguage = L10n.shared.language
        L10n.shared.language = .english
    }

    override func tearDown() async throws {
        window?.close()
        window = nil
        harness?.tearDown()
        harness = nil
        L10n.shared.language = previousLanguage
    }

    // MARK: - Hosted GamePage controls, shortcuts, and leave()

    func testHostedGamePageDrivesControlsShortcutsAndLeavesOnce() async throws {
        let runner = ObservableFakeGame(stories: Self.stories)
        var pageLeaves = 0
        let host = show(GamePageHost(runner: runner, onLeave: { pageLeaves += 1 }))

        // Front: Return presses Begin; pressing Again/Next/Alone/Resume sends the exact wish.
        try await wait("Begin button") { self.button("Begin") != nil }
        try press("\r", kVK_Return, in: host)
        try await wait("Begin invoked by Return") { runner.beginCount == 1 }

        runner.view = makeView(scene: .page, page: 0, inked: 2)
        try await wait("Again and Next buttons") {
            self.button("Again") != nil && self.button("Next") != nil
        }
        try pressButton("Again")
        try pressButton("Next")
        XCTAssertEqual(runner.wishes, [.again, .next])

        runner.view = makeView(scene: .missing(guest: .radio), guests: [.radio], isNoisy: true)
        try await wait("Go on without noise button") { self.button("Go on without noise") != nil }
        try pressButton("Go on without noise")
        XCTAssertEqual(runner.wishes, [.again, .next, .alone])

        runner.view = makeView(scene: .paused, page: 0, guests: [.radio])
        try await wait("Continue button") { self.button("Continue") != nil }
        try press("\r", kVK_Return, in: host)
        try await wait("Resume invoked by Return") { runner.wishes == [.again, .next, .alone, .resume] }

        // Escape on a live page invokes leave() once and triggers the page exit callback.
        runner.view = makeView(scene: .page, page: 0, inked: 1)
        try await wait("Finish button") { self.button("Finish") != nil }
        try press("\u{1B}", kVK_Escape, in: host)
        try await wait("Escape leaves the game") { runner.leaveCount == 1 && pageLeaves == 1 }

        // Closing the view afterwards must not call leave() a second time.
        host.contentViewController = NSViewController()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(runner.leaveCount, 1)
    }

    func testNavigatingAwayFromGamePageCallsLeaveOnDisappear() async throws {
        let runner = ObservableFakeGame(stories: Self.stories)
        runner.view = makeView(scene: .room)
        let host = show(GamePageHost(runner: runner))
        try await wait("Finish button") { self.button("Finish") != nil }
        XCTAssertEqual(runner.leaveCount, 0)

        // Removing the hosted view simulates navigating away without clicking Finish.
        host.contentViewController = NSViewController()
        try await wait("onDisappear calls leave()") { runner.leaveCount == 1 }
    }

    // MARK: - Finding 12: busy startup disables controls and shows refusal reason

    func testBusyStartupDisablesButtonsAndStoryChooserAndShowsProblem() async throws {
        let runner = ObservableFakeGame(stories: Self.stories)
        _ = show(GamePageHost(runner: runner))
        try await wait("Begin enabled") { self.button("Begin")?.isEnabled == true }
        try await wait("Story chooser enabled") { self.menuButton("Your story")?.isEnabled == true }

        runner.isStarting = true
        try await wait("Begin disabled while starting") { self.button("Begin")?.isEnabled == false }
        try await wait("Story chooser disabled while starting") { self.menuButton("Your story")?.isEnabled == false }

        runner.isStarting = false
        let reason = L10n.tr("A recording is already running.")
        runner.problem = reason
        try await wait("Problem note shown on page") { self.staticText(containing: reason) != nil }
        try await wait("Begin re-enabled after refusal") { self.button("Begin")?.isEnabled == true }
    }

    // MARK: - Finding 8: VoiceOver pause announcement deferred while capture is active

    func testVoiceOverPauseAnnouncementDefersUntilCaptureEnds() async throws {
        let runner = ObservableFakeGame(stories: Self.stories)
        runner.view = makeView(scene: .page, page: 0)
        let announcer = FakeAnnouncer()
        let capture = CaptureFlag()

        _ = show(GamePageHost(runner: runner, capture: capture, announcer: announcer))
        try await wait("initial page announcement") {
            announcer.messages.contains { $0.contains("Read aloud") }
        }
        announcer.reset()

        // Dictation starts and halts the game: VoiceOver must stay quiet while capture runs.
        capture.isActive = true
        runner.view = makeView(scene: .paused, page: 0)
        try await wait("Continue button on paused scene") { self.button("Continue") != nil }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(announcer.messages.isEmpty, "must not speak into an active dictation")

        // Once the dictation finishes and the game is still paused, deliver the deferred line.
        capture.isActive = false
        try await wait("deferred pause announcement") {
            announcer.messages.contains { $0.contains("Paused. The microphone is closed.") }
        }
    }

    // MARK: - Finding 9: goose comparison waits for writing == 0, even after counting timeout

    func testGooseComparisonWaitsForWritingZeroEvenAfterCountingTimeout() async throws {
        let runner = ObservableFakeGame(stories: Self.stories)
        runner.gooseAnswer = GooseTexts(withVoice: "Perfect page twelve.", without: "Honk.")
        runner.view = makeView(scene: .over, page: 11, guests: GameRules.guests)
        runner.outcome = FfiGameOutcome(understood: 120, words: 140, unwritten: 1, beaten: GameRules.guests)
        runner.writing = 1

        _ = show(GamePageHost(runner: runner, countingWait: 0.05))
        // The counting timeout expires and exposes the count, but writing is still 1,
        // so overTheGoose() must not be requested yet.
        try await wait("timeout displays count") {
            self.staticText(containing: "Ramble understood 120 of 140 words.") != nil
        }
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(runner.gooseRequests, 0, "do not ask while a page is still being written")

        // When the slow last page finally finishes writing, ask once and show its comparison.
        runner.outcome = FfiGameOutcome(understood: 138, words: 140, unwritten: 0, beaten: GameRules.guests)
        runner.writing = 0
        try await wait("overTheGoose requested once writing hits zero") { runner.gooseRequests == 1 }
        try await wait("goose comparison rendered") {
            self.staticText(containing: "Perfect page twelve.") != nil
        }
        XCTAssertEqual(runner.gooseRequests, 1)
    }

    // MARK: - Finding 6: system-audio intro halts the game without leaving it

    func testSystemAudioIntroHaltsTheGameWithoutLeavingIt() async throws {
        let runner = ObservableFakeGame(stories: Self.stories)
        runner.view = makeView(scene: .page, page: 0)
        let intro = IntroFlag()

        _ = show(GamePageHost(runner: runner, intro: intro))
        try await wait("Finish button") { self.button("Finish") != nil }

        intro.isPresented = true
        try await wait("presenting system-audio intro halts game") { runner.wishes == [.halt] }
        XCTAssertEqual(runner.leaveCount, 0, "story must remain open for Continue")
    }

    // MARK: - Finding 14: both actual doors appear only when eligible

    func testOnlyMeRemainsASeparateChoiceBeforeOpeningTheGame() async throws {
        let appHarness = try AppHarness()
        harness = appHarness
        try appHarness.installModelMarker()
        try appHarness.installDiarizationModelMarker()
        let state = appHarness.makeState()
        await state.refreshModelState()
        state.voiceLockTeachingState = .completed
        installReadyVoice(on: state)
        state.voiceLockEnabled = false

        let model = WindowModel()
        model.go(to: .teachVoice)
        _ = show(RambleWindow(state: state, window: model))
        let choice = HearsChoice.onlyMe.title()
        try await wait("The voice is known and Only me is available") {
            self.button(choice) != nil && self.button("Out-read a goose") != nil
        }
        XCTAssertFalse(state.voiceLockEnabled)
        try pressButton(choice)
        try await wait("Only me activates Voice Lock") { state.isVoiceLockActive }
        try pressButton("Out-read a goose")
        try await wait("The game is still available with Voice Lock") { model.page == .game }
        XCTAssertTrue(state.isVoiceLockActive)
    }

    func testVoicePageAndSettingsDoorsMatchEligibility() async throws {
        let appHarness = try AppHarness()
        harness = appHarness
        try appHarness.installModelMarker()
        try appHarness.installDiarizationModelMarker()
        let state = appHarness.makeState()
        await state.refreshModelState()

        // Door 1: VoicePage on .taught, ineligible before voice is known.
        state.voiceLockTeachingState = .completed
        let model = WindowModel()
        model.go(to: .teachVoice)
        let host = show(RambleWindow(state: state, window: model))
        try await wait("VoicePage Done button") { self.button(L10n.tr("Done")) != nil }
        XCTAssertNil(button("Out-read a goose"), "hidden without a known voice")

        // A learned voice can belong to somebody who still dictates with a group.
        installReadyVoice(on: state)
        state.voiceLockEnabled = false
        try await wait("VoicePage door appears") { self.button("Out-read a goose") != nil }
        XCTAssertFalse(state.isVoiceLockActive)
        try pressButton("Out-read a goose")
        try await wait("VoicePage door opens game") { model.page == .game }
        XCTAssertFalse(state.voiceLockEnabled, "starting a game must preserve Everyone here")

        // Door 2: Settings -> Your voice menu holds Teach again, door, Forget my voice.
        // Clicking the door row opens .game without toggling Voice Lock.
        model.openSettings(.dictation)
        state.voiceLockEnabled = false
        host.contentViewController = NSHostingController(
            rootView: VoiceRow(state: state, window: model)
                .padding(24)
                .environment(\.windowShape, WindowShape(width: 1_080, isListHidden: nil, page: .settings))
                .followingInterfaceLanguage()
        )
        try await wait("Settings voice menu button") { self.menuButton(Setting.voice.title) != nil }

        GameDoorMenuProbe.begin()
        defer { GameDoorMenuProbe.end() }
        GameDoorMenuProbe.rows = nil
        GameDoorMenuProbe.captured = nil
        let voiceMenu = try XCTUnwrap(menuButton(Setting.voice.title))
        try open(voiceMenu)
        try await wait("Settings voice menu rows") { GameDoorMenuProbe.rows != nil }
        let eligibleRows = try XCTUnwrap(GameDoorMenuProbe.rows)
        let teachIndex = try XCTUnwrap(eligibleRows.firstIndex(of: L10n.mac("Teach again…")))
        let doorIndex = try XCTUnwrap(eligibleRows.firstIndex(of: "Out-read a goose"))
        let forgetIndex = try XCTUnwrap(eligibleRows.firstIndex(of: L10n.mac("Forget my voice…")))
        XCTAssertLessThan(teachIndex, doorIndex)
        XCTAssertLessThan(doorIndex, forgetIndex)
        let capturedMenu = try XCTUnwrap(GameDoorMenuProbe.captured)
        capturedMenu.performActionForItem(at: doorIndex)
        try await wait("Settings door opens game") { model.page == .game }
        XCTAssertFalse(state.voiceLockEnabled, "Settings door leaves Voice Lock choice unchanged")

        // Switching to an unsupported language hides Door 2 in Settings.
        L10n.shared.language = .german
        try await wait("German settings voice menu button") { self.menuButton(Setting.voice.title) != nil }
        GameDoorMenuProbe.rows = nil
        GameDoorMenuProbe.captured = nil
        let germanVoiceMenu = try XCTUnwrap(menuButton(Setting.voice.title))
        try open(germanVoiceMenu)
        try await wait("German voice menu rows") { GameDoorMenuProbe.rows != nil }
        let germanRows = try XCTUnwrap(GameDoorMenuProbe.rows)
        XCTAssertFalse(germanRows.contains("Out-read a goose"))
        XCTAssertFalse(germanRows.contains("Перечитать гуся"))

        // Switching back to English restores Door 2, then forgetting the voice removes the known-voice menu.
        L10n.shared.language = .english
        try await wait("English settings voice menu button") { self.menuButton(Setting.voice.title) != nil }
        state.resetVoiceLockProfile()
        try await wait("Teach pill replaces voice menu after forgetting") {
            self.button(L10n.tr("Teach")) != nil && self.menuButton(Setting.voice.title) == nil
        }
    }

    // MARK: - Helpers

    private func show<V: View>(_ root: V) -> NSWindow {
        let host = GameTestWindow(contentViewController: NSHostingController(rootView: root))
        host.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]
        host.isReleasedWhenClosed = false
        host.title = "GamePageWiringTests-\(UUID().uuidString)"
        host.setContentSize(NSSize(width: 1_080, height: 760))
        host.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        host.orderBack(nil)
        window = host
        return host
    }

    private func installReadyVoice(on state: AppState) {
        let embedding = [Float](repeating: 1.0 / 16.0, count: VoiceLockGate.embeddingDimension)
        let profile = VoiceLockProfile(
            embedding: embedding,
            enrolledSeconds: VoiceLockGate.defaultRequiredEnrolledSeconds + 1,
            sampleCount: 4,
            enrolledDeviceUID: nil
        )
        state.voiceLockProfiles = [VoiceLockProfileStore.defaultDeviceKey: profile]
        state.voiceLockProfile = profile
    }

    private func makeView(
        scene: FfiGameScene,
        page: UInt32 = 0,
        of: UInt32 = 12,
        guests: [FfiGuest] = [],
        isNoisy: Bool = false,
        inked: UInt32 = 0,
        hint: String? = nil,
        lines: [FfiGameLine] = []
    ) -> FfiGameView {
        FfiGameView(
            scene: scene, page: page, of: of, guests: guests,
            isNoisy: isNoisy, inked: inked, hint: hint, wind: 0, lines: lines
        )
    }

    private func press(_ characters: String, _ keyCode: Int, in host: NSWindow) throws {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = try XCTUnwrap(NSEvent.keyEvent(
                with: type,
                location: .zero,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: host.windowNumber,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: characters,
                isARepeat: false,
                keyCode: UInt16(keyCode)
            ))
            host.sendEvent(event)
        }
    }

    private func button(_ name: String) -> Found? {
        found().first { $0.role == kAXButtonRole && $0.name == name }
    }

    private func menuButton(_ name: String) -> Found? {
        found().first { $0.role == kAXMenuButtonRole && $0.name == name }
    }

    /// macOS 27 offers "press" for a menu in a button style of our own, macOS 26 only "show menu".
    /// There a press says that it worked, and no menu opens.
    private func open(_ menu: Found, file: StaticString = #filePath, line: UInt = #line) throws {
        var names: CFArray?
        AXUIElementCopyActionNames(menu.element, &names)
        let offered = names as? [String] ?? []
        let action = try XCTUnwrap(
            [kAXPressAction, kAXShowMenuAction].first(where: offered.contains), "nothing opens \(menu.name)", file: file, line: line
        )
        XCTAssertEqual(AXUIElementPerformAction(menu.element, action as CFString), .success, menu.name, file: file, line: line)
    }

    private func staticText(containing snippet: String) -> Found? {
        found().first { $0.role == kAXStaticTextRole && $0.name.contains(snippet) }
    }

    private func pressButton(_ name: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let target = try XCTUnwrap(button(name), "missing button \(name)", file: file, line: line)
        XCTAssertEqual(AXUIElementPerformAction(target.element, kAXPressAction as CFString), .success, name, file: file, line: line)
    }

    private func found() -> [Found] {
        func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
            var out: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, name as CFString, &out) == .success ? out : nil
        }
        func all(_ element: AXUIElement) -> [Found] {
            let name = [kAXDescriptionAttribute, kAXTitleAttribute, kAXValueAttribute]
                .lazy
                .compactMap { value(element, $0) as? String }
                .first { !$0.isEmpty } ?? ""
            let enabled = (value(element, kAXEnabledAttribute) as? Bool) ?? true
            let role = value(element, kAXRoleAttribute) as? String ?? ""
            let children = value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
            return [Found(role: role, name: name, isEnabled: enabled, element: element)] + children.flatMap(all)
        }
        let windows = value(AXUIElementCreateApplication(getpid()), kAXWindowsAttribute) as? [AXUIElement] ?? []
        return windows.filter { value($0, kAXTitleAttribute) as? String == window?.title }.flatMap(all)
    }

    // MARK: - Whisper and Two Languages rounds

    func testTwoLanguagesRoundIsOfferedOnlyForTwoSupportedDictationLanguages() {
        XCTAssertEqual(GameRules.availableRounds(dictationLanguages: ["en-US"]), [.noise, .whisper])
        XCTAssertEqual(GameRules.availableRounds(dictationLanguages: ["en-US", "de-DE"]), [.noise, .whisper])
        XCTAssertEqual(
            GameRules.availableRounds(dictationLanguages: ["en-US", "ru-RU"]),
            [.noise, .whisper, .twoLanguages]
        )
        XCTAssertEqual(
            GameRules.availableRounds(dictationLanguages: ["ru-RU", "en-GB"]),
            [.noise, .whisper, .twoLanguages]
        )
    }

    func testWhisperRoundKeepsGooseAsleepAndNeverLosesOnMissedAsr() {
        let set = FfiWhisperSet(
            id: "library",
            title: "The sleeping library",
            language: "en",
            pages: [FfiWhisperPage(id: "whisper-en-01", text: "Walk past the sleeping badger.")]
        )
        let front = GameRules.whisperView(of: nil, set: set)
        XCTAssertEqual(front.scene, .front)
        XCTAssertEqual(front.h1, "whisperFront")
        XCTAssertEqual(front.stage.guests, [.goose])
        XCTAssertTrue(front.stage.peeks.isEmpty, "goose sleeps on the Whisper front page")

        let whisperPage = FfiWhisperView(
            scene: .page, take: 1, of: 12, page: 0, pageCount: 6,
            delivery: .whispered, reedsAsleep: true, inked: 2, hint: nil, wind: 0, lines: []
        )
        let screen = GameRules.whisperView(of: whisperPage, set: set)
        XCTAssertEqual(screen.face, .hushes)
        XCTAssertEqual(screen.cue, "whisperNow")
        XCTAssertTrue(screen.stage.peeks.isEmpty)

        // Done after a slept whisper keeps every word ink even when ASR returned all-false.
        let doneView = FfiWhisperView(
            scene: .done(verdict: .slept), take: 1, of: 12, page: 0, pageCount: 6,
            delivery: .whispered, reedsAsleep: true, inked: 5, hint: nil, wind: 0,
            lines: [
                FfiWhisperLine(
                    page: 0, delivery: .whispered, verdict: .slept, height: 0.92,
                    voicingRatio: 0.04, understood: [false, false, false, false, false]
                )
            ]
        )
        let doneScreen = GameRules.whisperView(of: doneView, set: set)
        XCTAssertEqual(doneScreen.cue, "whisperSlept")
        XCTAssertTrue(doneScreen.words.filter(\.isWord).allSatisfy(\.isInk))
        XCTAssertEqual(doneScreen.lines.first?.verdict, .through)
    }

    func testTwoLanguagesViewShowsLanguageTagAndSwitchSummary() {
        let set = FfiTwoLanguageSet(
            id: "tuesday",
            title: "A very busy Tuesday",
            from: "en",
            to: "ru",
            pages: [
                FfiTwoLanguagePage(
                    id: "two-en-ru-01",
                    text: "Tell my brother I am almost there, просто лифт снова застрял.",
                    from: "en",
                    to: "ru",
                    switches: [FfiLanguageSwitch(wordIndex: 7, byteOffset: 35, charOffset: 35, from: "en", to: "ru")]
                )
            ]
        )
        let pageView = FfiTwoView(
            scene: .page, page: 0, of: 6, from: "en", to: "ru", switchWord: 7,
            inked: 3, hint: nil, wind: 0.2, lines: []
        )
        let screen = GameRules.twoLanguagesView(of: pageView, set: set)
        XCTAssertEqual(screen.cue, "twoCue")
        XCTAssertEqual(screen.languageTag, "EN · RU")

        let overView = FfiTwoView(
            scene: .over, page: 6, of: 6, from: "en", to: "ru", switchWord: 7,
            inked: 0, hint: nil, wind: 0, lines: []
        )
        let outcome = FfiTwoOutcome(
            pagesDone: 6, totalPages: 6, understood: 72, words: 84,
            firstUnderstood: 38, firstWords: 42, secondUnderstood: 34, secondWords: 42,
            switchesFollowed: 6, unwritten: 0, from: "en", to: "ru"
        )
        let overScreen = GameRules.twoLanguagesView(of: overView, set: set, outcome: outcome)
        XCTAssertEqual(overScreen.h1, "twoEndAll")
        XCTAssertEqual(overScreen.bonusCount, GameScreen.Count(id: "twoEndSwitches", n: 6, of: 6))
    }

    private func wait(
        _ what: String, file: StaticString = #filePath, line: UInt = #line, until isTrue: () -> Bool
    ) async throws {
        for _ in 0..<80 {
            if isTrue() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("timed out: \(what)", file: file, line: line)
    }
}

/// Key window off-screen so keyboard shortcuts (Return, Escape) reach hosted views.
private final class GameTestWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
}

@MainActor
@Observable
private final class CaptureFlag {
    var isActive = false
}

@MainActor
@Observable
private final class IntroFlag {
    var isPresented = false
}

private struct GamePageHost: View {
    let runner: ObservableFakeGame
    var capture = CaptureFlag()
    var intro = IntroFlag()
    var announcer: FakeAnnouncer? = nil
    var countingWait: TimeInterval = GameRules.countingWait
    var onLeave: () -> Void = {}

    var body: some View {
        GamePage(
            game: runner,
            leave: onLeave,
            isCaptureActive: { [capture] in capture.isActive },
            isSystemAudioIntroPresented: intro.isPresented,
            language: .english,
            announcer: announcer,
            countingWait: countingWait
        )
        .environment(\.windowShape, WindowShape(width: 1_080, isListHidden: nil, page: .game))
    }
}

@MainActor
@Observable
private final class ObservableFakeGame: GameRunning {
    var stories: [FfiStory]
    var story = 0
    var view: FfiGameView?
    var outcome: FfiGameOutcome?
    var writing = 0
    var isStarting = false
    var problem: String?
    var gooseAnswer: GooseTexts? = GooseTexts(withVoice: "With voice", without: "Without")
    private(set) var beginCount = 0
    private(set) var leaveCount = 0
    private(set) var gooseRequests = 0
    private(set) var wishes: [GameWish] = []

    init(stories: [FfiStory]) { self.stories = stories }

    func choose(_ story: Int) { self.story = story }
    func begin() { beginCount += 1 }
    func say(_ wish: GameWish) { wishes.append(wish) }
    func overTheGoose() async -> GooseTexts? {
        gooseRequests += 1
        return gooseAnswer
    }
    func leave() { leaveCount += 1 }
    func wind() -> Double { 0.25 }
    func loud(_ guest: FfiGuest) -> Double { guest == .goose ? 0.5 : 0 }
}

/// Captures popup menu titles without blocking the test runner in an AppKit menu loop.
@MainActor
private enum GameDoorMenuProbe {
    static var rows: [String]?
    static var captured: NSMenu?

    private static var own: IMP?
    private static var opened: NSObjectProtocol?
    /// By this one a SwiftUI `Menu` opens on macOS 27. A menu nobody catches
    /// stands on the screen and holds the program until a hand closes it.
    private static let opening = NSClassFromString("NSCocoaMenuImpl").flatMap {
        class_getInstanceMethod($0, NSSelectorFromString(
            "popUpMenu:atLocation:width:view:selectedItemIndexProvider:font:positioningRect:flags:options:"
        ))
    }

    static func begin() {
        exchange()
        let read: @convention(block) (AnyObject, NSMenu) -> Void = { _, menu in
            MainActor.assumeIsolated { note(menu) }
        }
        own = opening.map { method_setImplementation($0, imp_implementationWithBlock(read)) }
        // Before macOS 27 it opens another way. There the menu really opens, is
        // read once it stands, and is closed at once.
        opened = NotificationCenter.default.addObserver(
            forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil
        ) { notice in
            // AppKit posts it on the main thread. Xcode 27.3 can't see that.
            nonisolated(unsafe) let menu = notice.object as? NSMenu
            guard menu != nil else { return }
            MainActor.assumeIsolated { captured = menu }
            RunLoop.main.perform(inModes: [.eventTracking, .common]) {
                MainActor.assumeIsolated {
                    guard let captured else { return }
                    note(captured)
                    captured.cancelTrackingWithoutAnimation()
                }
            }
        }
    }

    static func end() {
        exchange()
        if let opening, let own { method_setImplementation(opening, own) }
        if let opened { NotificationCenter.default.removeObserver(opened) }
        opened = nil
        rows = nil
        captured = nil
    }

    static func note(_ menu: NSMenu) {
        rows = menu.items.map(\.title)
        captured = menu
    }

    private static func exchange() {
        guard let own = class_getInstanceMethod(NSMenu.self, #selector(NSMenu.popUp(positioning:at:in:))),
              let read = class_getInstanceMethod(NSMenu.self, #selector(NSMenu.captureGameDoorMenu(positioning:at:in:)))
        else { return }
        method_exchangeImplementations(own, read)
    }
}

extension NSMenu {
    @MainActor @objc fileprivate func captureGameDoorMenu(
        positioning item: NSMenuItem?, at place: NSPoint, in view: NSView?
    ) -> Bool {
        GameDoorMenuProbe.note(self)
        return false
    }
}
