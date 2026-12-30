import Foundation
import XCTest
@testable import DictationCore

final class SettingsFinderTests: XCTestCase {
    private enum Group: String, CaseIterable, Hashable, Sendable {
        case dictation, recordings, shortcuts, privacy, ramble
    }

    // MARK: - Core Voice Lock / Whisper queries (EN + RU)

    func testRequiredVoiceAndWhoIsHeardQueriesFindExpectedSettings() {
        let englishEntries = makeEntries(language: .english)
        for query in ["only me", "Only Me", "voice only", "onyl me", "whisper"] {
            let found = SettingsFinder.matching(query, in: englishEntries)
            XCTAssertTrue(
                found.contains(.whoIsHeard) || found.contains(.voice),
                "English query '\(query)' found \(found)"
            )
        }
        // "only me" is an exact menu choice of whoIsHeard, so whoIsHeard ranks first.
        XCTAssertEqual(SettingsFinder.matching("only me", in: englishEntries).first, .whoIsHeard)
        XCTAssertEqual(SettingsFinder.matching("Only Me", in: englishEntries).first, .whoIsHeard)
        XCTAssertEqual(SettingsFinder.matching("onyl me", in: englishEntries).first, .whoIsHeard)

        let russianEntries = makeEntries(language: .russian)
        for query in ["только я", "шепот", "шёпот"] {
            let found = SettingsFinder.matching(query, in: russianEntries)
            XCTAssertTrue(
                found.contains(.whoIsHeard) || found.contains(.voice),
                "Russian query '\(query)' found \(found)"
            )
        }
        // Both "шепот" and "шёпот" produce identical results.
        XCTAssertEqual(
            SettingsFinder.matching("шепот", in: russianEntries),
            SettingsFinder.matching("шёпот", in: russianEntries)
        )
    }

    /// "только я" also brought "Закончить, когда я замолчу", because its two
    /// words stand somewhere in the small print of half the page.
    func testAPhraseThatStandsSomewhereBringsOnlyItsOwnRows() {
        for (query, language) in [("только я", AppLanguage.russian), ("Только  Я", .russian),
                                  ("only me", .english), ("only m", .english)] {
            XCTAssertEqual(
                SettingsFinder.matching(query, in: makeEntries(language: language)), [.whoIsHeard, .voice], query
            )
        }
        // No such phrase anywhere: the words may stand apart.
        XCTAssertTrue(SettingsFinder.matching("me only", in: makeEntries(language: .english)).contains(.whoIsHeard))
        // One group has the phrase, the other one only the words.
        let page = SettingsFinder.grouped("only me", groups: [
            (group: Group.dictation, entries: [SettingsFinder.Entry(id: "phrase", title: "Hears", choices: ["Only me"])]),
            (group: Group.privacy, entries: [SettingsFinder.Entry(id: "words", title: "Only on this Mac", hints: ["Tell me more"])]),
        ])
        XCTAssertEqual(page, .matches([.init(group: .dictation, matches: ["phrase"])]))
    }

    // MARK: - Word order, typos, diacritics, ranking

    func testWordsMatchInAnyOrder() {
        let entries = makeEntries(language: .english)
        let forward = SettingsFinder.matching("other people", in: entries)
        let reversed = SettingsFinder.matching("people other", in: entries)
        XCTAssertTrue(forward.contains(.whoIsHeard))
        XCTAssertEqual(Set(forward), Set(reversed))

        let choiceReversed = SettingsFinder.matching("command right", in: entries)
        XCTAssertEqual(choiceReversed.first, .key)
    }

    func testOneLetterTypoInWordsOfFiveOrMoreLetters() {
        let entries = makeEntries(language: .english)
        // Substitution (7 letters)
        XCTAssertTrue(SettingsFinder.matching("whispar", in: entries).contains(.voice))
        // Deletion (6 letters -> 7)
        XCTAssertTrue(SettingsFinder.matching("whispr", in: entries).contains(.voice))
        // Insertion (8 letters -> 7)
        XCTAssertTrue(SettingsFinder.matching("whispper", in: entries).contains(.voice))
        // Adjacent transposition (7 letters)
        XCTAssertTrue(SettingsFinder.matching("whsiper", in: entries).contains(.voice))
        // Longer word typo
        XCTAssertTrue(SettingsFinder.matching("microphome", in: entries).contains(.microphone))
        // Two edits must NOT match
        XCTAssertFalse(SettingsFinder.matching("whispa", in: entries).contains(.voice))
        // Short 4-letter substitution must NOT falsely match
        XCTAssertFalse(SettingsFinder.matching("mark", in: entries).contains(.appearance))
        // Short 4-letter adjacent transposition DOES match ("onyl me")
        XCTAssertTrue(SettingsFinder.matching("onyl me", in: entries).contains(.whoIsHeard))
    }

