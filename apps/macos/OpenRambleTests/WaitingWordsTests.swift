import DictationCore
import XCTest

/// What the take block says, and what the key does, while words wait.
///
/// The redesign started from one notice: "Text not inserted: secure input is
/// active. Your text is saved in the menu." It could not be clicked, left
/// after four seconds, and sent the person to a menu that may not even be on
/// screen. These tests pin the answer: the words stay where the person works,
/// with the reason in plain words and one action on the dictation key.
@MainActor
final class WaitingWordsTests: XCTestCase {
    private let words = "The deploy passed. Let's ship the menu bar fix on Monday."

    /// Our ⌘V went out and nobody read it while typing is protected. The
    /// person's own gets through whatever stopped it, so the key copies.
    func testProtectedTypingMakesTheKeyCopy() {
        let waiting = WaitingWords(words: words, cause: .init(.secureInputActive, protectedBy: "Terminal"))
        XCTAssertEqual(waiting.cause, .typingProtected(by: "Terminal"))
        XCTAssertEqual(waiting.action, .copy)
        XCTAssertEqual(waiting.actionVerb, "Copy")
        XCTAssertEqual(waiting.reason(key: "Right ⌘"), "Didn’t paste: Terminal is blocking paste.")
        XCTAssertEqual(waiting.glyph, .waiting)
    }

    /// Secure input is one system-wide state, so the holder is a guess, and
    /// sometimes there is none to make. The sentence never invents one.
    func testAnUnknownHolderIsNotNamed() {
        let waiting = WaitingWords(words: words, cause: .init(.secureInputActive))
        XCTAssertEqual(waiting.reason(key: "Right ⌘"), "macOS blocks typing right now, as in password fields.")
    }

    /// ⌘V was sent and nothing read it: focus is not in a text field. The
    /// reason is also the instruction, with the key the person actually uses.
    func testNoTextFieldSaysWhereToClickAndWhatToTap() {
        let waiting = WaitingWords(words: words, cause: .init(.pasteNotRead))
        XCTAssertEqual(waiting.cause, .noTextField)
        XCTAssertEqual(waiting.action, .paste)
        XCTAssertEqual(waiting.actionVerb, "Paste")
        XCTAssertEqual(waiting.reason(key: "Right ⌥"), "No text field. Click one, then tap Right ⌥.")
    }

    /// The first dictations are often tried out in Ramble's own window, where
    /// no field takes the words. They worked, and the block says how to go on.
    func testTheFirstTriesInRambleAreNoFailure() {
        for take in 1...3 {
            XCTAssertEqual(WaitingWords.Cause(.pasteNotRead, inRamble: true, takes: take), .triedInRamble)
        }
        XCTAssertEqual(WaitingWords.Cause(.pasteNotRead, inRamble: true, takes: 4), .noTextField, "known by now")
        XCTAssertEqual(WaitingWords.Cause(.pasteNotRead, inRamble: false, takes: 1), .noTextField, "another app")
        XCTAssertEqual(WaitingWords.Cause(.targetChanged, inRamble: true, takes: 1), .targetChanged)

        var tried = WaitingWords(words: words, cause: .triedInRamble)
        XCTAssertFalse(tried.isLesson, "words that are not copied still need the key")
        XCTAssertEqual(tried.reason(key: "Right ⌘"), WaitingWords(words: words, cause: .noTextField).reason(key: "Right ⌘"))
        tried.isCopied = true
        XCTAssertTrue(tried.isLesson)
        XCTAssertEqual(
            tried.reason(key: "Right ⌘"), "That is how it works. Now click into any app and hold right ⌘."
        )
        XCTAssertNil(tried.copiedDetail)
        XCTAssertFalse(WaitingWords(words: words, cause: .noTextField, isCopied: true).isLesson)
    }

    func testAppChangeDoesNotClaimTheCursorMovedOrPasteByItself() {
        var waiting = WaitingWords(words: words, cause: .init(.targetChanged))
        XCTAssertEqual(waiting.cause, .targetChanged)
        XCTAssertEqual(waiting.action, .paste)
        XCTAssertTrue(waiting.canKeepForLater)
        XCTAssertEqual(waiting.reason(key: "Right ⌘"), "You switched to another app. Not pasted.")
        waiting.isCopied = true
        XCTAssertFalse(waiting.canKeepForLater)
        XCTAssertEqual(waiting.copiedDetail, "You switched to another app", "a line under Copied, like its siblings")
        XCTAssertEqual(waiting.reason(key: "Right ⌘"), "You switched to another app. Copied. Press ⌘V to paste.")
    }

