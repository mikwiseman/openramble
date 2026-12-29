import AppKit
import DictationCore
import SwiftUI
import XCTest

private final class OffscreenSettingsWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

final class SettingsSearchTests: XCTestCase {
    func testTheWelcomePersonalizationLabelFindsAvailableSettingsAfterDismissal() {
        for language in [AppLanguage.english, .russian] {
            let caption = L10n.mac("Personalize on this Mac", language: language)
            let cameraOff = Setting.matching(
                caption, showsReadsMyLips: true, showsLearnMyLips: false,
                hasAudioProcesses: true, language: language
            )
            XCTAssertTrue(cameraOff.contains(.speechModel), caption)
            XCTAssertFalse(cameraOff.contains(.learnMyLips), caption)

            let cameraOn = Setting.matching(
                caption, showsReadsMyLips: true, showsLearnMyLips: true,
                hasAudioProcesses: true, language: language
            )
            XCTAssertTrue(cameraOn.contains(.speechModel), caption)
            XCTAssertTrue(cameraOn.contains(.learnMyLips), caption)

            // Existing terms still go to the actual switch, even if the umbrella
            // name now belongs to two rows.
            let voice = L10n.mac("Learn from my dictations", language: language)
            let lips = L10n.mac("Learn my lips", language: language)
            XCTAssertEqual(Setting.matching(voice, language: language).first, .speechModel)
            XCTAssertEqual(Setting.matching(lips, language: language).first, .learnMyLips)
        }
    }

    func testWelcomeLabelsLeadBackToTheListenerAndWhisperLesson() {
        for language in AppLanguage.allCases {
            for (query, target) in [
                (L10n.mac("In a café", language: language), Setting.whoIsHeard),
                (L10n.mac("Whisper", language: language), Setting.voice),
            ] {
                let place = "\(language.rawValue) \(query)"
                // The sidebar shows at most five setting matches.
                let hits = Setting.matching(query, language: language)
                XCTAssertTrue(hits.prefix(5).contains(target), place)
                guard case let .matches(groups) = SettingsPlan.search(query, language: language) else {
                    XCTFail(place)
                    continue
                }
                XCTAssertTrue(groups.contains { $0.group == .dictation && $0.matches.contains(target) }, place)
            }
        }
    }

    // MARK: - Required English and Russian queries

    func testRequiredVoiceQueriesFindWhoIsHeardOrVoice() {
        for query in ["only me", "Only Me", "voice only", "onyl me", "whisper"] {
            let found = Setting.matching(query, hasAudioProcesses: true, language: .english)
            XCTAssertTrue(
                found.contains(.whoIsHeard) || found.contains(.voice),
                "English query '\(query)' found \(found)"
            )
        }
        XCTAssertEqual(Setting.matching("only me", hasAudioProcesses: true, language: .english).first, .whoIsHeard)
        XCTAssertEqual(Setting.matching("Only Me", hasAudioProcesses: true, language: .english).first, .whoIsHeard)
        XCTAssertEqual(Setting.matching("onyl me", hasAudioProcesses: true, language: .english).first, .whoIsHeard)

        for query in ["только я", "шепот", "шёпот"] {
            let found = Setting.matching(query, hasAudioProcesses: true, language: .russian)
            XCTAssertTrue(
                found.contains(.whoIsHeard) || found.contains(.voice),
                "Russian query '\(query)' found \(found)"
            )
        }
        XCTAssertEqual(
            Setting.matching("шепот", hasAudioProcesses: true, language: .russian),
            Setting.matching("шёпот", hasAudioProcesses: true, language: .russian)
        )
    }

    /// A whisper is explained and tried at "My voice". What Ramble decides by itself has no
    /// row, so the search doesn't lead to one, and to nothing that rests. What waits for a
    /// switch is found by its name.
    func testAWhisperIsFoundWhereItIsTried() {
        XCTAssertEqual(Setting.matching("whisper", language: .english).first, .voice)
        XCTAssertEqual(Setting.matching("шёпот", language: .russian).first, .voice)
        let rows = Set(EarlyAccess(atRest: Experiment.atRest).rows().map(\.id))
        for language in AppLanguage.allCases {
            let known = Setting.tryEarly.searchEntry(language: language).hints
            for experiment in Experiment.all {
                let title = experiment.title(language)
                XCTAssertEqual(known.contains(title), rows.contains(experiment.id), "\(language.rawValue) \(title)")
                guard rows.contains(experiment.id) else { continue }
                XCTAssertTrue(Setting.matching(title, language: language).contains(.tryEarly), "\(language.rawValue) \(title)")
            }
        }
    }

    // MARK: - Sidebar uses the same finder

    func testSidebarSearchFindsOnlyMeAndWhisper() {
        let original = L10n.shared.language
        defer { L10n.shared.language = original }
        L10n.shared.language = .english

        let onlyMe = ListFind.matching("only me", words: [], snippets: [])
        XCTAssertEqual(onlyMe.first, .setting(.whoIsHeard))

        let onylMe = ListFind.matching("onyl me", words: [], snippets: [])
        XCTAssertEqual(onylMe.first, .setting(.whoIsHeard))

        let whisper = ListFind.matching("whisper", words: [], snippets: [])
        XCTAssertTrue(whisper.contains(.setting(.voice)) || whisper.contains(.setting(.whoIsHeard)))
    }

