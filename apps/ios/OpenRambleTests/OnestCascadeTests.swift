import CoreText
import SwiftUI
import UIKit
import XCTest
@testable import OpenRamble

/// Onest has no Greek and no Hebrew letters. Every Onest role sends them to
/// the system font at the role's weight, not to Core Text's guess (Helvetica
/// Regular for Greek, Arial Hebrew for Hebrew), and still scales with
/// Dynamic Type exactly as `Font.custom(_:size:relativeTo:)` did.
final class OnestCascadeTests: XCTestCase {
    private let roles: [(String, Bauspiel.Typography.Role)] = [
        ("display", Bauspiel.Typography.display), ("title", Bauspiel.Typography.title),
        ("heading", Bauspiel.Typography.heading), ("label", Bauspiel.Typography.label),
        ("labelCompact", Bauspiel.Typography.labelCompact), ("smallLabel", Bauspiel.Typography.smallLabel),
        ("timer", Bauspiel.Typography.timer), ("wordsLarge", Bauspiel.Typography.wordsLarge),
        ("words", Bauspiel.Typography.words), ("wordsSmall", Bauspiel.Typography.wordsSmall),
    ]

    /// If Onest ever gains these letters, the cascade has nothing left to do.
    func testTheAppsOnestHasNoGreekOrHebrew() {
        let onest = CTFontCreateWithName("Onest-Regular" as CFString, 17, nil)
        XCTAssertEqual(CTFontCopyFamilyName(onest) as String, "Onest", "the app registers its font")
        XCTAssertTrue(draws(onest, "a"))
        XCTAssertTrue(draws(onest, "ж"))
        XCTAssertFalse(draws(onest, "α"))
        XCTAssertFalse(draws(onest, "א"))
    }

    func testGreekAndHebrewComeFromTheSystemFontAtTheRolesWeight() {
        for (name, role) in roles {
            for boldText in [false, true] {
                let face = role.onestFace(boldText: boldText)
                let font = OnestCascade.ctFont(face, size: role.size)
                XCTAssertEqual(CTFontCopyPostScriptName(font) as String, face, name)
                XCTAssertEqual(fallback(font, "a"), face, "\(name): Onest still draws what it has")
                let system = UIFont.systemFont(ofSize: role.size, weight: UIFont.Weight(rawValue: OnestCascade.weight(of: face))) as CTFont
                for letter in ["α", "Ω", "א", "ש"] {
                    let used = fallbackFont(font, letter)
                    let usedName = CTFontCopyPostScriptName(used) as String
                    XCTAssertTrue(usedName.hasPrefix(".SF"), "\(name) \(letter): \(usedName)")
                    XCTAssertEqual(usedName, fallback(system, letter), "\(name) \(letter)")
                    XCTAssertEqual(weight(used), weight(fallbackFont(system, letter)), accuracy: 0.01, "\(name) \(letter)")
                }
            }
        }
    }

    func testRolesKeepTheirFacesAndBoldText() {
        XCTAssertEqual(Bauspiel.Typography.label.onestFace(boldText: false), "Onest-Medium")
        XCTAssertEqual(Bauspiel.Typography.words.onestFace(boldText: false), "Onest-Regular")
        XCTAssertEqual(Bauspiel.Typography.label.onestFace(boldText: true), "Onest-SemiBold")
        XCTAssertEqual(Bauspiel.Typography.words.onestFace(boldText: true), "Onest-SemiBold")
    }

    /// The cascade font is built at a size of its own, so the size must be
    /// the one SwiftUI gives a custom face at every Dynamic Type size.
    @MainActor
    func testEveryRoleScalesWithDynamicTypeAsTheCustomFaceDid() {
        for size in DynamicTypeSize.allCases {
            var environment = EnvironmentValues()
            environment.dynamicTypeSize = size
            let context = environment.fontResolutionContext
            for (name, role) in roles {
                let face = role.onestFace(boldText: false)
                let custom = Font.custom(face, size: role.size, relativeTo: role.textStyle).resolve(in: context)
                let ours = role.onestFont(boldText: false, dynamicTypeSize: size).resolve(in: context)
                XCTAssertEqual(ours.pointSize, custom.pointSize, "\(name) at \(size)")
                XCTAssertEqual(CTFontCopyPostScriptName(ours.ctFont) as String, face, "\(name) at \(size)")
                XCTAssertTrue(fallback(ours.ctFont, "α").hasPrefix(".SF"), "\(name) at \(size): SwiftUI keeps the cascade")
                XCTAssertTrue(fallback(ours.ctFont, "א").hasPrefix(".SF"), "\(name) at \(size): SwiftUI keeps the cascade")
            }
        }
    }

    private func draws(_ font: CTFont, _ letter: String) -> Bool {
        let units = Array(letter.utf16)
        var glyphs = [CGGlyph](repeating: 0, count: units.count)
        return CTFontGetGlyphsForCharacters(font, units, &glyphs, units.count)
    }

    private func fallbackFont(_ font: CTFont, _ letter: String) -> CTFont {
        CTFontCreateForString(font, letter as CFString, CFRange(location: 0, length: letter.utf16.count))
    }

    private func fallback(_ font: CTFont, _ letter: String) -> String {
        CTFontCopyPostScriptName(fallbackFont(font, letter)) as String
    }

    private func weight(_ font: CTFont) -> CGFloat {
        let traits = CTFontCopyTraits(font) as NSDictionary
        return (traits[kCTFontWeightTrait] as? NSNumber).map { CGFloat($0.doubleValue) } ?? 0
    }
}