    func testDiacriticsAndScriptEquivalentsFoldCleanly() {
        XCTAssertEqual(SettingsFinder.normalize("шёпот"), SettingsFinder.normalize("шепот"))
        XCTAssertEqual(SettingsFinder.normalize("café"), SettingsFinder.normalize("cafe"))
        XCTAssertEqual(SettingsFinder.normalize("Café"), SettingsFinder.normalize("CAFE"))
        // Hebrew with RTL mark U+200F still normalizes to the same tokens.
        XCTAssertEqual(SettingsFinder.tokens(of: "\u{200F}רק אני"), SettingsFinder.tokens(of: "רק אני"))
    }

    func testBestFitRanksFirstWithinEachGroup() {
        let entries: [SettingsFinder.Entry<String>] = [
            .init(id: "keywordHit", title: "Alpha", keywords: ["whisper"]),
            .init(id: "choiceHit", title: "Beta", choices: ["Whisper"]),
            .init(id: "titleHit", title: "Whisper"),
            .init(id: "typoHit", title: "Gamma", keywords: ["whispers"]),
        ]
        let grouped = SettingsFinder.grouped("whisper", groups: [(group: Group.dictation, entries: entries)])
        guard case let .matches(sections) = grouped else {
            return XCTFail("Expected matches, got \(grouped)")
        }
        XCTAssertEqual(sections.count, 1)
        XCTAssertEqual(sections[0].group, .dictation)
        XCTAssertEqual(sections[0].matches, ["titleHit", "choiceHit", "keywordHit", "typoHit"])
    }

    func testEmptyQueryShowsWholePageAndUnknownShowsNothingFound() {
        let groups: [(group: Group, entries: [SettingsFinder.Entry<SettingsSearchKey>])] = [
            (.dictation, makeEntries(language: .english).filter { group(of: $0.id) == .dictation }),
            (.privacy, makeEntries(language: .english).filter { group(of: $0.id) == .privacy }),
        ]
        XCTAssertEqual(SettingsFinder.grouped("", groups: groups), .wholePage)
        XCTAssertEqual(SettingsFinder.grouped("   \t\n  ", groups: groups), .wholePage)
        XCTAssertEqual(SettingsFinder.grouped("zzzxqwyv", groups: groups), .nothingFound)
    }

    // MARK: - Coverage of all 44 settings and all 26 languages

    func testEverySettingHasThreeToNineExtraWordsInEnglishAndRussian() {
        for key in SettingsSearchKey.allCases {
            let en = SettingsSearchWords.extraWords(for: key, language: .english)
            let ru = SettingsSearchWords.extraWords(for: key, language: .russian)
            XCTAssertGreaterThanOrEqual(en.count, 3, "English too few for \(key)")
            XCTAssertLessThanOrEqual(en.count, 9, "English too many for \(key)")
            XCTAssertGreaterThanOrEqual(ru.count, 3, "Russian too few for \(key)")
            XCTAssertLessThanOrEqual(ru.count, 8, "Russian too many for \(key)")
        }
    }

    func testEveryMenuChoiceFindsItsOwnSettingInEveryLanguage() {
        for language in AppLanguage.allCases {
            let entries = makeEntries(language: language)
            for entry in entries {
                for choice in entry.choices where !SettingsFinder.isQueryEmpty(choice) {
                    let found = SettingsFinder.matching(choice, in: entries)
                    XCTAssertTrue(
                        found.contains(entry.id),
                        "[\(language.rawValue)] choice '\(choice)' did not find \(entry.id); got \(found)"
                    )
                }
            }
        }
    }

