import DictationCore
import XCTest

final class NoticeTopicTests: XCTestCase {
    /// The small window speaks when words did not arrive, when a guess can be taken back, and when
    /// the person has to do something. Everything else stays out of it, and offers never come there.
    func testWhatTheSmallWindowSays() {
        func topics(_ fits: (NoticeTopic.Place) -> Bool) -> Set<NoticeTopic> {
            Set(NoticeTopic.allCases.filter { fits($0.place) })
        }
        XCTAssertEqual(topics { $0 == .nowhere }, [.returnNotPressed, .terminalNotPaused])
        // What Ramble's own pages and the start of the app say is no business of the app in front.
        let ofRamble: Set<NoticeTopic> = [.standsInRamble, .foundAtStart, .historyWasDamaged, .dictionary, .setting, .answer]
        XCTAssertEqual(topics { $0 == .aloud }, ofRamble.union([.pasted, .saved, .cancelled, .triedInRamble]))
        // It all has a place in Ramble's window, except what stands there anyway. A recording that was
        // cut short is the one thing that both say: nobody may have been there to read it.
        XCTAssertEqual(
            Set(NoticeTopic.allCases.filter { $0.page != nil }),
            ofRamble.subtracting([.standsInRamble]).union([.recordingCutShort])
        )
        XCTAssertEqual(topics { $0 == .card }, [.notPasted, .mayBeThere, .copied, .editFailed])

        let buttons = NoticeTopic.allCases.reduce(into: [NoticeTopic: NoticeTopic.Button]()) { $0[$1] = $1.button }
        XCTAssertEqual(buttons, [
            .typingIsOff: .openRamble, .microphoneIsOff: .openRamble, .modelIsMissing: .openRamble, .modelIsBroken: .openRamble,
            .voiceNotChecked: .openRamble, .tooQuiet: .turnItUp, .guess: .undo,
        ])

        // The next dictation takes all of them away. Words that did not arrive, and what is lost, are told after it.
        XCTAssertEqual(Set(NoticeTopic.allCases.filter(\.outlastsTheNextTake)), [
            .noSound, .tooQuiet, .tooDark, .notYou, .voiceNotChecked, .nothingRecognized, .microphoneStopped,
            .diskIsFull, .notWrittenDown, .speechIsLost, .cutOut, .stoppedEarly, .notSaved, .clipboardIsLost,
        ])
    }
}
