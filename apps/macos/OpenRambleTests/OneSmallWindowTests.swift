import DictationCore
import XCTest

/// There is one small window, and it says one thing: what became of one dictation never stands over
/// the next one, and leaves in the same step in which that begins.
@MainActor
final class OneSmallWindowTests: XCTestCase {
    /// How a take can end, one step after the other, once the microphone has closed.
    private struct End {
        let name: String
        let steps: [@MainActor (OverlayModel) -> Void]
    }

    private static let waiting = WaitingWords(words: "See you at seven.", cause: .noTextField)

    private static let ends: [End] = {
        var ends = [
            End(name: "waiting", steps: [{ $0.setWaiting(waiting) }, { $0.hide() }]),
            // The words of the take are still there when it comes.
            End(name: "outcome first", steps: [{ $0.showOutcome(.unsure) }, { $0.hide() }]),
        ]
        for topic in [NoticeTopic.nothingRecognized, .tooQuiet] {
            ends.append(End(name: "\(topic)", steps: [
                { $0.showNotice(DictationNotice(kind: .info, topic: topic, message: "Nothing came.")) }, { $0.hide() },
            ]))
        }
        for outcome in [TakeOutcome.unsure, .switched(SwitchMark(one: .onlyMe, isOn: true), hint: nil)] {
            ends.append(End(name: "\(outcome) after waiting", steps: [
                { $0.setWaiting(waiting) }, { $0.hide() }, { $0.setWaiting(nil) }, { $0.showOutcome(outcome) },
            ]))
        }
        ends.append(End(name: "a failure over waiting", steps: [
            { $0.setWaiting(waiting) }, { $0.hide() },
            { $0.showNotice(DictationNotice(kind: .failure, message: "The disk is full.")) },
        ]))
        return ends
    }()

    private func model(_ announcer: FakeAnnouncer = FakeAnnouncer()) -> OverlayModel {
        OverlayModel(announcer: announcer, noticeDuration: .seconds(60), outcomeDuration: .seconds(60))
    }

    func testTheNextTakeInTheSameWindowHasNoOldSwitchTarget() async {
        let model = model()
        model.rest = .zero
        model.show(.listening, elapsed: 0)
        model.showSwitches(SwitchMark.Facts(lips: true, next: true).marks)
        model.setPointed(true)
        for _ in 0..<1000 where !model.isPointedAt { await Task.yield() }
        XCTAssertTrue(model.isPointedAt)
        let frame = CGRect(x: 0, y: 0, width: 320, height: NamedSwitches.row)
        model.place(.lips, at: frame)
        let point = CGPoint(x: frame.midX, y: frame.midY)
        XCTAssertEqual(model.switchMark(at: point), .lips)
        model.show(.transcribing, elapsed: 1)
        model.showSwitches([])
        model.show(.preparing, elapsed: 0)
        model.show(.listening, elapsed: 0)
        model.showSwitches(SwitchMark.Facts().marks)
        model.setPointed(true)
        for _ in 0..<1000 where !model.isPointedAt { await Task.yield() }
        XCTAssertTrue(model.isPointedAt)
        XCTAssertNil(model.switchMark(at: point))
        XCTAssertEqual(model.content.switches.last?.line, .purpose)
        model.hide()
    }

    /// The window is made anew in the middle of what tells it. So by then all of the new take has to
    /// be there, and nothing of the last one.
    func testTheWindowHearsOfATakeWhenNothingOldIsLeft() {
        for end in Self.ends {
            let model = model()
            model.show(.preparing, elapsed: 0)
            model.show(.listening, elapsed: 0)
            model.setLivePreview("See you at")
            model.show(.transcribing, elapsed: 2)
            for step in end.steps { step(model) }
            XCTAssertNil(model.livePreview, "\(end.name): words that were heard live end with their take")
            XCTAssertFalse(isOnlyATake(model.content), "\(end.name): it stands there")

            var told: [OverlayContent] = []
            model.onWordsShownChange = { [unowned model] in told.append(model.content) }
            model.onVisibilityChange = { [unowned model] _ in told.append(model.content) }
            model.show(.preparing, elapsed: 0)
            XCTAssertTrue(told.allSatisfy { isOnlyATake($0) }, "\(end.name): \(told.map(\.accessibilityLabel))")
            XCTAssertTrue(isOnlyATake(model.content), end.name)
            model.hide()
        }
    }

