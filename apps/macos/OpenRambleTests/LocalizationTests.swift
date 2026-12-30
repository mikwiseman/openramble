import Foundation
import Observation
import XCTest

final class LocalizationTests: XCTestCase {
    /// Nothing chosen yet: the app speaks the first language in the Mac's own
    /// list that it has. The welcome screen offers the choice without asking
    /// it, because most people have already answered in System Settings.
    func testAFreshInstallFollowsTheMacsLanguages() {
        XCTAssertEqual(AppLanguage.preferred(by: ["ru-RU", "en-US"]), .russian)
        XCTAssertEqual(AppLanguage.preferred(by: ["uk-UA", "ru-RU"]), .ukrainian)
        XCTAssertEqual(AppLanguage.preferred(by: ["ja-JP", "el-GR"]), .greek, "the first one the app has")
        XCTAssertEqual(AppLanguage.preferred(by: ["en-GB", "ru-RU"]), .english)
        XCTAssertEqual(AppLanguage.preferred(by: ["pt-BR"]), .portuguese)
        XCTAssertEqual(AppLanguage.preferred(by: ["he-IL"]), .hebrew)
        XCTAssertEqual(AppLanguage.preferred(by: ["ja-JP"]), .english, "nothing supported: English")
        XCTAssertEqual(AppLanguage.preferred(by: []), .english)
    }

    /// Without the app's launch-time registration — in tests — the fallback
    /// stays English, so no suite depends on the language of the Mac running it.
    func testTheLibraryAloneStaysEnglish() {
        withDefaults { defaults, suite in
            defaults.set(["ru"], forKey: "AppleLanguages")
            XCTAssertEqual(L10n(suiteName: suite).language, .english)
            defaults.set("unsupported", forKey: L10n.preferenceKey)
            XCTAssertEqual(L10n(suiteName: suite).language, .english)
        }
    }

    func testLanguageChoicePersistsAndCanSwitchBack() {
        withDefaults { defaults, suite in
            let preference = L10n(suiteName: suite)
            preference.language = .russian
            XCTAssertEqual(L10n(suiteName: suite).language, .russian)
            XCTAssertEqual(defaults.stringArray(forKey: "AppleLanguages"), ["ru"])
            preference.language = .english
            XCTAssertEqual(L10n(suiteName: suite).language, .english)
        }
    }

    func testChangingTheLanguageInvalidatesObservedText() {
        withDefaults { _, suite in
            let preference = L10n(suiteName: suite)
            let changed = expectation(description: "Views observe the selected language")
            withObservationTracking {
                _ = preference.language
            } onChange: {
                changed.fulfill()
            }
            preference.language = .russian
            wait(for: [changed], timeout: 1)
        }
    }

    func testInterpolationKeepsUserTextVerbatim() {
        XCTAssertEqual(L10n.tr("Key %@", "42", language: .russian), "Клавиша 42")
        XCTAssertEqual(L10n.tr("Couldn't start recording: %@", "100% / Пример", language: .russian),
                       "Не удалось начать запись: 100% / Пример")
        XCTAssertEqual(L10n.tr("Settings", language: .english), "Settings")
    }

    func testSwitchingLanguagesKeepsRecordingPathsAndRefreshesPlaceholders() throws {
        let original = L10n.shared.language
        defer { L10n.shared.language = original }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppPaths(root: root)
        L10n.shared.language = .english
        let directory = try paths.recordings()
        XCTAssertEqual(RecordingsPlaceholder.listening.title, "Listening")
        L10n.shared.language = .russian
        XCTAssertEqual(try paths.recordings(), directory)
        XCTAssertEqual(directory.lastPathComponent, "Recordings")
        XCTAssertEqual(RecordingsPlaceholder.listening.title, "Слушаю")
        L10n.shared.language = .english
        XCTAssertEqual(RecordingsPlaceholder.listening.title, "Listening")
    }

    func testRussianResourcesShipInTheApplication() throws {
        XCTAssertEqual(L10n.tr("Settings", language: .russian), "Настройки")
        XCTAssertEqual(L10n.tr("Recordings", language: .russian), "Записи")
        XCTAssertEqual(L10n.tr("Microphone", language: .russian), "Микрофон")
    }

