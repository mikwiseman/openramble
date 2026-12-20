import AppKit
import CoreText
import SwiftUI
import XCTest

/// Onest has no Greek and no Hebrew letters. The Mac's Onest roles send them
/// to the system font at the role's own weight, not to Core Text's guess
/// (Helvetica Regular for Greek, Lucida Grande for Hebrew).
final class OnestCascadeTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        // The test bundle carries no fonts: register the one the app ships.
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        CTFontManagerRegisterFontsForURL(root.appending(path: "design/fonts/Onest.ttf") as CFURL, .process, nil)
    }

    /// If Onest ever gains these letters, the cascade has nothing left to do.
    func testOnestHasLatinAndCyrillicButNoGreekOrHebrew() {
        let onest = CTFontCreateWithName("Onest-Regular" as CFString, 15, nil)
        XCTAssertEqual(CTFontCopyFamilyName(onest) as String, "Onest", "the font is registered")
        XCTAssertTrue(draws(onest, "a"))
        XCTAssertTrue(draws(onest, "ж"))
        XCTAssertFalse(draws(onest, "α"))
        XCTAssertFalse(draws(onest, "א"))
    }

    func testGreekAndHebrewComeFromTheSystemFontAtOnestsWeight() {
        for face in ["Onest-Regular", "Onest-Medium", "Onest-SemiBold", "Onest-Bold"] {
            let font = OnestCascade.ctFont(face, size: 15)
            XCTAssertEqual(CTFontCopyPostScriptName(font) as String, face)
            XCTAssertEqual(fallback(font, "a"), face, "Onest still draws what it has")
            XCTAssertEqual(fallback(font, "Ж"), face)

            let weight = OnestCascade.weight(of: face)
            let system = NSFont.systemFont(ofSize: 15, weight: NSFont.Weight(rawValue: weight)) as CTFont
            for letter in ["α", "Ω", "א", "ש"] {
                let used = fallbackFont(font, letter)
                let name = CTFontCopyPostScriptName(used) as String
                XCTAssertTrue(name.hasPrefix(".SF"), "\(face) \(letter): \(name)")
                XCTAssertEqual(name, fallback(system, letter), "\(face) \(letter): the system font's own face for it")
                XCTAssertEqual(self.weight(used), self.weight(fallbackFont(system, letter)), accuracy: 0.01,
                               "\(face) \(letter): at the system font's weight")
                XCTAssertEqual(CTFontGetSize(used), 15, "\(face) \(letter): at Onest's size")
            }
        }
    }

    /// The weights follow the named instances: a Medium label stays Medium in Greek.
    func testEachNamedInstanceAsksForItsOwnWeight() {
        XCTAssertEqual(OnestCascade.weight(of: "Onest-Regular"), NSFont.Weight.regular.rawValue)
        XCTAssertEqual(OnestCascade.weight(of: "Onest-Medium"), NSFont.Weight.medium.rawValue)
        XCTAssertEqual(OnestCascade.weight(of: "Onest-SemiBold"), NSFont.Weight.semibold.rawValue)
        XCTAssertEqual(OnestCascade.weight(of: "Onest-Bold"), NSFont.Weight.bold.rawValue)
        let regular = weight(fallbackFont(OnestCascade.ctFont("Onest-Regular", size: 15), "α"))
        let bold = weight(fallbackFont(OnestCascade.ctFont("Onest-Bold", size: 15), "α"))
        XCTAssertGreaterThan(bold, regular + 0.2, "Greek in a Bold label is bold")
    }

    /// A view that sets a role heavier gets the named instance for that
    /// weight, so the cascade behind it is at that weight too.
    func testAHeavierRoleNamesTheInstanceForItsWeight() {
        XCTAssertEqual(OnestCascade.face(weight: .regular), "Onest-Regular")
        XCTAssertEqual(OnestCascade.face(weight: .medium), "Onest-Medium")
        XCTAssertEqual(OnestCascade.face(weight: .semibold), "Onest-SemiBold")
        XCTAssertEqual(OnestCascade.face(weight: .bold), "Onest-Bold")
        XCTAssertEqual(OnestCascade.face(weight: .light), "Onest-Regular", "Onest's lightest face here")
    }

    /// Every face the Mac's roles name, Bold Text included, is one the cascade knows.
    func testTheRolesNameFacesTheCascadeWeighs() {
        let faces = [
            Bauspiel.Typography.labelFace, Bauspiel.Typography.labelFaceBoldText,
            Bauspiel.Typography.textFace, Bauspiel.Typography.textFaceBoldText,
        ]
        XCTAssertEqual(faces.map(OnestCascade.weight(of:)), [
            NSFont.Weight.medium.rawValue, NSFont.Weight.bold.rawValue,
            NSFont.Weight.regular.rawValue, NSFont.Weight.medium.rawValue,
        ])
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
