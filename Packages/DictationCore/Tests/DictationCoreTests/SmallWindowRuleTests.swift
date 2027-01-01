@testable import DictationCore
import XCTest

/// One thing at a time in the small window.
final class SmallWindowRuleTests: XCTestCase {
    private typealias Rule = SmallWindowRule<Int>

    func testACopiedCardComesBeforeAnEarlierNoticeEvenDuringInsertion() {
        var rule = Rule()
        rule.begin()
        rule.owe(1)
        rule.write()
        rule.insert()
        XCTAssertFalse(rule.isShown)
        rule.hold(2)
        rule.finish()
        XCTAssertEqual(rule.said?.saying, 2)
        rule.release()
        XCTAssertEqual(rule.said?.saying, 1)
    }

    func testTheMoreImportantStays() {
        for old in SmallWindowWeight.allCases where old != .nowhere {
            for new in SmallWindowWeight.allCases {
                var rule = Rule()
                rule.say(1, old)
                let isSaid = rule.say(2, new)
                XCTAssertEqual(isSaid, new >= old, "\(new) over \(old)")
                XCTAssertEqual(rule.said?.saying, isSaid ? 2 : 1)
            }
        }
    }

    func testANewTakeClearsTheWindow() throws {
        for weight in SmallWindowWeight.allCases {
            var rule = Rule()
            rule.say(1, weight)
            rule.begin()
            XCTAssertNil(rule.said)
            XCTAssertTrue(rule.isShown)
            rule.write()
            rule.finish()
            XCTAssertNil(rule.said, "\(weight) does not come back")
            XCTAssertFalse(rule.isShown)
        }
    }

    func testNothingFromElsewhereIsSaidToSomebodyWhoSpeaks() {
        for weight in SmallWindowWeight.allCases {
            var rule = Rule()
            rule.begin()
            XCTAssertFalse(rule.say(1, weight))
            XCTAssertNil(rule.said)
            rule.write()
            XCTAssertNil(rule.said)
            rule.finish()
            XCTAssertEqual(rule.said?.saying, weight == .failure ? 1 : nil, "\(weight)")
        }
    }

    func testWhatBecameOfThisTakeIsSaidAtOnce() {
        var rule = Rule()
        rule.begin()
        XCTAssertFalse(rule.say(1, .failure))
        XCTAssertTrue(rule.say(2, .unheard, ofThisTake: true))
        rule.finish()
        XCTAssertEqual(rule.said?.saying, 2)
        rule.end(rule.said!.id)
        XCTAssertEqual(rule.said?.saying, 1, "the failure from elsewhere is still owed")
        rule.end(rule.said!.id)
        XCTAssertFalse(rule.isShown)
    }

    func testWordsThatNeedAClickStayUntilTheyAreAnswered() {
        var rule = Rule()
        rule.write()
        rule.hold(1)
        XCTAssertNil(rule.said, "the take is still on its way")
        rule.finish()
        XCTAssertEqual(rule.said?.saying, 1)
        for weight in [SmallWindowWeight.quiet, .unheard] { XCTAssertFalse(rule.say(2, weight)) }

        XCTAssertTrue(rule.say(3, .failure), "the button did not work")
        rule.end(rule.said!.id)
        XCTAssertEqual(rule.said?.saying, 1)

        rule.begin()
        XCTAssertNil(rule.said)
        rule.finish()
        XCTAssertEqual(rule.said?.saying, 1)
        rule.release()
        XCTAssertFalse(rule.isShown)
    }

    /// The app hears first what became of a take, and a moment later the window hears that it is over.
    func testWhileItWritesTheWindowHearsWhatBecameOfTheTake() {
        for weight in SmallWindowWeight.allCases {
            var rule = Rule()
            rule.write()
            XCTAssertEqual(rule.say(1, weight), weight == .quiet || weight == .unheard, "\(weight)")
            rule.finish()
            XCTAssertEqual(rule.said?.saying, weight == .nowhere ? nil : 1, "\(weight)")
        }
    }