    /// The first take can end while the second one listens. It covers nothing then. Words that did not
    /// arrive, and what is lost, are told once the second one is over, and of which dictation.
    func testWhatBecameOfAnEarlierTakeNeverCoversThisOne() {
        for topic in NoticeTopic.allCases {
            let announcer = FakeAnnouncer(), model = model(announcer)
            var notice = DictationNotice(kind: .failure, topic: topic, message: "The first one.")
            notice.isOfEarlierTake = true
            model.show(.listening, elapsed: 0)
            model.showNotice(notice)
            model.setWaiting(Self.waiting)
            XCTAssertTrue(isOnlyATake(model.content), "\(topic)")

            model.setWaiting(nil)
            model.show(.transcribing, elapsed: 2)
            XCTAssertTrue(isOnlyATake(model.content), "\(topic)")
            model.hide()
            XCTAssertEqual(model.notice?.topic, topic.outlastsTheNextTake ? topic : nil)
            XCTAssertEqual(model.notice?.message.hasSuffix("The first one."), topic.outlastsTheNextTake ? true : nil)
            if topic.outlastsTheNextTake { XCTAssertEqual(model.notice?.message == "The first one.", topic == .clipboardIsLost) }
            XCTAssertEqual(announcer.messages.isEmpty, !topic.outlastsTheNextTake, "\(topic)")
        }
    }

    func testPastingHidesProgressWithoutSpendingTheEarlierNotice() {
        let model = model()
        var notice = DictationNotice(kind: .warning, topic: .tooQuiet, message: "Too quiet.")
        notice.isOfEarlierTake = true
        model.show(.listening, elapsed: 0)
        model.showNotice(notice)
        model.show(.transcribing, elapsed: 2)
        model.show(.inserting, elapsed: 0)
        XCTAssertFalse(model.isVisible)
        var copied = Self.waiting
        copied.isCopied = true
        model.setWaiting(copied)
        model.hide()
        XCTAssertEqual(model.waiting, copied)
        model.setWaiting(nil)
        XCTAssertEqual(model.notice?.topic, .tooQuiet)
    }

    func testRoutineEarlierNoticeDoesNotHidePermanentLossOrBlameTheNextTake() {
        let lossModel = model()
        var loss = DictationNotice(kind: .failure, topic: .speechIsLost, message: "Lost audio.")
        loss.isOfEarlierTake = true
        var routine = DictationNotice(kind: .info, topic: .nothingRecognized, message: "Nothing recognized.")
        routine.isOfEarlierTake = true
        lossModel.show(.listening, elapsed: 0)
        lossModel.showNotice(loss)
        lossModel.showNotice(routine)
        lossModel.show(.transcribing, elapsed: 1)
        lossModel.hide()
        XCTAssertEqual(lossModel.notice?.topic, .speechIsLost)

        let staleModel = model()
        staleModel.show(.listening, elapsed: 0)
        staleModel.showNotice(routine)
        staleModel.show(.transcribing, elapsed: 1)
        staleModel.showOutcome(.unsure)
        staleModel.hide()
        XCTAssertEqual(staleModel.outcome, .unsure)
        staleModel.show(.listening, elapsed: 0)
        staleModel.show(.transcribing, elapsed: 1)
        staleModel.hide()
        XCTAssertNil(staleModel.notice)
        XCTAssertNil(staleModel.outcome)
    }

    private func isOnlyATake(_ content: OverlayContent) -> Bool {
        content.isTake && content.waiting == nil && content.noticeActionTitle == nil
    }
}