    // MARK: - Every choice of every menu in all 26 languages

    func testEveryChoiceOfEveryMenuFindsItsOwnSettingInEveryLanguage() {
        for language in AppLanguage.allCases {
            for setting in Setting.allCases {
                let choices = setting.choices(language: language)
                for choice in choices where !SettingsFinder.isQueryEmpty(choice) {
                    let found = Setting.matching(choice, hasAudioProcesses: true, language: language)
                    XCTAssertTrue(
                        found.contains(setting),
                        "[\(language.rawValue)] choice '\(choice)' did not find \(setting.rawValue); got \(found.map(\.rawValue))"
                    )
                }
            }
        }
    }

    // MARK: - Whole page, grouped results, nothing found

    func testEmptyQueryShowsWholePageAndResultsGroupBySection() {
        XCTAssertEqual(SettingsPlan.search("", hasAudioProcesses: true, language: .english), .wholePage)
        XCTAssertEqual(SettingsPlan.search("   ", hasAudioProcesses: true, language: .english), .wholePage)
        XCTAssertEqual(SettingsPlan.search("zzzxqwyv", hasAudioProcesses: true, language: .english), .nothingFound)

        let result = SettingsPlan.search("only me", hasAudioProcesses: true, language: .english)
        guard case let .matches(sections) = result else {
            return XCTFail("Expected matches, got \(result)")
        }
        XCTAssertEqual(sections.first?.group, .dictation)
        XCTAssertEqual(sections.first?.matches.first, .whoIsHeard)
    }

    // MARK: - What a person chose before stays chosen

    /// The words that 0.70 (143) wrote into the settings, letter by letter. The
    /// search reads the names of the choices, and must never change these.
    func testChoicesStoredByAnEarlierVersionReadTheSame() {
        XCTAssertEqual(
            ["fn", "rightCommand", "rightOption", "leftControl", "leftCommand", "leftOption", "rightControl"]
                .map(DictationHotkey.init(rawValue:)),
            [.fn, .rightCommand, .rightOption, .leftControl, .leftCommand, .leftOption, .rightControl]
        )
        XCTAssertEqual(["menuBar", "dock", "both"].map(AppPresence.init(rawValue:)), [.menuBar, .dock, .both])
        XCTAssertEqual(
            ["forever", "30d", "7d", "24h", "never"].map(HistoryRetention.init(rawValue:)),
            [.forever, .thirtyDays, .sevenDays, .twentyFourHours, .never]
        )
        XCTAssertEqual(["top", "notch", "bottom"].map(DictationOverlayPlacement.init(rawValue:)), [.top, .notch, .bottom])
        XCTAssertEqual(["normal", "small", "tiny"].map(DictationOverlaySize.init(rawValue:)), [.normal, .small, .tiny])
        XCTAssertEqual(["system", "light", "dark"].map(RambleAppearance.init(rawValue:)), [.system, .light, .dark])
        XCTAssertEqual(RambleAppearance.key, "rambleAppearance")
        XCTAssertEqual(DictationHotkey.allCases.count, 7)
        XCTAssertEqual(AppPresence.allCases.count, 3)
        XCTAssertEqual(HistoryRetention.allCases.count, 5)
        XCTAssertEqual(DictationOverlayPlacement.allCases.count, 3)
        XCTAssertEqual(DictationOverlaySize.allCases.count, 3)
        XCTAssertEqual(RambleAppearance.allCases.count, 3)
    }

    // MARK: - Command F routing and typing state

    @MainActor
    func testCommandFOnSettingsFocusesSettingsSearchAndElsewhereFocusesSidebar() {
        let window = WindowModel()
        XCTAssertEqual(window.searchCalls, 0)
        XCTAssertEqual(window.settingsSearchCalls, 0)

        // On Home: Command F opens sidebar search as before.
        window.openSearch()
        XCTAssertEqual(window.searchCalls, 1)
        XCTAssertEqual(window.settingsSearchCalls, 0)
        XCTAssertEqual(window.isListHidden, false)

        // On Settings: Command F targets Settings' own search and tucks away an overlay sidebar.
        window.openSettings(.dictation)
        window.isListHidden = false
        window.openSearch()
        XCTAssertEqual(window.searchCalls, 1)
        XCTAssertEqual(window.settingsSearchCalls, 1)
        XCTAssertNil(window.isListHidden)

        // Typing state stays true while either search field holds focus.
        window.isTypingSidebarSearch = true
        window.isTypingSettingsSearch = true
        window.isTypingSidebarSearch = false
        XCTAssertTrue(window.isTypingSearch)
        XCTAssertNil(window.key(.defaultAction))
        window.isTypingSettingsSearch = false
        XCTAssertFalse(window.isTypingSearch)
        XCTAssertNotNil(window.key(.defaultAction))
    }

