import DictationCore
import Foundation
import XCTest

/// Every language of the interface has every string of every target, with the
/// same placeholders as the English: the app, its keyboard, share and widget
/// extensions, their Info.plist words and the Shortcuts phrases.
///
/// It reads the string catalogs, which hold every key, and then the built
/// bundles, the tables iOS itself reads, so a translation the build left out
/// fails here as well.
final class LocalizationTests: XCTestCase {
    /// Languages whose translations have not arrived yet. Their strings show in
    /// English meanwhile, and Hebrew is still laid out from the right. Phase B
    /// of the translation empties this list; nothing else may excuse a language.
    static let awaitingTranslation: Set<String> = [
        "bg", "hr", "cs", "da", "nl", "et", "fi", "fr", "de", "el", "he", "hu",
        "it", "lv", "lt", "mt", "pl", "pt", "ro", "sk", "sl", "es", "sv", "uk",
    ]

    /// Each target's folder in `apps/ios`, and the bundle it builds.
    private static let targets = [
        ("OpenRamble", "OpenRamble.app"),
        ("Keyboard", "OpenRambleKeyboard.appex"),
        ("Share", "OpenRambleShare.appex"),
        ("Widgets", "OpenRambleWidgets.appex"),
    ]

    private static var translatedLanguages: [String] {
        AppLanguage.allCases.map(\.rawValue).filter { $0 != "en" && !awaitingTranslation.contains($0) }
    }