    func testOtherLanguagesHaveTranslatedExtraWordsFromLocalizableCatalog() {
        for language in AppLanguage.allCases where language != .english && language != .russian {
            let whoWords = SettingsSearchWords.extraWords(for: .whoIsHeard, language: language)
            let voiceWords = SettingsSearchWords.extraWords(for: .voice, language: language)
            XCTAssertFalse(whoWords.isEmpty, "\(language.rawValue): whoIsHeard extra words empty")
            XCTAssertFalse(voiceWords.isEmpty, "\(language.rawValue): voice extra words empty")
            // Localized "Add my voice" must match voice / whoIsHeard in every language.
            let teach = L10n.tr("Add my voice", language: language)
            let found = SettingsFinder.matching(teach, in: makeEntries(language: language))
            XCTAssertTrue(
                found.contains(.whoIsHeard) || found.contains(.voice),
                "[\(language.rawValue)] localized Teach '\(teach)' did not find voice/whoIsHeard"
            )
        }
    }

    func testExistingRegressionQueriesStayExact() {
        let all = makeEntries(language: .english)
        XCTAssertEqual(SettingsFinder.matching("Voice Lock", in: all), [.whoIsHeard, .voice])
        for language in AppLanguage.allCases {
            let entries = makeEntries(language: language)
            let term = loadMacGlossary(language: language)["Hands-free"] ?? "Hands-free"
            let found = SettingsFinder.matching(term, in: entries)
            XCTAssertEqual(Array(found.prefix(2)), [.key, .handsFreeEnd], language.rawValue)
        }
        for (language, query) in [(AppLanguage.english, "hands-free"), (.english, "hands free"), (.russian, "без удержания")] {
            let found = SettingsFinder.matching(query, in: makeEntries(language: language))
            XCTAssertEqual(Array(found.prefix(2)), [.key, .handsFreeEnd], query)
        }
        XCTAssertEqual(SettingsFinder.matching("Integrations", in: all), [.aiApps, .commandLine])
        XCTAssertEqual(SettingsFinder.matching("Learn from my dictations", in: all), [.speechModel])
        XCTAssertEqual(SettingsFinder.matching("Extra downloads", in: all), [.speechModel])
        XCTAssertEqual(SettingsFinder.matching("camera", in: all), [.readsMyLips])
        XCTAssertEqual(SettingsFinder.matching("lips", in: all), [.readsMyLips, .learnMyLips])
        XCTAssertEqual(SettingsFinder.matching("key", in: all).first, .key)
        XCTAssertEqual(
            SettingsFinder.matching("lips", in: all.filter { $0.id != .learnMyLips }),
            [.readsMyLips]
        )
    }

    func testAllL10nLiteralsInSettingsFinderExistInEveryLanguage() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let source = try String(
            contentsOf: root.appendingPathComponent("Packages/DictationCore/Sources/DictationCore/SettingsFinder.swift"),
            encoding: .utf8
        )
        let callRegex = try NSRegularExpression(
            pattern: #"\bL10n\.tr\(\s*"((?:[^"\\]|\\.)*)"\s*[,)]"#
        )
        let nsSource = source as NSString
        let askedKeys = Set(
            callRegex.matches(in: source, range: NSRange(location: 0, length: nsSource.length)).compactMap { match -> String? in
                let r = match.range(at: 1)
                guard r.location != NSNotFound else { return nil }
                return nsSource.substring(with: r)
            }
        )
        XCTAssertGreaterThan(askedKeys.count, 30)

