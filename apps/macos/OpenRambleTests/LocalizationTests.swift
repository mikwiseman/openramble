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
        XCTAssertEqual(RecordingsPlaceholder.emptyLibrary.title, "Nothing said yet")
        L10n.shared.language = .russian
        XCTAssertEqual(try paths.recordings(), directory)
        XCTAssertEqual(directory.lastPathComponent, "Recordings")
        XCTAssertEqual(RecordingsPlaceholder.emptyLibrary.title, "Здесь пока пусто")
        L10n.shared.language = .english
        XCTAssertEqual(RecordingsPlaceholder.emptyLibrary.title, "Nothing said yet")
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
                XCTAssertTrue(text.contains("OpenRamble"), "\(language): \(question)")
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
            let question = MicrophoneQuestion.own(appName: "OpenRamble", language: language)
            XCTAssertTrue(question.question.contains("OpenRamble"))
            XCTAssertNotEqual(question.question, MicrophoneQuestion.own(appName: "OpenRamble", language: .english).question)
            XCTAssertNotEqual(question.allow, "Allow")
            XCTAssertNotEqual(question.deny, "Don’t Allow")
            let progress = L10n.mac("Learning your voice · %@ / %@ s", "7", "12", language: language)
            XCTAssertTrue(progress.contains("7") && progress.contains("12"))
            XCTAssertFalse(progress.contains("Learning your voice"))
            let instruction = L10n.mac("Click in a text field. Hold %@, speak, then let go.", "KEY", language: language)
            XCTAssertTrue(instruction.contains("KEY"))
            XCTAssertFalse(instruction.contains("Click in a text field"))
        }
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
        XCTAssertEqual(ModelStatus.Action.install.title(downloadMegabytes: 500), "Скачать модель · 500 МБ")
        XCTAssertEqual(ModelStatus.Action.repair.title(downloadMegabytes: 103), "Скачать модель заново · 103 МБ")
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