    /// A card is read and answered first.
    func testWhatIsOwedWaitsForAFreeWindow() {
        var rule = Rule()
        rule.owe(1)
        XCTAssertEqual(rule.said?.saying, 1, "it is free")
        rule.end(rule.said!.id)

        rule.hold(2)
        rule.owe(3)
        XCTAssertEqual(rule.said?.saying, 2)
        rule.begin()
        rule.finish()
        XCTAssertEqual(rule.said?.saying, 2)
        rule.release()
        XCTAssertEqual(rule.said?.saying, 3)
    }

    func testOtherWordsOnTheSameCardAreTheSameSaying() {
        var rule = Rule()
        rule.hold(1)
        let id = rule.said?.id
        rule.hold(2)
        XCTAssertEqual(rule.said?.saying, 2)
        XCTAssertEqual(rule.said?.id, id)
        rule.end(id!)
        XCTAssertEqual(rule.said?.saying, 2, "no clock takes them away")
    }

    /// The seconds of one saying must not end the next, also where both say the same.
    func testAnEndBelongsToOneSaying() {
        var rule = Rule()
        rule.say(1, .failure)
        let first = rule.said!.id
        rule.say(1, .failure)
        rule.end(first)
        XCTAssertEqual(rule.said?.saying, 1)
    }

    // MARK: Every order of events

    private enum Step: CaseIterable {
        case begin, write, finish, quiet, unheard, failure, ownUnheard, ownFailure, owe, hold, release, end
    }

    private struct Walk {
        var rule = Rule()
        var path: [Step] = []
        /// Everything that was on the screen and leaves by itself.
        var seen: Set<Int> = []
        var held: Int?
        /// The last failure, which has to be seen.
        var failure: Int?
    }

    /// All 248,832 walks of five events.
    func testNothingCoversComesBackOrGetsLost() {
        var faults: [String] = []
        func go(_ walk: Walk) {
            if walk.path.count == 5 || faults.count > 5 { return settle(walk) }
            for step in Step.allCases {
                var next = walk
                next.path.append(step)
                let number = next.path.count, before = walk.rule.said
                func say(_ weight: SmallWindowWeight, own: Bool = false) {
                    let isSaid = next.rule.say(number, weight, ofThisTake: own)
                    if isSaid != (next.rule.said?.saying == number) { faults.append("answered wrongly: \(next.path)") }
                    if isSaid, !own, walk.rule.take == .speaking || walk.rule.take == .writing && weight == .failure {
                        faults.append("over a take: \(next.path)")
                    }
                    if weight == .failure { next.failure = number }
                }
                switch step {
                case .begin, .write:
                    step == .begin ? next.rule.begin() : next.rule.write()
                    if next.rule.said != nil { faults.append("over a take: \(next.path)") }
                case .finish: next.rule.finish()
                case .quiet: say(.quiet)
                case .unheard: say(.unheard)
                case .failure: say(.failure)
                case .ownUnheard: say(.unheard, own: true)
                case .ownFailure: say(.failure, own: true)
                case .owe: next.rule.owe(number); next.failure = number
                case .hold: next.rule.hold(number); next.held = number
                case .release: next.rule.release(); next.held = nil
                case .end: if let before { next.rule.end(before.id) }
                }
                if let now = next.rule.said?.saying, now != next.held, now != before?.saying, !next.seen.insert(now).inserted {
                    faults.append("came back: \(next.path)")
                }
                go(next)
            }
        }
        /// Everything runs out. What is left are the words that need a click.
        func settle(_ walk: Walk) {
            var rule = walk.rule, seen = walk.seen
            rule.write()
            rule.finish()
            func runOut() {
                while let said = rule.said, said.saying != rule.held {
                    if !seen.insert(said.saying).inserted { faults.append("came back at the end: \(walk.path)") }
                    rule.end(said.id)
                }
            }
            runOut()
            if rule.said?.saying != walk.held { faults.append("words lost: \(walk.path)") }
            rule.release()
            runOut()
            if let failure = walk.failure, !seen.contains(failure) { faults.append("failure lost: \(walk.path)") }
        }
        go(Walk())
        XCTAssertEqual(faults, [])
    }