        for language in AppLanguage.allCases {
            let path = try XCTUnwrap(
                Bundle.module.path(forResource: language.rawValue, ofType: "lproj"),
                "\(language.rawValue) lproj missing"
            )
            let data = try Data(contentsOf: URL(fileURLWithPath: path).appendingPathComponent("Localizable.strings"))
            let catalog = try XCTUnwrap(
                PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String]
            )
            let missing = askedKeys.filter { catalog[$0] == nil }.sorted()
            XCTAssertEqual(missing, [], "\(language.rawValue) missing Localizable.strings keys")
        }
    }

    func testAllMacAppL10nLiteralsInChangedSettingsFilesExistInEveryLanguage() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let macResources = root.appendingPathComponent("apps/macos/OpenRamble/Resources")
        guard FileManager.default.fileExists(atPath: macResources.path) else { return }

        let changedMacFiles = [
            "apps/macos/OpenRamble/UI/Window/Setting.swift",
            "apps/macos/OpenRamble/UI/Window/SettingsPage.swift",
            "apps/macos/OpenRamble/UI/Window/SettingsRules.swift",
            "apps/macos/OpenRamble/UI/Window/SettingsDictation.swift",
            "apps/macos/OpenRamble/UI/Window/SettingsShortcuts.swift",
            "apps/macos/OpenRamble/UI/Window/SettingsPrivacy.swift",
            "apps/macos/OpenRamble/UI/Window/SettingsRamble.swift",
            "apps/macos/OpenRamble/UI/Window/WindowSidebar.swift",
            "apps/macos/OpenRamble/UI/Window/VoiceChoiceRules.swift",
            "apps/macos/OpenRamble/System/GlobalHotkey.swift",
            "apps/macos/OpenRamble/System/SettingsDefaults.swift",
            "apps/macos/OpenRamble/UI/WaitingWords.swift",
            "apps/macos/OpenRamble/UI/OverlayPlacement.swift",
            "apps/macos/OpenRamble/UI/OverlaySize.swift",
        ]
        let callRegex = try NSRegularExpression(
            pattern: #"\bL10n\.(tr|mac)\(\s*(?:"((?:[^"\\]|\\.)*)"\s*(?=[,)]))?"#
        )
        var sharedKeys: Set<String> = []
        var macKeys: Set<String> = []
        for relative in changedMacFiles {
            let fileURL = root.appendingPathComponent(relative)
            let source = try String(contentsOf: fileURL, encoding: .utf8)
            let ns = source as NSString
            for match in callRegex.matches(in: source, range: NSRange(location: 0, length: ns.length)) {
                let kind = ns.substring(with: match.range(at: 1))
                let literal = match.range(at: 2)
                XCTAssertNotEqual(literal.location, NSNotFound, "\(relative): non-literal L10n.\(kind) call")
                guard literal.location != NSNotFound else { continue }
                let key = ns.substring(with: literal)
                if kind == "mac" { macKeys.insert(key) } else { sharedKeys.insert(key) }
            }
        }
        XCTAssertFalse(sharedKeys.isEmpty)
        XCTAssertFalse(macKeys.isEmpty)

        for language in AppLanguage.allCases {
            let sharedPath = try XCTUnwrap(Bundle.module.path(forResource: language.rawValue, ofType: "lproj"))
            let sharedData = try Data(contentsOf: URL(fileURLWithPath: sharedPath).appendingPathComponent("Localizable.strings"))
            let sharedCatalog = try XCTUnwrap(
                PropertyListSerialization.propertyList(from: sharedData, format: nil) as? [String: String]
            )
            let glossaryURL = macResources.appendingPathComponent("\(language.rawValue).lproj/Glossary.strings")
            let glossaryData = try Data(contentsOf: glossaryURL)
            let glossaryCatalog = try XCTUnwrap(
                PropertyListSerialization.propertyList(from: glossaryData, format: nil) as? [String: String]
            )
            let missingShared = sharedKeys.filter { sharedCatalog[$0] == nil }.sorted()
            XCTAssertEqual(missingShared, [], "\(language.rawValue) missing Localizable keys")
            if language != .english {
                let missingMac = macKeys.filter { sharedCatalog[$0] == nil && glossaryCatalog[$0] == nil }.sorted()
                XCTAssertEqual(missingMac, [], "\(language.rawValue) missing Glossary/Localizable keys")
            }
        }
    }

    // MARK: - Helpers mirroring Setting entries using DictationCore strings (+ Glossary if present)

    private func group(of key: SettingsSearchKey) -> Group {
        switch key {
        case .key, .microphone, .whoIsHeard, .voice, .readsMyLips, .learnMyLips, .liveWords, .wordsPlace, .windowSize, .handsFreeEnd,
             .quieterSound, .pauseMusic, .spaceAfter, .soundWhenNotLanded, .sendIt: .dictation
        case .callOffer, .knownVoices: .recordings
        case .recordKeys, .screenKeys, .momentKeys, .pasteKeys, .editKeys, .clicker: .shortcuts
        case .keep, .cover, .spotlight, .everything, .permissions, .devices: .privacy
        case .appearance, .language, .presence, .login, .aiApps, .commandLine, .speechModel, .hebrew,
             .updates, .tryEarly, .version, .problemLog, .report, .howItWorks, .credits: .ramble
        }
    }

    private func makeEntries(language: AppLanguage) -> [SettingsFinder.Entry<SettingsSearchKey>] {
        let glossary = loadMacGlossary(language: language)
        func mac(_ key: String) -> String {
            glossary[key] ?? L10n.tr(key, language: language)
        }
        return SettingsSearchKey.allCases.map { key in
            SettingsFinder.Entry(
                id: key,
                title: title(of: key, language: language, mac: mac),
                choices: choices(of: key, language: language, mac: mac),
                oldNames: oldNames(of: key, language: language, mac: mac),
                hints: hints(of: key, language: language, mac: mac),
                keywords: SettingsSearchWords.extraWords(for: key, language: language)
            )
        }
    }

    private func title(of key: SettingsSearchKey, language: AppLanguage, mac: (String) -> String) -> String {
        switch key {
        case .key: mac("Dictation key")
        case .microphone: L10n.tr("Microphone", language: language)
        case .whoIsHeard: mac("Who Ramble listens to")
        case .voice: mac("My voice")
        case .readsMyLips: mac("Read my lips")
        case .learnMyLips: mac("Learn my lips")
        case .liveWords: mac("Show words while I talk")
        case .wordsPlace: mac("Where the dictation window appears")
        case .windowSize: mac("Size of the dictation window")
        case .handsFreeEnd: mac("Finish when I stop talking")
        case .quieterSound: mac("Turn sound down while I talk")
        case .pauseMusic: mac("Pause music while I talk")
        case .spaceAfter: mac("Add a space after each dictation")
        case .soundWhenNotLanded: mac("Play a sound if the text wasn’t pasted")
        case .sendIt: mac("Say “send it” to press Return")
        case .callOffer: mac("Ask to record when a call starts")
        case .knownVoices: mac("People I named in recordings")
        case .recordKeys: mac("Record me and this Mac’s sound")
        case .screenKeys: mac("Record the screen")
        case .momentKeys: mac("Bookmark this moment")
        case .pasteKeys: mac("Paste the last dictation")
        case .editKeys: mac("Edit selected text by voice")
        case .clicker: mac("Dictate with the mouse or a remote")
        case .keep: mac("Keep my dictations")
        case .cover: mac("Hide the text")
        case .spotlight: mac("Find my words in Spotlight")
        case .everything: mac("My dictations on this Mac")
        case .permissions: mac("Permissions")
        case .devices: mac("My devices")
        case .appearance: mac("Appearance")
        case .language: mac("Language")
        case .presence: mac("Show Ramble in")
        case .login: mac("Start at login")
        case .aiApps: mac("Let AI apps use my dictations")
        case .commandLine: mac("Terminal command")
        case .speechModel: L10n.tr("Speech model", language: language)
        case .hebrew: L10n.tr("Hebrew", language: language)
        case .updates: mac("Look for updates")
        case .tryEarly: mac("Try new things early")
        case .version: mac("Version")
        case .problemLog: mac("Keep notes about problems")
        case .report: mac("Report a problem")
        case .howItWorks: L10n.tr("How Ramble works", language: language)
        case .credits: mac("Made with")
        }
    }

    private func choices(of key: SettingsSearchKey, language: AppLanguage, mac: (String) -> String) -> [String] {
        switch key {
        case .key:
            [
                "Fn", "Fn (🌐)",
                L10n.tr("Right Command", language: language), L10n.tr("Right ⌘", language: language),
                L10n.tr("Right Option", language: language), L10n.tr("Right ⌥", language: language),
                L10n.tr("Left Control", language: language), L10n.tr("Left ⌃", language: language),
                L10n.tr("Left Command", language: language), L10n.tr("Left ⌘", language: language),
                L10n.tr("Left Option", language: language), L10n.tr("Left ⌥", language: language),
                L10n.tr("Right Control", language: language), L10n.tr("Right ⌃", language: language),
            ]
        case .microphone:
            [L10n.tr("System default", language: language)]
        case .whoIsHeard:
            [mac("Only me"), mac("Everyone"), mac("Add my voice…")]
        case .voice:
            [
                L10n.tr("Add my voice", language: language),
                mac("Ramble knows it"),
                mac("Read the lines again…"),
                mac("Add my whisper…"),
                mac("Whisper again…"),
                mac("Remove whisper"),
                mac("Remove other language"),
                mac("Delete my voice…"),
            ]
        case .wordsPlace:
            [L10n.tr("Top", language: language), L10n.tr("Notch", language: language), L10n.tr("Bottom", language: language)]
        case .windowSize:
            [mac("Normal"), mac("Small"), mac("Tiny")]
        case .sendIt:
            [mac("In terminals")] + SendItTargetPolicy.defaultOptInAppCatalog.map(\.displayName)
        case .clicker:
            [L10n.tr("Mouse side buttons", language: language), L10n.tr("Presentation remote", language: language), mac("Both"), L10n.tr("Off", language: language)]
        case .keep:
            [
                L10n.tr("Forever", language: language),
                L10n.tr("30 days", language: language),
                L10n.tr("7 days", language: language),
                L10n.tr("24 hours", language: language),
                L10n.tr("Never", language: language),
            ]
        case .everything:
            [L10n.tr("Show in Finder", language: language), L10n.tr("Export…", language: language), L10n.tr("Delete all…", language: language)]
        case .devices:
            [L10n.tr("Add a device", language: language), mac("Add a device nearby…"), mac("Show my devices…")]
        case .appearance:
            [mac("Same as the Mac"), mac("Light"), mac("Dark")]
        case .language:
            AppLanguage.allCases.map(\.title)
        case .presence:
            [L10n.tr("Menu bar and Dock", language: language), L10n.tr("Menu bar", language: language), L10n.tr("Dock", language: language)]
        case .aiApps:
            [L10n.tr("Connect", language: language), L10n.tr("Connected", language: language), L10n.tr("Reconnect", language: language), mac("Copy a prompt that fills my dictionary")]
        case .commandLine:
            [L10n.tr("Install", language: language), mac("Installed"), mac("How to use it…"), L10n.tr("Reinstall", language: language), mac("Remove…")]
        case .credits:
            [mac("Credits"), mac("Models and libraries…"), mac("All licenses…"), mac("Source code on GitHub")]
        default:
            []
        }
    }

    private func oldNames(of key: SettingsSearchKey, language: AppLanguage, mac: (String) -> String) -> [String] {
        switch key {
        case .key, .handsFreeEnd: [mac("Hands-free")]
        case .whoIsHeard, .voice: [L10n.tr("Voice Lock", language: language)]
        case .keep, .everything: [L10n.tr("History", language: language)]
        case .permissions: [L10n.tr("Accessibility", language: language)]
        case .recordKeys: [L10n.tr("Record", language: language)]
        case .aiApps, .commandLine: [L10n.tr("Integrations", language: language)]
        case .speechModel: [mac("Extra downloads"), mac("Learn from my dictations")]
        default: []
        }
    }

    private func hints(of key: SettingsSearchKey, language: AppLanguage, mac: (String) -> String) -> [String] {
        switch key {
        case .readsMyLips: [mac("Camera pictures stay in memory on this Mac and are never saved.")]
        case .learnMyLips: [mac("Saves measurements of how your lips move, only on this Mac.")]
        case .windowSize: [mac("It gets bigger when you need to do something.")]
        case .handsFreeEnd: [mac("Only when you don’t hold the key")]
        case .quieterSound: [mac("Only on the Mac’s own speakers, and not during calls")]
        case .pauseMusic: [mac("Music in a browser keeps playing.")]
        case .callOffer: [mac("Nothing is recorded until you press Record.")]
        case .knownVoices: [mac("Name a person in a recording, and Ramble can remember their voice."), mac("Kept only on this Mac")]
        case .cover: [mac("For when others can see your screen")]
        case .spotlight: [mac("Only on this Mac")]
        case .devices: [mac("Share your dictionary and word count between your devices, without the internet.")]
        case .aiApps: ["Claude, Codex, Antigravity"]
        case .speechModel: [mac("25 languages")]
        case .updates: [mac("You choose when to install.")]
        case .tryEarly: [mac("You get new features first. Some may not work well yet.")]
        case .problemLog: [mac("Only on this Mac, and never your words")]
        case .report: [mac("The report has none of your words. Nobody gets it until you send it.")]
        default: []
        }
    }

    private func loadMacGlossary(language: AppLanguage) -> [String: String] {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let file = root
            .appendingPathComponent("apps/macos/OpenRamble/Resources/\(language.rawValue).lproj/Glossary.strings")
        guard let data = try? Data(contentsOf: file),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String]
        else { return [:] }
        return dict
    }
}
