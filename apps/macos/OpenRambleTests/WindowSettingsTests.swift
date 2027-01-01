import AppKit
import DictationCore
import LocalASR
import SwiftUI
import XCTest

final class WindowSettingsTests: XCTestCase {
    // MARK: The page

    @MainActor
    func testDamagedPermissionDoesNotTurnSendItBackOn() throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        harness.defaults.set(Data("broken".utf8), forKey: RoadmapKeys.sendItPolicy)
        let state = harness.makeState()
        XCTAssertFalse(state.sendItPolicy.allowAllTerminals)
        XCTAssertTrue(state.sendItPolicy.enabledBundleIdentifiers.isEmpty)
    }

    func testEverySettingIsOnThePageOnceAndInOrder() {
        let groups = SettingsGroup.allCases
        XCTAssertEqual([.dictation] + SettingsGroup.opened, groups, "the first page has a door to each of the others")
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
        // Every one has a row.
        let blocks = groups.flatMap { SettingsPlan.blocks(SettingsPlan.rows(of: $0, hasAudioProcesses: true)) }
        XCTAssertEqual(blocks.flatMap(\.rows), Setting.allCases)
        XCTAssertEqual(blocks.map(\.id), SettingsPart.allCases)
    }

    /// What nearly everybody sees first is short.
    func testTheFirstPageIsShort() {
        let blocks = SettingsPlan.blocks(SettingsPlan.rows(of: .dictation))
        XCTAssertEqual(blocks.map(\.rows), [[.key, .microphone, .whoIsHeard, .readsMyLips, .voice, .language, .login]])
    }

    @MainActor
    func testScatteredSwitchesAreGoneAndCameraRowIsSearchable() async throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        let state = harness.makeState()
        let window = WindowModel(), list = ListModel()

        XCTAssertNil(Setting(rawValue: "checksWordsTwice"))
        XCTAssertNil(Setting(rawValue: "learnsYourLips"))
        XCTAssertNil(Setting(rawValue: "secondEarAsksTheVoice"))
        XCTAssertNil(Setting(rawValue: "secondEarHearsLongTakes"))
        XCTAssertNil(Setting(rawValue: "threeMicrophonesEnabled"))

        // Nobody can download its file yet, and there is none here.
        window.search.query = "lips"
        XCTAssertFalse(state.showsReadsMyLipsSetting)
        list.lookBesideTheList(state, window)
        XCTAssertTrue(list.finds.contains(.setting(.readsMyLips)))
        XCTAssertEqual(state.switchMark(.lips).line, .unavailable)

        let eyes = harness.root.appending(path: "mouth.eyes", directoryHint: .notDirectory)
        harness.defaults.set(eyes.path, forKey: AppState.eyesModelPathKey)
        list.lookBesideTheList(state, window)
        XCTAssertEqual(list.finds, [.setting(.readsMyLips)])

        // A switch that is on stays in sight, with or without its file.
        harness.defaults.removeObject(forKey: AppState.eyesModelPathKey)
        state.readsMyLips = true
        list.lookBesideTheList(state, window)
        XCTAssertEqual(list.finds, [.setting(.readsMyLips)], "nothing here to learn lips with")

        let form = harness.root.appending(path: "mouth.ormine", directoryHint: .notDirectory)
        try Data("ORMINE01".utf8).write(to: form)
        harness.defaults.set(form.path, forKey: AppState.lipLearningFormPathKey)
        list.lookBesideTheList(state, window)
        XCTAssertEqual(list.finds, [.setting(.readsMyLips), .setting(.learnMyLips)])

        window.search.query = "camera"
        list.lookBesideTheList(state, window)
        XCTAssertEqual(list.finds, [.setting(.readsMyLips)])

        window.search.query = "Extra downloads"
        list.lookBesideTheList(state, window)
        XCTAssertEqual(list.finds, [.setting(.speechModel)])
    }

    func testTheGuideIsAPageOfTheSource() throws {
        XCTAssertEqual(RambleLinks.guide.absoluteString, "https://github.com/mikwiseman/openramble/blob/main/docs/guide.md")
        var file = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { file.deleteLastPathComponent() }
        file.append(path: "docs/guide.md")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "the link would lead nowhere")
    }

    func testFeedbackOpensOnlyTheBlankPublicDictationForm() {
        XCTAssertEqual(
            RambleLinks.feedback.absoluteString,
            "https://github.com/mikwiseman/openramble/issues/new?template=dictation.yml"
        )
    }

    // MARK: "Send it"

    @MainActor
    func testSendItTerminalSwitchPersistsWithoutChangingAppChoices() throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        let state = harness.makeState()
        let terminal = TargetApplication(bundleIdentifier: "com.apple.Terminal",
                                         processIdentifier: 301, localizedName: "Terminal")
        let chat = TargetApplication(bundleIdentifier: "com.anthropic.claudefordesktop",
                                     processIdentifier: 302, localizedName: "Claude")
        let switchValue = state.binding(\.sendItPolicy.allowAllTerminals)
        XCTAssertTrue(switchValue.wrappedValue)
        state.setSendItEnabled(true, forBundleIdentifier: chat.bundleIdentifier!)
        let original = state.sendItPolicy
        switchValue.wrappedValue = false
        XCTAssertEqual(state.sendItPolicy.enabledBundleIdentifiers, original.enabledBundleIdentifiers)
        XCTAssertEqual(state.sendItPolicy.customSubmitKeys, original.customSubmitKeys)
        let data = try XCTUnwrap(harness.defaults.data(forKey: RoadmapKeys.sendItPolicy))
        XCTAssertEqual(try JSONDecoder().decode(SendItTargetPolicy.self, from: data), state.sendItPolicy)
        for words in ["Check the draft. Send it.", "Проверь текст. Отправь."] {
            XCTAssertNil(state.makePipeline(for: terminal).run(words).output.command)
            XCTAssertEqual(state.makePipeline(for: chat).run(words).output.command, .pressReturn)
        }
        switchValue.wrappedValue = true
        XCTAssertEqual(state.sendItPolicy, original)
        XCTAssertEqual(state.makePipeline(for: terminal).run("Draft ready. Send it.").output.command, .pressReturn)
    }

    func testOldPerAppChoicesCanStillBeTurnedOff() throws {
        var policy = SendItTargetPolicy(enabledBundleIdentifiers: ["old.client"])
        let old = try XCTUnwrap(SendItWords.offered(on: policy.enabledBundleIdentifiers).first { $0.id == "old.client" })
        XCTAssertTrue(old.isOn)
        policy.setEnabled(false, forBundleIdentifier: old.id)
        XCTAssertFalse(SendItWords.offered(on: policy.enabledBundleIdentifiers).contains { $0.id == old.id })
    }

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

    func testSendItOffOrOnlyInSelectedAppsInEveryLanguage() {
        for language in AppLanguage.allCases {
            let off = L10n.tr("Off", language: language)
            let terminals = SendItWords.terminalsTitle(language: language)
            XCTAssertEqual(SendItWords.value(on: [], terminals: false, language: language), off)
            XCTAssertEqual(SendItWords.value(on: [], terminals: true, language: language), terminals)

            let slack: Set<String> = ["com.tinyspeck.slackmacgap"]
            // Foundation can isolate a Latin name in its Hebrew list format.
            let name = SendItWords.value(on: slack, terminals: false, language: language)
            XCTAssertTrue(name == "Slack" || (language.isRightToLeft && name == "\u{2068}Slack\u{2069}"), name)
            let two = slack.union(["com.openai.chat"])
            let pair = SendItWords.value(on: two, terminals: false, language: language)
            XCTAssertTrue(pair.contains("ChatGPT") && pair.contains("Slack"), pair)
            XCTAssertFalse(pair.contains(terminals))
            let many = SendItWords.value(on: two.union(["com.anthropic.claudefordesktop"]),
                                         terminals: false, language: language)
            XCTAssertTrue(many.contains("Claude") && many.contains("+2"), many)
            let prior = SendItWords.value(on: ["old.bundle"], terminals: false, language: language)
            XCTAssertNotEqual(prior, off)
            XCTAssertFalse(prior.contains(terminals))
            let previous = SendItWords.offered(on: ["old.bundle"]).first { $0.id == "old.bundle" }
            XCTAssertEqual(previous?.isOn, true)
        }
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

    /// Every text of `licenses/` is in the app and on the page.
    func testTheAppCarriesAndShowsEveryLicence() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        let project = String(decoding: try LocalFile.read(root.appending(path: "apps/macos/project.yml")), as: UTF8.self)
        let shown = Set(LicenceText.bundledFiles.map { $0.extension.isEmpty ? $0.name : "\($0.name).\($0.extension)" })
        let texts = try FileManager.default.contentsOfDirectory(atPath: root.appending(path: "licenses").path)
            .filter { $0.hasSuffix(".txt") && $0 != "CC-BY-4.0.txt" }
        XCTAssertGreaterThan(texts.count, 5)
        for text in texts {
            XCTAssertTrue(shown.contains(text), text)
            XCTAssertTrue(project.contains("licenses/\(text)"), text)
        }
        for made in ["ore-NOTICE.txt", "Sparkle-LICENSE.txt", "Rust-LICENSES.txt", "Parakeet-CC-BY-4.0.txt", "lessons-LICENSES.txt"] {
            XCTAssertTrue(shown.contains(made), made)
        }
    }

    // MARK: Shortcuts

    func testKeysOfAnotherRowAreTaken() {
        let record = KeyCombination(keyCode: 15, modifiers: [.control, .command])
        let paste = KeyCombination(keyCode: 9, modifiers: [.control, .command])
        let all: [(row: Setting, keys: KeyCombination?)] = [(.recordKeys, record), (.pasteKeys, paste), (.editKeys, nil)]
        XCTAssertEqual(ShortcutPlan.taken(all, except: .recordKeys), [paste: Setting.pasteKeys.title])
    }

    /// ⌃⌘S (and ⇧⌘K where Voice Control is in the menu) belong to the app's own menu,
    /// so assigning them as a global shortcut is refused and pre-existing bindings are detected.
    func testAppMenuShortcutsAreReservedAgainstGlobalShortcuts() {
        let all: [(row: Setting, keys: KeyCombination?)] = [(.recordKeys, .controlCommandR), (.screenKeys, nil)]
        let reserved = ShortcutPlan.taken(
            all, except: .screenKeys, including: ShortcutPlan.menuShortcuts(language: .english)
        )
        XCTAssertEqual(reserved[.controlCommandS], L10n.mac("Show or hide the list", language: .english))
        XCTAssertEqual(reserved[.shiftCommandK], VoiceControlSheet.menuTitle(for: .english))
        XCTAssertNil(ShortcutPlan.menuShortcuts(language: .german)[.shiftCommandK])
        XCTAssertFalse(ShortcutPlan.isUsed(.controlCommandS, in: all))
        XCTAssertTrue(ShortcutPlan.isUsed(.controlCommandS, in: all + [(.screenKeys, .controlCommandS)]))
    }

    // MARK: Models

    func testAReadyModelOnlyWaitsToBeDeleted() {
        let plan = ModelRowPlan(ModelStatus.make(state: .ready(directory: URL(filePath: "/")), place: .settings), idle: "25 languages")
        XCTAssertTrue(plan.isReady)
        XCTAssertTrue(plan.canDelete)
        XCTAssertEqual(plan.hint, "25 languages")
        XCTAssertTrue(plan.pills.isEmpty)
    }

    func testAMissingModelIsAPill() {
        let plan = ModelRowPlan(ModelStatus.make(state: .notInstalled, place: .settings), idle: nil)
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
    }

    func testHebrewWithoutAKeyboardOffersTheKeyboard() {
        let status = ModelStatus.hebrew(
            state: .ready(directory: URL(filePath: "/")), place: .settings, downloadMegabytes: 600, hasKeyboard: false
        )
        let plan = ModelRowPlan(status, idle: nil)
        XCTAssertEqual(plan.pills, [.keyboardSettings])
        XCTAssertTrue(plan.canDelete)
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
