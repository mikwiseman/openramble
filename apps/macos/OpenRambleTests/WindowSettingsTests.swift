import AppKit
import DictationCore
import LocalASR
import XCTest

final class WindowSettingsTests: XCTestCase {
    // MARK: The page

    func testEverySettingIsOnThePageOnceAndInOrder() {
        let groups = SettingsGroup.allCases
        let all = groups.flatMap { SettingsPlan.rows(of: $0, hasAudioProcesses: true) }
        let earlier = groups.flatMap { SettingsPlan.rows(of: $0, hasAudioProcesses: false) }
        XCTAssertEqual(all, Setting.allCases)
        XCTAssertEqual(earlier, Setting.allCases.filter { $0 != .quieterSound })
        let here = groups.flatMap { SettingsPlan.rows(of: $0) }
        if #available(macOS 14.2, *) {
            XCTAssertEqual(here, all)
        } else {
            XCTAssertEqual(here, earlier)
        }
    }

    @MainActor
    func testOnlyAnAvailableSwitchHasARowAndASearchResult() async throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        let state = harness.makeState()
        let window = WindowModel(), list = ListModel()
        window.search.query = "accurate"
        @MainActor func rows() -> [Setting] {
            SettingsPlan.rows(of: .dictation, showsSecondEars: state.secondEars.isAnyShown)
        }
        list.lookBesideTheList(state, window)
        XCTAssertFalse(rows().contains(.checksWordsTwice))
        XCTAssertTrue(list.finds.isEmpty)

        try harness.offerRussian(state.secondEars)
        await state.secondEars.refresh()
        state.checksWordsTwice = false
        let shown = state.secondEars.isAnyShown
        let all = SettingsPlan.rows(of: .dictation, showsSecondEars: shown, hasAudioProcesses: true)
        let sound = try XCTUnwrap(all.firstIndex(of: .quieterSound))
        XCTAssertEqual(all.dropFirst(sound).prefix(3), [.quieterSound, .checksWordsTwice, .pauseMusic])
        let earlier = SettingsPlan.rows(of: .dictation, showsSecondEars: shown, hasAudioProcesses: false)
        XCTAssertEqual(earlier, all.filter { $0 != .quieterSound })
        if #available(macOS 14.2, *) {
            XCTAssertEqual(rows(), all)
        } else {
            XCTAssertEqual(rows(), earlier)
        }
        list.lookBesideTheList(state, window)
        XCTAssertEqual(list.finds, [.setting(.checksWordsTwice)])
        XCTAssertNil(Setting(rawValue: "secondEarAsksTheVoice"))
        XCTAssertNil(Setting(rawValue: "secondEarHearsLongTakes"))
        state.secondEars.person = { ([], ["de"]) }
        await state.secondEars.refresh()
        list.lookBesideTheList(state, window)
        XCTAssertFalse(rows().contains(.checksWordsTwice))
        XCTAssertTrue(list.finds.isEmpty)
    }

    func testSearchKnowsTheDownloadNamesThatAreHere() {
        let english = SecondEarWords.title(for: [.english])
        XCTAssertEqual(Setting.matching(english, shownEars: [.english]), [.checksWordsTwice])
        XCTAssertEqual(Setting.matching(english, shownEars: [.russian, .english]), [.checksWordsTwice])
        XCTAssertFalse(Setting.matching("English", shownEars: [.russian]).contains(.checksWordsTwice))
    }

    func testTheGroupBeingReadIsTheLastThatHasBegun() {
        XCTAssertEqual(SettingsPlan.read(begun: [], isAtEnd: false), .dictation)
        XCTAssertEqual(SettingsPlan.read(begun: [.dictation, .recordings, .shortcuts], isAtEnd: false), .shortcuts)
        XCTAssertEqual(SettingsPlan.read(begun: [.dictation], isAtEnd: true), .ramble)
        XCTAssertEqual(SettingsPlan.read(begun: [], isAtEnd: true), .dictation, "the page fits whole")
    }

    func testTheGuideIsAPageOfTheSource() throws {
        XCTAssertEqual(RambleLinks.guide.absoluteString, "https://github.com/mikwiseman/openramble/blob/main/docs/guide.md")
        var file = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { file.deleteLastPathComponent() }
        file.append(path: "docs/guide.md")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "the link would lead nowhere")
    }

    // MARK: "Send it"

    func testTheWordNamesTheAppsWhileThereIsRoom() {
        XCTAssertEqual(SendItWords.value(on: []), "In terminals")
        XCTAssertEqual(SendItWords.value(on: ["com.tinyspeck.slackmacgap"]), "In terminals and Slack")
        XCTAssertEqual(
            SendItWords.value(on: ["com.tinyspeck.slackmacgap", "com.openai.chat"]),
            "In terminals, ChatGPT and Slack"
        )
        XCTAssertEqual(
            SendItWords.value(on: ["com.tinyspeck.slackmacgap", "com.openai.chat", "ru.keepcoder.telegram"]),
            "In terminals and other apps"
        )
        XCTAssertEqual(SendItWords.value(on: ["app.of.an.earlier.version"]), "In terminals and other apps")
    }

    // MARK: How long dictations stay

    func testOnlyAChoiceThatDeletesSomethingAsks() {
        let now = Date(timeIntervalSince1970: 1_000_000_000)
        let day: TimeInterval = 86_400
        let old = (agesFrom: now.addingTimeInterval(-10 * day), isKept: false)
        let pinned = (agesFrom: now.addingTimeInterval(-90 * day), isKept: true)
        XCTAssertFalse(KeepRule.deletes(.forever, dictations: [old], drafts: [], now: now))
        XCTAssertFalse(KeepRule.deletes(.thirtyDays, dictations: [old, pinned], drafts: [], now: now))
        XCTAssertTrue(KeepRule.deletes(.sevenDays, dictations: [old], drafts: [], now: now))
        XCTAssertFalse(KeepRule.deletes(.sevenDays, dictations: [pinned], drafts: [], now: now))
        XCTAssertTrue(KeepRule.deletes(.sevenDays, dictations: [], drafts: [old.agesFrom], now: now))
        XCTAssertTrue(KeepRule.deletes(.never, dictations: [pinned], drafts: [], now: now), "Never takes the pinned ones too")
        XCTAssertFalse(KeepRule.deletes(.never, dictations: [], drafts: [], now: now))
    }

    /// The time that counts already deletes nothing when it is chosen again.
    func testTheSameTimeChosenAgainAsksNothing() {
        let old = (agesFrom: Date(timeIntervalSinceNow: -90 * 86_400), isKept: false)
        for choice in HistoryRetention.allCases {
            XCTAssertFalse(
                KeepRule.asks(choice, insteadOf: choice, isMoreThere: true, dictations: [old], drafts: [old.agesFrom])
            )
        }
        XCTAssertTrue(KeepRule.asks(.sevenDays, insteadOf: .forever, isMoreThere: false, dictations: [old], drafts: []))
        XCTAssertFalse(KeepRule.asks(.forever, insteadOf: .sevenDays, isMoreThere: true, dictations: [old], drafts: []))
        // Words can also wait in a copy of a list that was damaged.
        XCTAssertTrue(KeepRule.asks(.never, insteadOf: .forever, isMoreThere: true, dictations: [], drafts: []))
        XCTAssertFalse(KeepRule.asks(.never, insteadOf: .forever, isMoreThere: false, dictations: [], drafts: []))
        XCTAssertFalse(KeepRule.asks(.sevenDays, insteadOf: .forever, isMoreThere: true, dictations: [], drafts: []))
    }

    func testANumberChosenInAnEarlierVersionIsSaid() {
        XCTAssertEqual(KeepRule.value(.forever, limit: 0), "Forever")
        XCTAssertEqual(KeepRule.value(.forever, limit: 20), "Last 20")
        XCTAssertEqual(KeepRule.value(.thirtyDays, limit: 20), "30 days, and only the last 20")
        XCTAssertEqual(KeepRule.value(.never, limit: 20), "Never")
    }

    // MARK: Voices and licences

    func testManyNamesEndInDots() {
        XCTAssertEqual(VoiceNames.value(["Anna", "Maya"]), "Anna, Maya")
        XCTAssertEqual(VoiceNames.value(["Anna", "Maya", "Ivan", "Eleni"]), "Anna, Maya, Ivan…")
    }

    func testALicenceIsReadInParts() {
        XCTAssertEqual(LicenceText.parts("One\nline\r\n\r\n\n\nTwo\n"), ["One\nline", "Two"])
    }

    // MARK: Shortcuts

    func testKeysOfAnotherRowAreTaken() {
        let record = KeyCombination(keyCode: 15, modifiers: [.control, .command])
        let paste = KeyCombination(keyCode: 9, modifiers: [.control, .command])
        let all: [(row: Setting, keys: KeyCombination?)] = [(.recordKeys, record), (.pasteKeys, paste), (.editKeys, nil)]
        XCTAssertEqual(ShortcutPlan.taken(all, except: .recordKeys), [paste: Setting.pasteKeys.title])
    }

    // MARK: Models

    func testAReadyModelIsAWordThatCanBeChanged() {
        let plan = ModelRowPlan(ModelStatus.make(state: .ready(directory: URL(filePath: "/")), place: .settings), idle: "25 languages")
        XCTAssertTrue(plan.showsReady)
        XCTAssertTrue(plan.canDelete)
        XCTAssertEqual(plan.hint, "25 languages")
        XCTAssertTrue(plan.pills.isEmpty)
    }

    func testAMissingModelIsAPill() {
        let plan = ModelRowPlan(ModelStatus.make(state: .notInstalled, place: .settings), idle: nil)
        XCTAssertFalse(plan.showsReady)
        XCTAssertEqual(plan.pills, [.install])
        XCTAssertNotNil(plan.hint)
    }

    func testAModelOnItsWayShowsHowFarItIs() {
        let status = ModelStatus.make(
            state: .downloading(receivedBytes: 50_000_000, totalBytes: 100_000_000), place: .settings
        )
        let plan = ModelRowPlan(status, idle: nil)
        XCTAssertEqual(plan.progress, 0.5)
        XCTAssertEqual(plan.pills, [.cancel])
        XCTAssertFalse(plan.canDelete)
        XCTAssertFalse(plan.showsReady)
    }

    func testHebrewWithoutAKeyboardOffersTheKeyboard() {
        let status = ModelStatus.hebrew(
            state: .ready(directory: URL(filePath: "/")), place: .settings, downloadMegabytes: 600, hasKeyboard: false
        )
        let plan = ModelRowPlan(status, idle: nil)
        XCTAssertEqual(plan.pills, [.keyboardSettings])
        XCTAssertTrue(plan.canDelete)
        XCTAssertFalse(plan.showsReady)
    }

    /// It comes with the speech model. Where it did not, Settings offers it,
    /// also to somebody who never asked to be the only one heard: recordings
    /// need it for the names of the people.
    func testTheModelForVoicesCanBeFetchedWhenItIsMissing() {
        for state in [ModelState.notInstalled, .failed(.download("offline")), .repairRequired("x")] {
            XCTAssertTrue(VoiceModelPlan.isShown(state, hasSpeechModel: true, isWaitedFor: false))
            XCTAssertTrue(VoiceModelPlan.isShown(state, hasSpeechModel: false, isWaitedFor: true))
            XCTAssertFalse(
                VoiceModelPlan.isShown(state, hasSpeechModel: false, isWaitedFor: false), "it comes with the speech model"
            )
        }
        XCTAssertTrue(
            VoiceModelPlan.isShown(.downloading(receivedBytes: 1, totalBytes: 2), hasSpeechModel: false, isWaitedFor: false)
        )
        XCTAssertFalse(
            VoiceModelPlan.isShown(.ready(directory: URL(filePath: "/")), hasSpeechModel: true, isWaitedFor: true)
        )
    }

    // MARK: Permissions and the voice

    func testWhatMacOSHasNotAskedYetIsNoProblem() {
        XCTAssertTrue(PermissionsPlan.isAllowed(microphone: true, typing: .granted, sound: .notChecked))
        XCTAssertTrue(PermissionsPlan.isAllowed(microphone: true, typing: .granted, sound: .unsupported))
        XCTAssertFalse(PermissionsPlan.isAllowed(microphone: true, typing: .granted, sound: .declined))
        XCTAssertFalse(PermissionsPlan.isAllowed(microphone: true, typing: .waitingForSettings, sound: .working))
        XCTAssertFalse(PermissionsPlan.isAllowed(microphone: false, typing: .granted, sound: .working))
    }

    func testAVoiceIsKnownInParts() {
        XCTAssertEqual(VoiceKnowledge.of(isKnown: false, learned: 0.4, needed: 12), .nothing)
        XCTAssertEqual(VoiceKnowledge.of(isKnown: false, learned: 7.9, needed: 12), .part(7, of: 12))
        XCTAssertEqual(VoiceKnowledge.of(isKnown: true, learned: 0, needed: 12), .all)
    }

    // MARK: The command line tool

    func testRemovingTheToolTakesOnlyItsOwnLink() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "ramble-\(UUID().uuidString)")
        let app = home.appending(path: "Ramble.app")
        let tool = app.appending(path: "Contents/MacOS/openramble-cli")
        try FileManager.default.createDirectory(at: tool.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try Data("#!/bin/sh\n".utf8).write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)

        let link = try CommandLineToolInstaller.install(bundleURL: app, homeDirectory: home)
        try CommandLineToolInstaller.remove(bundleURL: app, homeDirectory: home)
        XCTAssertNil(CommandLineToolInstaller.installedLink(bundleURL: app, homeDirectory: home))
        XCTAssertTrue(FileManager.default.fileExists(atPath: tool.path), "the app keeps its tool")

        try Data("mine".utf8).write(to: link)
        try CommandLineToolInstaller.remove(bundleURL: app, homeDirectory: home)
        XCTAssertTrue(FileManager.default.fileExists(atPath: link.path), "what somebody else put there stays")
    }
}