    func testEveryLanguageHasEveryStringWithTheSamePlaceholders() throws {
        var problems: [String] = []
        var count = 0
        for catalog in try Self.catalogs() {
            for (key, entry) in catalog.strings.sorted(by: { $0.key < $1.key }) where entry.translatable {
                count += 1
                let english = entry.texts(in: "en") ?? [key]
                let expected = Self.placeholders(in: english.first ?? key)
                for language in Self.translatedLanguages {
                    let name = "\(language) \(catalog.name)"
                    guard let texts = entry.texts(in: language) else {
                        problems.append("\(name): missing \"\(key)\"")
                        continue
                    }
                    if entry.isStringSet, texts.count != english.count {
                        problems.append("\(name): \"\(key)\" has \(texts.count) phrases, English \(english.count)")
                    }
                    for text in texts {
                        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            problems.append("\(name): \"\(key)\" is empty")
                        } else if Self.placeholders(in: text) != expected {
                            problems.append("\(name): \"\(key)\" has \(Self.placeholders(in: text)), English \(expected)")
                        }
                    }
                }
            }
        }
        XCTAssertGreaterThan(count, 300, "the catalogs were found and read")
        XCTAssert(problems.isEmpty, "\(problems.count) problems:\n" + problems.prefix(60).joined(separator: "\n"))
    }

    /// What iOS reads: each translated language's tables in each bundle carry
    /// every key of that target's catalogs. The Shortcuts phrases are compiled
    /// into the App Intents metadata instead, so the catalog test covers them.
    func testTheBuiltBundlesCarryEveryTranslation() throws {
        let app = Bundle.main
        XCTAssertEqual(app.bundleURL.pathExtension, "app", "the tests run inside the app")
        var problems: [String] = []
        for (folder, bundleName) in Self.targets {
            let url = try bundleName.hasSuffix(".app")
                ? app.bundleURL : XCTUnwrap(app.builtInPlugInsURL).appending(path: bundleName)
            for catalog in try Self.catalogs() where catalog.folder == folder && catalog.table != "AppShortcuts" {
                for language in Self.translatedLanguages {
                    guard let lproj = Bundle(url: url.appending(path: "\(language).lproj")) else {
                        problems.append("\(bundleName): no \(language).lproj")
                        continue
                    }
                    for (key, entry) in catalog.strings where entry.translatable {
                        let found = lproj.localizedString(forKey: key, value: "\u{1}", table: catalog.table)
                        if found == "\u{1}" {
                            problems.append("\(bundleName) \(language) \(catalog.table): missing \"\(key)\"")
                        }
                    }
                }
            }
        }
        XCTAssert(problems.isEmpty, "\(problems.count) problems:\n" + problems.prefix(60).joined(separator: "\n"))
    }

    /// A quoted phrase takes its language's quotation marks: «так» in Russian.
    func testQuotationMarksAreTranslated() throws {
        let russian = try XCTUnwrap(Bundle(url: Bundle.main.bundleURL.appending(path: "ru.lproj")))
        XCTAssertEqual(russian.localizedString(forKey: "“%@”", value: "\u{1}", table: nil), "«%@»")
    }

    func testOnlyTheTwentySixLanguagesAreAwaited() {
        let languages = Set(AppLanguage.allCases.map(\.rawValue))
        XCTAssertEqual(languages.count, 26)
        XCTAssert(Self.awaitingTranslation.isSubset(of: languages))
        XCTAssertFalse(Self.awaitingTranslation.contains("en"))
        XCTAssertFalse(Self.awaitingTranslation.contains("ru"), "Russian is written with the strings themselves")
    }

    func testTheAppOffersEveryLanguageToIOS() {
        let offered = Set(Bundle.main.object(forInfoDictionaryKey: "CFBundleLocalizations") as? [String] ?? [])
        XCTAssertEqual(offered, Set(AppLanguage.allCases.map(\.rawValue)))
    }

    // MARK: - Reading the catalogs

    private struct Catalog {
        var folder: String
        var table: String
        var strings: [String: Entry]
        var name: String { "\(folder)/\(table)" }
    }

    private struct Entry {
        var raw: [String: Any]

        /// Strings no one translates, like a line of nothing but arguments.
        var translatable: Bool {
            raw["shouldTranslate"] as? Bool != false && raw["extractionState"] as? String != "stale"
        }

        var isStringSet: Bool {
            ((raw["localizations"] as? [String: Any])?["en"] as? [String: Any])?["stringSet"] != nil
        }

        /// Every text a language gives this key: one, each plural form, or each
        /// Siri phrase. Nil when the language has none.
        func texts(in language: String) -> [String]? {
            guard let localization = (raw["localizations"] as? [String: Any])?[language] as? [String: Any] else {
                return nil
            }
            var texts: [String] = []
            collect(localization, into: &texts)
            return texts.isEmpty ? nil : texts
        }

        private func collect(_ node: [String: Any], into texts: inout [String]) {
            if let unit = node["stringUnit"] as? [String: Any], let value = unit["value"] as? String {
                texts.append(value)
            }
            if let set = node["stringSet"] as? [String: Any], let values = set["values"] as? [String] {
                texts += values
            }
            for case let kinds as [String: Any] in (node["variations"] as? [String: Any] ?? [:]).values {
                for case let variant as [String: Any] in kinds.values {
                    collect(variant, into: &texts)
                }
            }
        }
    }

    /// The catalogs beside this file's folder, in the source tree.
    private static func catalogs() throws -> [Catalog] {
        let ios = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        var catalogs: [Catalog] = []
        for (folder, _) in targets {
            let files = try FileManager.default.contentsOfDirectory(
                at: ios.appending(path: folder), includingPropertiesForKeys: nil)
            for file in files where file.pathExtension == "xcstrings" {
                let json = try XCTUnwrap(
                    JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
                let strings = (json["strings"] as? [String: [String: Any]] ?? [:]).mapValues(Entry.init(raw:))
                catalogs.append(Catalog(
                    folder: folder, table: file.deletingPathExtension().lastPathComponent, strings: strings))
            }
        }
        XCTAssertEqual(catalogs.count, 7, "Localizable, InfoPlist and AppShortcuts of the app, two of the keyboard, one each of share and widgets")
        return catalogs
    }

    /// `%@`, `%lld`, `%1$@`, `%.1f` and `${applicationName}`, by type in
    /// argument order; `%%` is a percent sign, not an argument.
    static func placeholders(in text: String) -> [String] {
        let pattern = #"%(?:(\d+)\$)?[-+ 0#]*\d*(?:\.\d+)?(hh|h|ll|l|q|z|t|j|L)?([@dDuUxXoOfFeEgGcCsSpaA%])|\$\{[A-Za-z]+\}"#
        let regex = try! NSRegularExpression(pattern: pattern)
        let whole = text as NSString
        var positional: [(Int, String)] = []
        var next = 1
        for match in regex.matches(in: text, range: NSRange(location: 0, length: whole.length)) {
            let token = whole.substring(with: match.range)
            if token.hasPrefix("${") {
                positional.append((1000 + positional.count, token))
                continue
            }
            let conversion = whole.substring(with: match.range(at: 3))
            if conversion == "%" { continue }
            let length = match.range(at: 2).location == NSNotFound ? "" : whole.substring(with: match.range(at: 2))
            let index: Int
            if match.range(at: 1).location != NSNotFound {
                index = Int(whole.substring(with: match.range(at: 1))) ?? next
            } else {
                index = next
                next += 1
            }
            positional.append((index, length + conversion))
        }
        return positional.sorted { $0.0 < $1.0 }.map(\.1)
    }

    func testPlaceholdersAreReadByTypeAndPosition() {
        XCTAssertEqual(Self.placeholders(in: "%@ of %@"), ["@", "@"])
        XCTAssertEqual(Self.placeholders(in: "%2$lld words in %1$@"), ["@", "lld"])
        XCTAssertEqual(Self.placeholders(in: "45%% done, %lld left"), ["lld"])
        XCTAssertEqual(Self.placeholders(in: "Dictate with ${applicationName}"), ["${applicationName}"])
        XCTAssertEqual(Self.placeholders(in: "no arguments"), [])
    }
}