    /// Every other failure has the same answer: try the paste again.
    func testAnyOtherFailureIsAPasteToTryAgain() {
        for failure in [
            TextInsertionError.targetUnavailable, .modifiersStillHeld,
            .clipboardWriteFailed, .insertionInProgress, .accessibilityPermissionDenied,
        ] {
            let waiting = WaitingWords(words: words, cause: .init(failure))
            XCTAssertEqual(waiting.cause, .notPasted, "\(failure)")
            XCTAssertEqual(waiting.action, .paste, "\(failure)")
        }
        XCTAssertEqual(WaitingWords.Cause(nil), .notPasted, "a paste that timed out reports nothing")
    }

    /// Once copied, nothing is left to press: the block names the reason and
    /// signals ⌘V, with a green clipboard glyph.
    func testCopiedWordsSayToPressPaste() {
        var protected = WaitingWords(words: words, cause: .typingProtected(by: "Terminal"))
        protected.isCopied = true
        XCTAssertEqual(protected.copiedDetail, "Terminal is blocking paste")
        XCTAssertEqual(protected.reason(key: "Right ⌘"), "Copied. Terminal is blocking paste. Press ⌘V to paste.")
        XCTAssertEqual(protected.glyph, .copied)
        XCTAssertEqual(protected.glyph.colorRole, .success)

        var noField = WaitingWords(words: words, cause: .noTextField, isCopied: true)
        XCTAssertEqual(noField.copiedDetail, "No text field")
        XCTAssertEqual(noField.reason(key: "Right ⌘"), "Copied. No text field here. Press ⌘V to paste.")
        XCTAssertEqual(noField.accessibilityLabel(keyName: "Right Command", key: "Right ⌘"), "Copied. No text field here. Press ⌘V to paste.")
        XCTAssertFalse(noField.accessibilityLabel(keyName: "Right Command", key: "Right ⌘").contains("deploy"))

        noField.cause = .notPasted
        XCTAssertNil(noField.copiedDetail)
        XCTAssertEqual(noField.reason(key: "Right ⌘"), "Copied. Press ⌘V to paste.")
    }

    /// Somebody else's words are in History and one click away, but the tap that
    /// begins the next dictation must not type them.
    func testWordsOfAnotherVoiceWaitForAClickNotForTheKey() {
        var waiting = WaitingWords(words: words, cause: .otherVoice)
        XCTAssertEqual(waiting.action, .paste)
        XCTAssertFalse(waiting.keyActs)
        XCTAssertTrue(waiting.leavesByItself)
        XCTAssertEqual(waiting.reason(key: "Right ⌘"), "Your voice wasn’t heard. Not pasted.")
        XCTAssertEqual(
            waiting.accessibilityLabel(keyName: "Right Command", key: "Right ⌘"), "Your voice wasn’t heard. Not pasted."
        )
        waiting.isKeptNowhereElse = true
        XCTAssertFalse(waiting.leavesByItself, "the only copy stays")
        XCTAssertTrue(WaitingWords(words: words, cause: .notPasted).keyActs)
        XCTAssertFalse(WaitingWords(words: words, cause: .notPasted).leavesByItself)
    }

    /// Whether it was them only the words can say, so nobody has to ask for them first.
    func testWordsThatAskWhoseTheyAreStandOpen() {
        for reason in DraftHoldReason.allCases {
            var waiting = WaitingWords(words: words, cause: .otherVoice, holdReason: reason)
            XCTAssertTrue(waiting.standsOpen, "\(reason)")
            waiting.isCovered = true
            XCTAssertFalse(waiting.standsOpen, "the person hides the text of their dictations")
        }
        XCTAssertFalse(WaitingWords(words: words, cause: .notPasted).standsOpen, "they know what they said")
        XCTAssertFalse(WaitingWords(words: words, cause: .otherVoice, editFailure: "It failed.").standsOpen)
    }

    /// The moment typing works again, the key pastes again.
    func testTypingThatWorksAgainMakesTheKeyPaste() {
        let waiting = WaitingWords(words: words, cause: .typingWorksAgain)
        XCTAssertEqual(waiting.action, .paste)
        XCTAssertEqual(waiting.reason(key: "Right ⌘"), "Typing works again.")
    }