    // MARK: Which message matters how much

    func testWhatHasSecondsHasAWeight() {
        for topic in NoticeTopic.allCases {
            XCTAssertEqual(topic.weight == .nowhere, topic.duration == nil, "\(topic)")
            // The controller itself says whose "too quiet" it is. The others can come from anywhere.
            if topic.outlastsTheNextTake, topic != .tooQuiet {
                XCTAssertEqual(topic.weight, .failure, "\(topic) would be lost")
            }
        }
    }

    func testGoodNewsFromAPageCoversNothing() {
        XCTAssertEqual(DictationNotice(kind: .info).weight, .quiet)
        XCTAssertEqual(DictationNotice(kind: .warning).weight, .failure)
        XCTAssertEqual(DictationNotice(kind: .info, topic: .tooQuiet).weight, .unheard)
    }

    func testRoutineEarlierNoticeDoesNotOverwritePermanentLossOrOutliveAnotherTake() {
        // Routine earlier-take notices never overwrite a permanent loss.
        var lossRule = Rule()
        lossRule.begin()
        lossRule.owe(1, isPermanent: true)
        lossRule.owe(2, isPermanent: false)
        lossRule.write()
        lossRule.finish()
        XCTAssertEqual(lossRule.said?.saying, 1)

        // A permanent loss still supersedes a routine earlier-take notice.
        var upgradeRule = Rule()
        upgradeRule.begin()
        upgradeRule.owe(1, isPermanent: false)
        upgradeRule.owe(2, isPermanent: true)
        upgradeRule.write()
        upgradeRule.finish()
        XCTAssertEqual(upgradeRule.said?.saying, 2)

        // Waiting behind Take 2's Undo: still shown if Take 2's notice expires before Take 3...
        var expiresRule = Rule()
        expiresRule.begin()
        expiresRule.owe(1, isPermanent: false)
        expiresRule.write()
        XCTAssertTrue(expiresRule.say(2, .quiet))
        expiresRule.finish()
        XCTAssertEqual(expiresRule.said?.saying, 2)
        expiresRule.end(expiresRule.said!.id)
        XCTAssertEqual(expiresRule.said?.saying, 1)

        // ...but dropped once Take 3 starts, so it does not accuse Take 2 after Take 3 finishes.
        var nextTakeRule = Rule()
        nextTakeRule.begin()
        nextTakeRule.owe(1, isPermanent: false)
        nextTakeRule.write()
        XCTAssertTrue(nextTakeRule.say(2, .quiet))
        nextTakeRule.finish()
        XCTAssertEqual(nextTakeRule.said?.saying, 2)
        nextTakeRule.begin()
        nextTakeRule.write()
        nextTakeRule.finish()
        XCTAssertNil(nextTakeRule.said)

        XCTAssertEqual(Set(NoticeTopic.allCases.filter(\.isPermanentLoss)), [.speechIsLost, .clipboardIsLost])
    }
}

extension SmallWindowRuleTests {
    func testTheNextMicrophoneFailureStaysWhileThePreviousWordsGoIn() throws {
        var rule = SmallWindowRule<Int>()
        rule.write()
        rule.begin()
        rule.write()
        XCTAssertTrue(rule.say(1, .failure, ofThisTake: true))
        let failure = try XCTUnwrap(rule.said)
        rule.insert()
        rule.finish()
        XCTAssertEqual(rule.said, failure)
        rule.end(failure.id)
        XCTAssertFalse(rule.isShown)
    }
}
