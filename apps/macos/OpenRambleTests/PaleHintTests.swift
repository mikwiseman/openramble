import AppKit
import SwiftUI
import XCTest

/// The words in an empty field are a hint. On macOS 26 they looked like something typed.
@MainActor
final class PaleHintTests: XCTestCase {
    func testAHintIsPalerThanWhatSomebodyTyped() throws {
        for isDark in [false, true] {
            let hint = try strength(of: "", isDark: isDark), typed = try strength(of: "You say", isDark: isDark)
            XCTAssertGreaterThan(hint, 0.35, "it can be read")
            XCTAssertLessThan(hint, typed * 0.79, "\(isDark ? "dark" : "light"): \(hint) beside \(typed)")
        }
    }

    func testNothingIsMadePalerThanItHasToBe() {
        XCTAssertEqual(PaleHint.opacity(isEmpty: false, takesItsColour: false, contrast: .standard), 1)
        XCTAssertEqual(PaleHint.opacity(isEmpty: true, takesItsColour: true, contrast: .standard), 1)
        XCTAssertEqual(PaleHint.opacity(isEmpty: true, takesItsColour: false, contrast: .increased), 1)
        XCTAssertLessThan(PaleHint.opacity(isEmpty: true, takesItsColour: false, contrast: .standard), 0.8)
    }

    func testMacOS14And15KeepFullHintOpacityAndDarkPaperShadow() {
        if #available(macOS 27.0, *) {
            XCTAssertTrue(PaleHint.takesItsColour)
        } else if #available(macOS 26.0, *) {
            XCTAssertFalse(PaleHint.takesItsColour)
        } else {
            XCTAssertTrue(PaleHint.takesItsColour, "macOS 14 and 15 already honour the prompt colour")
        }
        let darkPaper = Floating.paperShadow(scheme: .dark, isOnGlass: false)
        XCTAssertGreaterThan(darkPaper.near, 0)
        XCTAssertGreaterThan(darkPaper.wide, 0)
        let darkOnGlass = Floating.paperShadow(scheme: .dark, isOnGlass: true)
        XCTAssertEqual(darkOnGlass.near, 0)
        XCTAssertEqual(darkOnGlass.wide, 0)
        let lightPaper = Floating.paperShadow(scheme: .light, isOnGlass: false)
        XCTAssertEqual(lightPaper.near, 0.05)
        XCTAssertEqual(lightPaper.wide, 0.06)
    }

    /// How far the strongest dot of the words is from the ground they stand on.
    private func strength(of text: String, isDark: Bool) throws -> Double {
        let size = NSSize(width: 240, height: WindowSize.field)
        // The page shines through the field, so it needs one under it.
        let field = WellField(title: "You say", text: .constant(text)).frame(width: size.width)
        let host = NSHostingView(rootView: field.background(isDark ? Color.black : .white))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let picture = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: picture)
        func light(_ x: Int, _ y: Int) -> Double {
            Double(picture.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)?.brightnessComponent ?? 0)
        }
        let scale = picture.pixelsWide / Int(size.width), row = picture.pixelsHigh / 2
        let ground = light(picture.pixelsWide - 30 * scale, row)
        var strongest = 0.0
        for x in 14 * scale..<120 * scale {
            for y in 8 * scale..<picture.pixelsHigh - 8 * scale { strongest = max(strongest, abs(light(x, y) - ground)) }
        }
        return strongest
    }
}
