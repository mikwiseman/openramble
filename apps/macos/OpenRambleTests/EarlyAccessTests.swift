import DictationCore
import Foundation
import LocalASR
import Sparkle
import SwiftUI
import XCTest

/// "Try new things early": who gets early versions, and what works in them.
@MainActor
final class EarlyAccessTests: XCTestCase {
    private var harness: AppHarness!

    override func setUp() async throws {
        harness = try AppHarness()
    }

    override func tearDown() async throws {
        harness.tearDown()
        harness = nil
    }

    private let calm = Experiment(
        id: "calm", title: { _ in "A calm one" }, sentence: { _ in "It can lose nothing" }, startsOn: true
    )
    private let bold = Experiment(
        id: "bold", title: { _ in "A bold one" }, sentence: { _ in "It could lose a word" }, startsOn: false
    )

    // MARK: - The switch

    func testNobodyGetsEarlyVersionsWithoutAsking() {
        let early = EarlyAccess.atLaunch(in: harness.defaults, build: "154", isOffered: true)

        XCTAssertFalse(early.isOn)
        XCTAssertEqual(early.channels, [])
        XCTAssertNil(harness.defaults.object(forKey: EarlyAccess.key), "a normal version decides nothing for the person")
    }

    func testTheSwitchLastsAndOpensTheChannel() {
        EarlyAccess(isOn: true, choices: ["bold": true]).save(in: harness.defaults)
        let early = EarlyAccess.atLaunch(in: harness.defaults, build: "154", isOffered: true, atRest: [])

        XCTAssertEqual(early, EarlyAccess(isOn: true, choices: ["bold": true]))
        XCTAssertEqual(early.channels, ["early"], "the name in docs/appcast.xml")
    }

    /// The first early version is downloaded by hand. Without the switch its
    /// owner would never be offered the second.
    func testAnEarlyVersionPutInByHandTurnsItOnOnce() {
        XCTAssertTrue(EarlyAccess.atLaunch(in: harness.defaults, build: "153.1", isOffered: true).isOn)
        XCTAssertTrue(EarlyAccess(in: harness.defaults, isOffered: true).isOn, "Sparkle reads the same settings")

        EarlyAccess(isOn: false).save(in: harness.defaults)
        XCTAssertFalse(
            EarlyAccess.atLaunch(in: harness.defaults, build: "153.2", isOffered: true).isOn,
            "whoever turned it off keeps it off"
        )
    }

    func testAnIntelMacIsPromisedNothing() {
        harness.defaults.set(true, forKey: EarlyAccess.key)

        XCTAssertFalse(EarlyAccess(in: harness.defaults, isOffered: false).isOn)
        harness.defaults.removeObject(forKey: EarlyAccess.key)
        XCTAssertFalse(EarlyAccess.atLaunch(in: harness.defaults, build: "153.1", isOffered: false).isOn)
        XCTAssertNil(harness.defaults.object(forKey: EarlyAccess.key))
    }

    func testOnlyASecondPartOfTheNumberMakesAVersionEarly() {
        XCTAssertTrue(EarlyAccess.isEarly(build: "153.1"))
        XCTAssertFalse(EarlyAccess.isEarly(build: "153"))
        XCTAssertFalse(EarlyAccess.isEarly(build: nil))
    }

    // MARK: - Sparkle