    /// The menu says one thing in one line. The reason is enough by itself,
    /// except when it is good news: then the line says what it is about.
    func testTheMenuLineSaysTheReasonOnce() {
        func line(_ cause: WaitingWords.Cause, copied: Bool = false) -> String {
            WaitingWords(words: words, cause: cause, isCopied: copied).menuLine(key: "Right ⌘")
        }
        XCTAssertEqual(line(.noTextField, copied: true), "Copied. No text field here. Press ⌘V to paste.")
        XCTAssertEqual(line(.typingProtected(by: "Terminal")), "Didn’t paste: Terminal is blocking paste.")
        XCTAssertEqual(line(.notPasted), "Not pasted.")
        XCTAssertEqual(line(.typingWorksAgain), "Your last dictation was not pasted. Typing works again.")
    }

    /// VoiceOver hears the state, the reason and the key's job. Never the
    /// words: they would be read to the room.
    func testVoiceOverHearsEverythingButTheWords() {
        let waiting = WaitingWords(words: words, cause: .typingProtected(by: "Terminal"))
        let label = waiting.accessibilityLabel(keyName: "Right Command", key: "Right ⌘")
        XCTAssertEqual(
            label,
            "Your last dictation was not pasted. Didn’t paste: Terminal is blocking paste. Right Command copies."
        )
        XCTAssertFalse(label.contains("deploy"))
    }

    /// Every sentence exists in Russian, with the same holes.
    func testRussianSaysTheSameThings() {
        let original = L10n.shared.language
        defer { L10n.shared.language = original }
        L10n.shared.language = .russian

        let blocked = WaitingWords(words: words, cause: .typingProtected(by: "Терминал"))
        XCTAssertEqual(blocked.reason(key: "Правый ⌘"), "Не вставилось: Терминал блокирует вставку.")
        XCTAssertEqual(blocked.actionVerb, "Копировать")
        let copiedNoField = WaitingWords(words: words, cause: .noTextField, isCopied: true)
        XCTAssertEqual(copiedNoField.copiedDetail, "Нет поля ввода")
        XCTAssertEqual(copiedNoField.reason(key: "Правый ⌘"), "Скопировано. Здесь нет поля ввода. Нажмите ⌘V.")
        XCTAssertEqual(DictationHotkey.rightCommand.shortTitle, "Правый ⌘")
        XCTAssertEqual(DictationHotkey.rightCommand.titleInSentence, "правый Command")
        L10n.shared.language = .german
        XCTAssertEqual(DictationHotkey.rightCommand.titleInSentence, "Command rechts", "the key keeps its capital")
        L10n.shared.language = .russian
        XCTAssertEqual(
            TakeOutcome.kept(chord: "⌃⌘V").message,
            "Сохранено в Ramble. Вставить: ⌃⌘V."
        )
        XCTAssertEqual(TakeOutcome.pasted(into: "Заметки").message, "Вставлено в Заметки.")
    }

    // MARK: How it ends

    /// Green is done, and done is kept: the paste and the keep both wear the
    /// done sign. A take history could not keep is not done: it needs the
    /// person before they quit. The glass itself is never tinted; the sign is
    /// the one place a state has a colour.
    func testDoneIsGreen() {
        XCTAssertEqual(TakeOutcome.pasted(into: "Notes").glyph, .pasted)
        XCTAssertEqual(TakeOutcome.pasted(into: "Notes").glyph.colorRole, .success)
        XCTAssertEqual(TakeOutcome.kept(chord: "⌃⌘V").glyph, .kept)
        XCTAssertEqual(TakeOutcome.kept(chord: "⌃⌘V").glyph.colorRole, .success)
        XCTAssertEqual(TakeOutcome.kept(inHistory: false, chord: "⌃⌘V").glyph, .attention)
    }

    func testOutcomesSayWhereTheWordsAre() {
        XCTAssertEqual(TakeOutcome.pasted(into: "Notes").message, "Pasted into Notes.")
        XCTAssertEqual(TakeOutcome.pasted(into: nil).message, "Pasted.")
        XCTAssertEqual(TakeOutcome.kept(chord: "⌃⌘V").message, "Saved in Ramble. ⌃⌘V pastes it.")
        XCTAssertEqual(TakeOutcome.kept(chord: nil).message, "Saved in Ramble.")
    }