    /// Each language brings three things into the app: the shared catalog,
    /// the Mac's own words, and the sentences macOS prints inside its
    /// permission questions. A language missing the last would ask for the
    /// microphone in English in the middle of a screen written in Greek.
    func testEveryLanguageShipsInTheApplication() throws {
        let questions = [
            "NSMicrophoneUsageDescription", "NSAudioCaptureUsageDescription",
            "NSCameraUsageDescription", "NSScreenCaptureUsageDescription",
        ]
        let english = try strings("InfoPlist", in: .english)
        for language in AppLanguage.allCases {
            let own = try strings("InfoPlist", in: language)
            for question in questions {
                let text = try XCTUnwrap(own[question], "\(language): \(question)")
                XCTAssertTrue(text.contains("Ramble"), "\(language): \(question)")
                if language != .english {
                    XCTAssertNotEqual(text, english[question], "\(language): \(question) is still English")
                }
            }
            guard language != .english else { continue }
            XCTAssertNotEqual(L10n.tr("Settings", language: language), "Settings", "\(language)")
            let glossary = try strings("Glossary", in: language)
            XCTAssertEqual(
                Set(glossary.keys), Set(try strings("Glossary", in: .russian).keys),
                "\(language): the Mac's own words"
            )
        }
    }

    /// macOS asks for the camera with this sentence, for lips as well as for a film of the
    /// screen. It has to name the switch that was just turned on, as the switch is called.
    func testTheQuestionForTheCameraNamesTheLips() throws {
        for language in AppLanguage.allCases {
            let question = try XCTUnwrap(strings("InfoPlist", in: language)["NSCameraUsageDescription"], "\(language)")
            XCTAssertTrue(question.contains(L10n.tr("Read my lips", language: language)), "\(language): \(question)")
        }
        var app = URL(fileURLWithPath: #filePath)
        for _ in 0..<2 { app.deleteLastPathComponent() }
        let data = try Data(contentsOf: app.appending(path: "OpenRamble/Info.plist"))
        let info = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(
            info["NSCameraUsageDescription"] as? String, try strings("InfoPlist", in: .english)["NSCameraUsageDescription"]
        )
    }

    /// Turning off History can erase recovered audio. With History off,
    /// unfinished dictations can still reappear in that same folder.
    @MainActor
    func testNeverAndDeleteAllNameRecoveredRecordingsInEveryLanguage() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        let page = root.appending(path: "apps/macos/OpenRamble/UI/Window/SettingsPrivacy.swift")
        let source = try String(contentsOf: page, encoding: .utf8)
        let keys = try Self.requestedStrings(in: source).compactMap { $0.key }
        XCTAssertFalse(keys.contains { $0.contains("New ones are not kept") })
        let notices = keys.filter { $0.contains("Recovered Recordings") }
        let hint = try XCTUnwrap(notices.first { $0.contains("until you quit") })
        let warning = try XCTUnwrap(notices.first { $0.contains("pinned") })
        // Ignore punctuation and the direction marks around Hebrew text.
        for language in AppLanguage.allCases {
            let folder = L10n.tr("Recovered Recordings (%@)…", "1", language: language)
                .prefix { $0 != "(" }.filter(\.isLetter)
            XCTAssertFalse(folder.isEmpty)
            for key in [hint, warning] {
                let words = L10n.mac(key, language: language)
                if language != .english { XCTAssertNotEqual(words, key, "\(language)") }
                XCTAssertTrue(String(words.filter(\.isLetter)).contains(String(folder)), "\(language): \(words)")
                if key == hint { XCTAssertTrue(words.contains("7"), "\(language): \(words)") }
            }
        }
    }

    func testMacCopyHasNoMissingArgumentsOrEnglishFallbacks() throws {
        for language in AppLanguage.allCases where language != .english {
            for (key, translation) in try strings("Glossary", in: language) {
                XCTAssertFalse(translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(language): \(key)")
                XCTAssertEqual(
                    key.components(separatedBy: "%@").count,
                    translation.components(separatedBy: "%@").count,
                    "\(language): \(key)"
                )
            }
            let progress = L10n.mac("Learning your voice: %@ of %@ seconds.", "7", "12", language: language)
            XCTAssertTrue(progress.contains("7") && progress.contains("12"))
            XCTAssertFalse(progress.contains("Learning your voice"))
            let instruction = L10n.mac("Ready. Hold %@ and speak.", "KEY", language: language)
            XCTAssertTrue(instruction.contains("KEY"))
            XCTAssertFalse(instruction.contains("and speak"))
        }
    }

    /// A string nobody translated is shown in English in every language, and
    /// nothing says so: `L10n.tr` answers with the key. This reads the source
    /// for every string the app asks for and looks each one up.
    @MainActor
    func testEveryStringTheAppAsksForIsInEveryLanguage() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }

        let (shared, macOnly) = try askedStrings(under: root)