    /// The method is optional: with a wrong name Sparkle would never call it,
    /// and nobody would get an early version.
    func testSparkleAsksTheSwitchAtEveryCheck() {
        let channels = UpdateChannels(defaults: harness.defaults)
        XCTAssertTrue(channels.responds(to: #selector(SPUUpdaterDelegate.allowedChannels(for:))))

        let updater = SPUStandardUpdaterController(
            startingUpdater: false, updaterDelegate: channels, userDriverDelegate: nil
        ).updater
        XCTAssertEqual(channels.allowedChannels(for: updater), [])
        harness.defaults.set(true, forKey: EarlyAccess.key)
        XCTAssertEqual(channels.allowedChannels(for: updater), EarlyAccess.isOffered ? ["early"] : [])
    }

    // MARK: - The experiments

    func testNoExperimentWorksWhileTheSwitchIsOff() {
        let off = EarlyAccess(isOn: false, choices: ["calm": true, "bold": true])

        XCTAssertFalse(off.tries(calm))
        XCTAssertFalse(off.tries(bold))
    }

    /// The microphones ask the saved settings, everything else asks the app: both have to
    /// say the same, or whispers stay unaimed while everything looks switched on.
    func testWhisperingBesideOthersIsForEverybody() {
        let defaults = harness.defaults
        XCTAssertFalse(EarlyAccess(in: defaults).isOn)
        XCTAssertFalse(EarlyAccess().tries(.aimAtMe, isOffered: true), "it waits until somebody switches it on")
        let wanted = EarlyAccess(choices: [Experiment.aimAtMe.id: true])
        wanted.save(in: defaults)
        XCTAssertEqual(EarlyAccess(in: defaults, atRest: []).tries(.aimAtMe), EarlyAccess.isOffered)
        XCTAssertFalse(wanted.tries(.aimAtMe, isOffered: false), "nobody has timed it on an Intel Mac")
        for early in [Experiment.whisperOwner, .otherRussian, .otherWhispers] {
            XCTAssertFalse(EarlyAccess().tries(early, isOffered: true), early.id)
        }

        EarlyAccess(choices: [Experiment.aimAtMe.id: false]).save(in: defaults)
        XCTAssertFalse(EarlyAccess(in: defaults, atRest: []).tries(.aimAtMe, isOffered: true), "a person's own no stays")
    }

    /// Nobody has to find a switch: "Only me" aims the microphones of a MacBook.
    func testOnlyMeAimsTheMicrophonesOfAMacBook() {
        let fresh = EarlyAccess()
        XCTAssertTrue(fresh.tries(.aimAtMe, onlyMe: true, isOffered: true, isMacBook: true))
        XCTAssertFalse(fresh.tries(.aimAtMe, onlyMe: false, isOffered: true, isMacBook: true), "everybody in the room is wanted")
        XCTAssertFalse(fresh.tries(.aimAtMe, onlyMe: true, isOffered: true, isMacBook: false), "a Mac mini has nothing to aim")
        XCTAssertFalse(fresh.tries(.aimAtMe, onlyMe: true, isOffered: false, isMacBook: true), "nobody has timed it on an Intel Mac")
        XCTAssertFalse(EarlyAccess(atRest: [Experiment.aimAtMe.id]).tries(.aimAtMe, onlyMe: true, isOffered: true, isMacBook: true))
        // Nothing else comes along with it.
        for other in [Experiment.whisperOwner, .otherRussian, .otherWhispers] {
            XCTAssertEqual(
                EarlyAccess(isOn: true).tries(other, onlyMe: true, isOffered: true, isMacBook: true), other.startsOn, other.id
            )
            XCTAssertFalse(fresh.tries(other, onlyMe: true, isOffered: true, isMacBook: true), other.id)
        }
        // The row stays where it was, so that it can be turned off.
        XCTAssertEqual(fresh.rows(of: [.aimAtMe], isMacBook: true).map(\.id), [Experiment.aimAtMe.id])
    }

    func testWhoOnceChoseKeepsIt() {
        for (chosen, isOn) in [(true, false), (false, false), (true, true), (false, true)] {
            let early = EarlyAccess(isOn: isOn, choices: [Experiment.aimAtMe.id: chosen])
            for onlyMe in [true, false] {
                XCTAssertEqual(early.tries(.aimAtMe, onlyMe: onlyMe, isOffered: true, isMacBook: true), chosen, "\(isOn), \(onlyMe)")
            }
        }
    }

    func testEachExperimentHasItsOwnSwitch() {
        var early = EarlyAccess(isOn: true)
        XCTAssertTrue(early.tries(calm), "it starts on")
        XCTAssertFalse(early.tries(bold), "it waits for the person")

        early.choices = ["calm": false, "bold": true]
        XCTAssertFalse(early.tries(calm))
        XCTAssertTrue(early.tries(bold))
    }

    func testTheChoicesOutliveTheApp() throws {
        try XCTSkipUnless(EarlyAccess.isOffered)
        let first = harness.makeState()
        XCTAssertFalse(first.early.isOn)
        first.early.isOn = true
        first.early.choices["bold"] = true

        let next = harness.makeState()
        XCTAssertTrue(next.isTrying(bold))
        XCTAssertTrue(next.isTrying(calm))
        next.early.isOn = false
        XCTAssertFalse(next.isTrying(bold))
        XCTAssertEqual(next.early.choices, ["bold": true], "back on, the choice is still there")
    }

    func testEveryExperimentIsNamedInEveryLanguage() {
        XCTAssertEqual(Set(Experiment.all.map(\.id)).count, Experiment.all.count, "two share one switch")
        // Each is seen only in a copy that has its file, and has its words in every copy.
        let known: [Experiment] = [.aimAtMe, .whisperOwner, .otherWhispers, .otherRussian]
        XCTAssertTrue(Set(Experiment.all.map(\.id)).isSubset(of: known.map(\.id)))
        for experiment in known {
            for language in AppLanguage.allCases {
                let title = experiment.title(language)
                XCTAssertFalse(title.isEmpty, "\(experiment.id), \(language)")
                XCTAssertFalse(title.hasSuffix("."), "\(experiment.id), \(language): a name has no stop")
                XCTAssertTrue(experiment.sentence(language).hasSuffix("."), "\(experiment.id), \(language): a sentence has one")
                if language != .english {
                    XCTAssertNotEqual(
                        experiment.sentence(language), experiment.sentence(.english), "\(experiment.id), \(language)"
                    )
                }
            }
        }
    }

    /// Whoever's copy can read the file sees its switch, and nobody else.
    func testTheOtherModelForRussianIsThereWhereThisCopyReadsIt() {
        XCTAssertTrue(VoicePackManifests.published.contains(.otherRussianHelper))
        XCTAssertEqual(Experiment.all.contains { $0.id == Experiment.otherRussian.id }, SecondEarModel.readsTheWhisper)
    }

    // MARK: - What the row says

    func testTheLineUnderTheSwitchSaysWhereYouAre() {
        let off = EarlyAccess().hint(rows: [calm], language: .english)
        let empty = EarlyAccess(isOn: true).hint(rows: [], language: .english)
        let full = EarlyAccess(isOn: true).hint(rows: [calm], language: .english)

        XCTAssertTrue(off.contains("may not work well yet"), "said before anybody turns it on")
        XCTAssertEqual(empty, off, "nothing stands below")
        XCTAssertTrue(full.contains("turns off everything below"))
    }

    /// What is new simply works. What somebody once chose otherwise stays theirs, and can be
    /// found again.
    func testARowStandsOnlyWhereThePersonChoseOtherwise() {
        let question = Experiment(
            id: "question", title: { _ in "Tea or coffee" }, sentence: { _ in "Nobody else can say" }, startsOn: false,
            asksThePerson: true
        )
        func rows(_ choices: [String: Bool]) -> [String] {
            EarlyAccess(isOn: true, choices: choices).rows(of: [calm, bold, question]).map(\.id)
        }
        XCTAssertEqual(rows([:]), ["question"])
        XCTAssertEqual(rows(["calm": true, "bold": false]), ["question"], "that is what Ramble does anyway")
        XCTAssertEqual(rows(["calm": false]), ["calm", "question"])
        XCTAssertEqual(rows(["bold": true]), ["bold", "question"])
        XCTAssertTrue(EarlyAccess(isOn: true, choices: ["bold": true]).tries(bold))

        // What everybody has but waits for the person can be found before it was ever used.
        let waiting = Experiment(
            id: "waiting", title: { _ in "For everybody" }, sentence: { _ in "Off until you say so" }, startsOn: false,
            isForEverybody: true
        )
        for choices in [[:], ["waiting": true], ["waiting": false]] {
            XCTAssertEqual(EarlyAccess(choices: choices).rows(of: [calm, waiting]).map(\.id), ["waiting"])
        }
        XCTAssertFalse(EarlyAccess().tries(waiting, isOffered: true))
        XCTAssertTrue(EarlyAccess(choices: ["waiting": true]).tries(waiting, isOffered: true))
    }

    /// Nobody has to find a switch to whisper. Only the three microphones wait for one.
    func testWhisperingHasNoSwitch() {
        let whispers: [Experiment] = [.aimAtMe, .whisperOwner, .otherWhispers]
        let early = EarlyAccess(isOn: true)
        XCTAssertFalse(early.tries(.aimAtMe))
        XCTAssertTrue(early.tries(.otherWhispers))
        XCTAssertFalse(early.tries(.whisperOwner), "in a new chair it lets whispers wait for a click")
        XCTAssertEqual(early.rows(of: whispers, isMacBook: true).map(\.id), [Experiment.aimAtMe.id])
    }

    /// On a Mac mini a switch said that "your MacBook" would hear more of the person.
    func testOnlyAMacBookHasASwitchForItsMicrophones() {
        let chosen = EarlyAccess(isOn: true, choices: [Experiment.aimAtMe.id: true, Experiment.whisperOwner.id: true])
        for early in [EarlyAccess(), chosen] {
            XCTAssertEqual(
                early.rows(of: [.aimAtMe, .whisperOwner, .otherRussian], isMacBook: false).map(\.id),
                [Experiment.otherRussian.id]
            )
        }
        XCTAssertEqual(chosen.rows(of: [.aimAtMe, .whisperOwner], isMacBook: true).count, 2)
    }

    /// A Mac mini has the part that watches a battery, too, so Ramble took it for a MacBook
    /// and offered it the lip reader, which nobody would ever ask there.
    func testAMacMiniIsNoMacBook() throws {
        for name in ["MacBook Pro (14-inch, Nov 2024)", "MacBook Air (13-inch, M4, 2025)"] {
            XCTAssertTrue(ThisMac.isMacBook(name: name), name)
        }
        for name in ["Mac mini (2024)", "iMac (24-inch, 2024)", "Mac Studio (2025)", "Mac Pro (2023)", "", nil] {
            XCTAssertFalse(ThisMac.isMacBook(name: name), name ?? "no name")
        }
        guard let name = ThisMac.name else { throw XCTSkip("this Mac doesn't say its name") }
        XCTAssertFalse(name.isEmpty)
        XCTAssertFalse(name.contains("\0"))
        XCTAssertEqual(ThisMac.isMacBook, name.contains("MacBook"))
    }

    // MARK: - What worked

    /// The form is public. Neither the Mac nor what was tried travels with it.
    func testTheFormCarriesNothingButTheVersion() throws {
        let form = try XCTUnwrap(
            URLComponents(url: EarlyFeedback.form(version: "0.73.0 (153.1)"), resolvingAgainstBaseURL: false)
        )

        XCTAssertEqual(form.host, "github.com")
        XCTAssertEqual(form.path, "/mikwiseman/openramble/issues/new")
        XCTAssertEqual(form.queryItems, [
            URLQueryItem(name: "template", value: "early.yml"), URLQueryItem(name: "version", value: "0.73.0 (153.1)"),
        ])
    }

    /// GitHub fills in a field by its id, and shows an empty page if there is no
    /// such form.
    func testTheFormIsThere() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        let form = try String(contentsOf: root.appending(path: ".github/ISSUE_TEMPLATE/early.yml"), encoding: .utf8)

        XCTAssertTrue(form.contains("id: version"))
    }

    func testTheLetterSaysWhatWasOn() throws {
        let letter = EarlyFeedback.letter(
            version: "0.73.0 (153.1)", system: "26.2", early: EarlyAccess(isOn: true), experiments: [calm, bold]
        )
        let parts = try XCTUnwrap(URLComponents(url: letter, resolvingAgainstBaseURL: false))
        let body = try XCTUnwrap(parts.queryItems?.first { $0.name == "body" }?.value)

        XCTAssertEqual(parts.scheme, "mailto")
        XCTAssertEqual(parts.path, "hi@mikwiseman.com")
        XCTAssertTrue(body.hasPrefix("\r\n"), "the person writes on top")
        XCTAssertEqual(body.components(separatedBy: "\r\n").suffix(4), [
            "--", "Ramble 0.73.0 (153.1), macOS 26.2", "A calm one: on", "A bold one: off",
        ])
        XCTAssertFalse(letter.absoluteString.contains("+"), "mail apps show it as a plus")
    }

    // MARK: - The row

    /// Off it is one row. On, one more asks how it went, and what the person chose
    /// otherwise has a row.
    func testTheRowOpensWithTheSwitch() throws {
        try XCTSkipUnless(EarlyAccess.isOffered)
        let state = harness.makeState()
        func height(_ experiments: [Experiment]) -> CGFloat {
            NSHostingView(rootView: EarlyRow(state: state, experiments: experiments).frame(width: 560)).fittingSize.height
        }

        let off = height([calm, bold])
        XCTAssertGreaterThan(off, 20)
        XCTAssertEqual(height([]), off, "nothing is offered before the switch is on")
        state.early.isOn = true
        let empty = height([])
        XCTAssertGreaterThan(empty, off * 1.5)
        XCTAssertEqual(height([calm, bold]), empty)
        state.early.choices = ["calm": false, "bold": true]
        XCTAssertGreaterThan(height([calm, bold]), empty + off)

        // Off again, there is only what everybody has and this person turned off.
        state.early.isOn = false
        XCTAssertEqual(height([calm, bold]), off)
        var proven = calm
        proven.isForEverybody = true
        XCTAssertGreaterThan(height([proven, bold]), off * 1.5)
        state.early.choices = [:]
        XCTAssertEqual(height([proven, bold]), off)
    }
}