    // MARK: - Changing a switch in search results updates the real setting

    @MainActor
    func testTogglingASwitchInSettingsSearchResultsChangesTheSettingAndClearingRestoresPage() async throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        let state = harness.makeState()
        let model = WindowModel()
        model.openSettings(.dictation)

        let content = NSHostingController(rootView: SettingsPage(state: state, window: model))
        let window = OffscreenSettingsWindow(contentViewController: content)
        window.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 760, height: 680))
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderBack(nil)
        defer { window.close() }

        // The switches are drawn, so they are asked for the way a screen reader does.
        NSApplication.shared.finishLaunching()
        window.title = "Settings search"
        func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
        }
        func switches(in element: AXUIElement) -> [AXUIElement] {
            let children = value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
            let own = value(element, kAXRoleAttribute) as? String == kAXCheckBoxRole ? [element] : []
            return own + children.flatMap { switches(in: $0) }
        }
        func switches() -> [AXUIElement] {
            let windows = value(AXUIElementCreateApplication(getpid()), kAXWindowsAttribute) as? [AXUIElement] ?? []
            return windows.filter { value($0, kAXTitleAttribute) as? String == window.title }.flatMap { switches(in: $0) }
        }

        func waitUntil(_ condition: @MainActor () -> Bool, _ what: String) async throws {
            for _ in 0..<200 {
                if condition() { return }
                try await Task.sleep(for: .milliseconds(25))
            }
            XCTFail("Timed out waiting for \(what)")
        }

        // Whole page initially has multiple switches.
        try await waitUntil({ switches().count > 1 }, "full Settings switches")

        // Command F on Settings focuses its search field.
        model.openSearch()
        try await waitUntil({ window.firstResponder is NSTextView }, "Settings search focus")
        let field = try XCTUnwrap(window.firstResponder as? NSTextView)

        // Typing filters down to the single matching row ("Add a space after each dictation").
        field.insertText("trailing space", replacementRange: NSRange(location: 0, length: 0))
        try await waitUntil({ switches().count == 1 }, "filtered single switch")

        let before = state.appendsTrailingSpace
        let match = try XCTUnwrap(switches().first)
        XCTAssertEqual(AXUIElementPerformAction(match, kAXPressAction as CFString), .success)
        try await waitUntil({ state.appendsTrailingSpace == !before }, "setting toggle in search results")
        XCTAssertEqual(state.appendsTrailingSpace, !before)

        // Emptying the search field restores the whole page.
        field.insertText("", replacementRange: NSRange(location: 0, length: field.string.utf16.count))
        try await waitUntil({ switches().count > 1 }, "restored Settings page")
    }

    // MARK: - The search and a shortcut that waits for keys

    /// Search "paste", click its shortcut, click back into the search and press
    /// Delete: the key is for the text, and the shortcut stays.
    @MainActor
    func testACaretInTheSearchEndsTheRecordingOfAShortcut() throws {
        let window = OffscreenSettingsWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 300, height: 100),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let field = NSTextField(frame: NSRect(x: 20, y: 40, width: 200, height: 24))
        window.contentView?.addSubview(field)
        let catcher = KeyCatcher()
        catcher.window = { window }
        let row = UUID()
        defer {
            catcher.stop(for: row)
            window.close()
        }
        var caught: [UInt16] = []
        var isRecording = true
        func pressDelete() throws {
            let press = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: "\u{7F}", charactersIgnoringModifiers: "\u{7F}", isARepeat: false, keyCode: 51
            ))
            NSApp.sendEvent(press)
        }

        XCTAssertTrue(window.makeFirstResponder(field))
        XCTAssertTrue(window.firstResponder is NSText)
        catcher.start(for: row, handler: { key, _ in caught.append(key) }, lost: { isRecording = false })
        XCTAssertFalse(window.firstResponder is NSText, "the caret stayed in the search")
        try pressDelete()
        XCTAssertEqual(caught, [51], "the row waits for keys")
        XCTAssertTrue(catcher.isListening)

        XCTAssertTrue(window.makeFirstResponder(field))
        XCTAssertFalse(catcher.isListening)
        XCTAssertFalse(isRecording, "the row was not told")
        try pressDelete()
        XCTAssertEqual(caught, [51], "Delete in the search reached the shortcut")
    }

    @MainActor
    func testSettingsPageRendersAtSmallestWindowWidthAndInHebrewRTL() throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        let state = harness.makeState()
        let window = WindowModel()
        window.openSettings(.dictation)

        let original = L10n.shared.language
        defer { L10n.shared.language = original }

        for language in [AppLanguage.english, .hebrew] {
            L10n.shared.language = language
            let shape = WindowShape(width: 620, isListHidden: nil, page: .settings)
            let view = SettingsPage(state: state, window: window)
                .environment(\.windowShape, shape)
                .environment(\.layoutDirection, language.isRightToLeft ? .rightToLeft : .leftToRight)
                .frame(width: 604, height: 544)
            let host = NSHostingView(rootView: view)
            host.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(host.fittingSize.width, 0)
        }
    }
}
