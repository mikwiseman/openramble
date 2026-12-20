import CoreText
import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Onest, with the face for the letters it lacks chosen on purpose.
///
/// Onest draws Latin and Cyrillic but has no Greek and no Hebrew letter: the
/// variable font in `design/fonts` and the Android and desktop copies of it,
/// read with fontTools, hold none of either. Left to itself, Core Text fills
/// them from its list for an unknown face: Helvetica for Greek, at Regular
/// even inside a Medium label, and Lucida Grande on the Mac or Arial Hebrew
/// on the iPhone for Hebrew. A Greek or Hebrew screen then mixes three
/// families and loses its weights.
///
/// Here every letter Onest lacks goes first to the system font at Onest's
/// weight, which draws Greek itself (SF Pro), and then down the system's own
/// list for that font, which gives Hebrew SF Hebrew and every other script
/// its usual face, at the same weight. Onest still draws everything it has.
/// Windows and Linux make the same choice in `design/tokens.json`, and
/// Android leaves it to the system's own fallback (see `BauspielTheme.kt`).
enum OnestCascade {
    /// Onest's named instance `face` ("Onest-Regular", "Onest-Medium",
    /// "Onest-SemiBold" or "Onest-Bold") at `size` points.
    static func font(_ face: String, size: CGFloat) -> Font {
        cache.font("\(face) \(size)") { Font(ctFont(face, size: size)) }
    }

    /// The Core Text font behind `font(_:size:)`.
    static func ctFont(_ face: String, size: CGFloat) -> CTFont {
        let attributes: [CFString: Any] = [
            kCTFontNameAttribute: face,
            kCTFontCascadeListAttribute: cascade(weight: weight(of: face), size: size),
        ]
        return CTFontCreateWithFontDescriptor(CTFontDescriptorCreateWithAttributes(attributes as CFDictionary), size, nil)
    }

    /// The system font at `weight`, then the system's own list after it.
    /// The descriptors are used as Core Text returns them: one stripped of
    /// its size no longer finds its face.
    static func cascade(weight: CGFloat, size: CGFloat) -> [CTFontDescriptor] {
        let base = CTFontCreateUIFontForLanguage(.system, size, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        let traits = [kCTFontWeightTrait: weight] as CFDictionary
        let weighted = CTFontDescriptorCreateCopyWithAttributes(
            CTFontCopyFontDescriptor(base), [kCTFontTraitsAttribute: traits] as CFDictionary
        )
        let system = CTFontCreateWithFontDescriptor(weighted, size, nil)
        let rest = CTFontCopyDefaultCascadeListForLanguages(system, nil) as? [CTFontDescriptor] ?? []
        return [CTFontCopyFontDescriptor(system)] + rest
    }

    /// Onest's named instance nearest to `weight`, for a view that asks for
    /// more weight than its role's own. `.fontWeight` on an Onest font turns
    /// only Onest's letters heavier and leaves the cascade at the old weight.
    static func face(weight: Font.Weight) -> String {
        switch weight {
        case .medium: "Onest-Medium"
        case .semibold: "Onest-SemiBold"
        case .bold, .heavy, .black: "Onest-Bold"
        default: "Onest-Regular"
        }
    }

    /// The system weight that matches a named instance of Onest.
    static func weight(of face: String) -> CGFloat {
        #if canImport(UIKit)
        typealias Weight = UIFont.Weight
        #else
        typealias Weight = NSFont.Weight
        #endif
        let weight: Weight = switch face.split(separator: "-").last.map(String.init) ?? "" {
        case "Medium": .medium
        case "SemiBold": .semibold
        case "Bold": .bold
        default: .regular
        }
        return weight.rawValue
    }

    private static let cache = Cache()

    /// A font is built once for each face and size; views ask for it on every update.
    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var fonts: [String: Font] = [:]

        func font(_ key: String, make: () -> Font) -> Font {
            lock.lock()
            defer { lock.unlock() }
            if let font = fonts[key] { return font }
            let font = make()
            fonts[key] = font
            return font
        }
    }
}