        for language in AppLanguage.allCases {
            let catalog = try sharedKeys(in: language, under: root)
            // The Mac's own words are written in English in the source.
            let glossary = try strings("Glossary", in: language)
            let missing = shared.filter { !catalog.contains($0) }
                + macOnly.filter { !catalog.contains($0) && glossary[$0] == nil && language != .english }
            XCTAssertEqual(missing.sorted(), [], "\(language) has no words for these")
        }
    }

    /// The other way round: a string nobody asks for any more would still be
    /// translated and shipped in every language, and shown to no one. When this
    /// fails, take the string out of all the tables, or show it.
    @MainActor
    func testNoTableKeepsAStringNobodyAsksFor() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }

        let (shared, macOnly) = try askedStrings(under: root)

        for language in AppLanguage.allCases {
            // `L10n.mac` looks in the glossary and then in the shared table;
            // `L10n.tr` never looks in the glossary.
            let unasked = try sharedKeys(in: language, under: root).subtracting(shared).subtracting(macOnly)
            XCTAssertEqual(unasked.sorted(), [], "\(language): nobody asks for these")
            let unaskedOnTheMac = Set(try strings("Glossary", in: language).keys).subtracting(macOnly)
            XCTAssertEqual(unaskedOnTheMac.sorted(), [], "\(language): nobody asks for these on the Mac")
        }
    }

    /// Two lines with one key are one string: the app reads either of them and
    /// says nothing about the other. A merge of two branches leaves such a pair.
    /// The switch is called "Only me". Its old name is only for those who look for it.
    func testNothingOnTheScreenUsesTheOldNameOfOnlyMe() throws {
        for language in AppLanguage.allCases where language != .english {
            for (key, text) in try strings("Glossary", in: language) {
                XCTAssertFalse((key + text).contains("Voice Lock"), "\(language): \(text)")
            }
        }
    }

    func testNoTableNamesAStringTwice() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        let entry = try NSRegularExpression(pattern: #"^"((?:[^"\\]|\\.)*)"\s*="#, options: .anchorsMatchLines)
        for table in [
            "Packages/DictationCore/Sources/DictationCore/Resources/%@.lproj/Localizable.strings",
            "apps/macos/OpenRamble/Resources/%@.lproj/Glossary.strings",
        ] {
            for language in AppLanguage.allCases {
                let file = root.appending(path: String(format: table, language.rawValue))
                let text = try String(contentsOf: file, encoding: .utf8)
                let keys = entry.matches(in: text, range: NSRange(text.startIndex..., in: text))
                    .compactMap { Range($0.range(at: 1), in: text).map { String(text[$0]) } }
                XCTAssertFalse(keys.isEmpty, "\(language): \(file.lastPathComponent) was not read")
                let twice = Dictionary(grouping: keys, by: { $0 }).filter { $0.value.count > 1 }.keys
                XCTAssertEqual(twice.sorted(), [], "\(language): \(file.lastPathComponent)")
            }
        }
    }

    /// Directions beside the arrow in What's New have to name the button on the window.
    func testWhatsNewUsesTheRecordButtonLabel() throws {
        let window = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "OpenRamble/UI/Window")
        let label = L10n.tr("Record", language: .english)
        var directions = Set<String>()
        for file in ["WhatsNew.swift", "WhatsNewSheet.swift"] {
            let code = try String(contentsOf: window.appending(path: file), encoding: .utf8)
            for request in try Self.requestedStrings(in: code) where request.isMacOnly {
                if let key = request.key, key.components(separatedBy: CharacterSet.letters.inverted).contains(label) {
                    directions.insert(key)
                }
            }
        }
        XCTAssertFalse(directions.isEmpty)
        for language in AppLanguage.allCases {
            let record = L10n.tr("Record", language: language)
            for key in directions {
                XCTAssertTrue(L10n.mac(key, language: language).contains(record), "\(language): \(key)")
            }
        }
    }

    /// Every key of the shared table in one language.
    private func sharedKeys(in language: AppLanguage, under root: URL) throws -> Set<String> {
        let folder = root.appending(path: "Packages/DictationCore/Sources/DictationCore/Resources/\(language.rawValue).lproj")
        // Strings with a count keep their forms in a file of their own.
        return try Set(["Localizable.strings", "Localizable.stringsdict"].flatMap { file in
            let data = try Data(contentsOf: folder.appending(path: file))
            return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]).keys
        })
    }

    /// The strings the source asks for: the shared ones, and the Mac's own.
    /// Two lists are read while the app runs, not written inside the call: the
    /// names of the keys, and the lines a person reads aloud for Voice Lock.
    @MainActor
    private func askedStrings(under root: URL) throws -> (shared: Set<String>, macOnly: Set<String>) {
        // A key that is a sign or a number, such as ⇥ or F5, is the same everywhere.
        let keyNames = KeyCombination.namedKeys.values.filter { $0.contains(where: \.isLowercase) }
        XCTAssertFalse(keyNames.isEmpty)
        var shared = Set(keyNames).union(ReadLine.readAloudLines)
        var macOnly: Set<String> = []
        // Everything that is built with these tables: the Mac app and its
        // command line, the drawings they share, the packages, the iPhone app.
        for folder in [
            "apps/macos/OpenRamble", "apps/macos/OpenRambleCLI", "apps/ios", "design",
            "Packages/DictationCore/Sources", "Packages/LocalASR/Sources",
        ] {
            for file in try swiftFiles(in: root.appendingPathComponent(folder)) {
                let source = try String(contentsOf: file, encoding: .utf8)
                for request in try Self.requestedStrings(in: source) {
                    guard let key = request.key else {
                        // This one names its strings in a list, read above.
                        XCTAssertTrue(
                            request.call.contains("L10n.tr(named)"),
                            "\(file.lastPathComponent): write the string itself inside \(request.call)"
                        )
                        continue
                    }
                    if request.isMacOnly { macOnly.insert(key) } else { shared.insert(key) }
                }
            }
        }
        XCTAssertGreaterThan(shared.count, 500, "the source was not read")
        return (shared, macOnly)
    }

    /// "Settings → General" must name a group that is there, by the name it has
    /// on the page, in every language.
    @MainActor
    func testDirectionsToSettingsNameAGroupThatIsThere() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        let asked = try askedStrings(under: root)
        // The strings name the groups in English, and so must the page here.
        let original = L10n.shared.language
        defer { L10n.shared.language = original }
        L10n.shared.language = .english
        let direction = try NSRegularExpression(pattern: #"(?<!System )Settings(?: →|,? under) (\p{Lu}[\p{L} ]*\p{L})"#)
        let groups = SettingsGroup.allCases.map(\.title)
        for key in asked.shared.union(asked.macOnly) {
            guard let match = direction.firstMatch(in: key, range: NSRange(key.startIndex..., in: key)),
                  let range = Range(match.range(at: 1), in: key) else { continue }
            let named = String(key[range])
            guard let group = groups.first(where: { named.hasPrefix($0) }) else {
                XCTFail("Settings has no group called \(named): \(key)")
                continue
            }
            for language in AppLanguage.allCases where language != .english {
                let words = asked.shared.contains(key) ? L10n.tr(key, language: language) : L10n.mac(key, language: language)
                let title = L10n.mac(group, language: language)
                XCTAssertTrue(words.contains(title), "\(language): “\(words)” does not say “\(title)”")
            }
        }
    }

    private func swiftFiles(in folder: URL) throws -> [URL] {
        // Build folders are hidden, and hold other people's sources.
        let all = try XCTUnwrap(FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles))
        return all.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
    }

    /// Every `L10n.tr("…")` and `L10n.mac("…")`. A call whose first argument is
    /// not one plain string has no key.
    private static func requestedStrings(
        in source: String
    ) throws -> [(key: String?, isMacOnly: Bool, call: String)] {
        let call = try NSRegularExpression(
            pattern: #"\bL10n\.(tr|mac)\(\s*(?:"((?:[^"\\]|\\.)*)"\s*(?=[,)]))?"#
        )
        let text = source as NSString
        return call.matches(in: source, range: NSRange(location: 0, length: text.length)).map { match in
            let start = match.range.location
            let shown = text.substring(with: NSRange(location: start, length: min(60, text.length - start)))
            let literal = match.range(at: 2)
            return (
                key: literal.location == NSNotFound ? nil : unescaped(text.substring(with: literal)),
                isMacOnly: text.substring(with: match.range(at: 1)) == "mac",
                call: shown
            )
        }
    }

    private static func unescaped(_ literal: String) -> String {
        literal
            .replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\\"", with: "\"")
            .replacingOccurrences(of: "\\\\", with: "\\")
    }

    private func strings(_ table: String, in language: AppLanguage) throws -> [String: String] {
        let folder = try XCTUnwrap(
            Bundle(for: Self.self).path(forResource: language.rawValue, ofType: "lproj"), "\(language) is not in the app"
        )
        let url = URL(fileURLWithPath: folder).appendingPathComponent("\(table).strings")
        let data = try Data(contentsOf: url)
        return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
    }

    /// A push names its size after a middle dot, never a dash.
    func testDownloadPushesNameTheirSizeAfterADot() {
        let original = L10n.shared.language
        defer { L10n.shared.language = original }
        L10n.shared.language = .russian
        XCTAssertEqual(ModelStatus.Action.install.title(downloadMegabytes: 500), "Загрузить · 500 МБ")
        XCTAssertEqual(ModelStatus.Action.repair.title(downloadMegabytes: 103), "Загрузить заново · 103 МБ")
        let hebrew = ModelStatus.hebrew(state: .notInstalled, place: .settings, downloadMegabytes: 740, hasKeyboard: true)
        XCTAssertEqual(hebrew.title(for: .install), "Загрузить · 740 МБ")
        XCTAssertEqual(hebrew.title(for: .repair), "Загрузить заново · 740 МБ")
    }

    private func withDefaults(_ body: (UserDefaults, String) -> Void) {
        let suite = "OpenRamble.LocalizationTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        body(defaults, suite)
    }
}