    /// The rare take History could not keep: the block says so, and Later
    /// never claims the words are somewhere they are not.
    func testATakeHistoryCouldNotKeepIsNotCalledKept() {
        let waiting = WaitingWords(words: words, cause: .notPasted, isKeptNowhereElse: true)
        XCTAssertEqual(waiting.note, "This dictation couldn’t be saved.")
        XCTAssertFalse(waiting.canKeepForLater)
        XCTAssertNil(WaitingWords(words: words, cause: .notPasted).note)
        XCTAssertEqual(
            TakeOutcome.kept(inHistory: false, chord: "⌃⌘V").message,
            "⌃⌘V pastes it until you quit."
        )
    }

    /// The key cap shows the key the person chose, short enough to draw.
    func testEveryDictationKeyHasACap() {
        XCTAssertEqual(DictationHotkey.rightCommand.shortTitle, "Right ⌘")
        XCTAssertEqual(DictationHotkey.fn.shortTitle, "Fn")
        for key in DictationHotkey.allCases {
            XCTAssertLessThanOrEqual(key.shortTitle.count, 8, "\(key)")
        }
    }

    // MARK: On the block

    func testOnlyTheOldestUnsavedTakeGivesWayAtTen() {
        var unseen = UnseenWaitingWords()
        for number in 1...11 {
            let waiting = WaitingWords(words: String(number), cause: .noTextField, omittedFromHistory: true)
            unseen.keep((waiting, nil, nil))
        }
        for number in 2...11 {
            XCTAssertEqual(unseen.next(blockIsFree: true)?.waiting.words, String(number))
        }
        XCTAssertNil(unseen.next(blockIsFree: true))
    }

    private func content(
        state: DictationState = .idle,
        notice: DictationNotice? = nil,
        waiting: WaitingWords? = nil,
        outcome: TakeOutcome? = nil
    ) -> OverlayContent {
        OverlayContent.make(state: state, notice: notice, elapsed: 0, waiting: waiting, outcome: outcome)
    }

    /// Waiting words are the block's whole content: wider, with the orange
    /// bar, and out of every capture for as long as it shows what was said.
    func testTheBlockGrowsToHoldTheWords() {
        let waiting = WaitingWords(words: words, cause: .noTextField)
        let block = content(waiting: waiting)
        XCTAssertEqual(block.waiting, waiting)
        XCTAssertEqual(block.glyph, .waiting)
        XCTAssertEqual(block.glyph?.colorRole, .attention)
        XCTAssertEqual(block.panelWidth, 384)
        XCTAssertTrue(block.showsDictatedWords)
        let copied = WaitingWords(words: words, cause: .noTextField, isCopied: true)
        let copiedBlock = content(waiting: copied)
        XCTAssertEqual(copiedBlock.glyph, .copied)
        XCTAssertEqual(copiedBlock.glyph?.colorRole, .success)
        XCTAssertEqual(copiedBlock.panelWidth, 356)
        XCTAssertTrue(copiedBlock.showsDictatedWords)
        XCTAssertEqual(
            copiedBlock.voice,
            .speech("Copied. No text field here. Press ⌘V to paste.", urgent: false)
        )
        XCTAssertFalse(content(state: .listening).showsDictatedWords)
        XCTAssertFalse(content(outcome: .kept(chord: nil)).showsDictatedWords)
    }

    /// A take in progress is the news. Words wait only at rest.
    func testALiveTakeOutranksWaitingWords() {
        let waiting = WaitingWords(words: words, cause: .noTextField)
        for state in [DictationState.preparing, .listening, .transcribing] {
            XCTAssertNil(content(state: state, waiting: waiting).waiting, "\(state)")
        }
        XCTAssertNotNil(content(state: .inserting, waiting: waiting).waiting, "the tap's own paste")
    }

    /// How it ended is the last word, over everything.
    func testAnOutcomeIsTheLastWord() {
        let waiting = WaitingWords(words: words, cause: .noTextField)
        let block = content(waiting: waiting, outcome: .pasted(into: "Notes"))
        XCTAssertNil(block.waiting)
        XCTAssertEqual(block.outcome, .pasted(into: "Notes"))
        XCTAssertEqual(block.glyph, .pasted)
        XCTAssertEqual(block.voice, .speech("Pasted into Notes.", urgent: false))
    }
}
