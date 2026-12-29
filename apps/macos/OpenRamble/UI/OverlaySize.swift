import CoreGraphics
import Foundation

/// How large the listening window is while somebody speaks.
///
/// Only a dictation that goes as it should is made smaller. A notice, words
/// that wait and how they ended have something to say, so they look the same
/// in every size: the window grows for them and is small again afterwards.
public enum DictationOverlaySize: String, CaseIterable, Identifiable, Sendable {
    /// The reeds, what happens, and the time.
    case normal
    /// The reeds, and with the hands free the key that goes on or finishes.
    case small
    /// The reeds alone, not much larger than a word.
    case tiny

    public var id: Self { self }

    var title: String { title(language: nil) }

    func title(language: AppLanguage?) -> String {
        switch self {
        case .normal: L10n.mac("Normal", language: language)
        case .small: L10n.mac("Small", language: language)
        case .tiny: L10n.mac("Tiny", language: language)
        }
    }

    /// "Listening" and the time stand beside the reeds.
    var saysWhatHappens: Bool { self == .normal }

    /// The cap of the key that is the way out, or the way on.
    var showsKeys: Bool { self != .tiny }

    var height: CGFloat {
        switch self {
        case .normal: Bauspiel.Size.capsuleHeight
        case .small: Bauspiel.Size.capsuleSmallHeight
        case .tiny: Bauspiel.Size.capsuleTinyHeight
        }
    }

    /// Of the capsule. The two without words are as wide as what they hold.
    var leastWidth: CGFloat { self == .normal ? Bauspiel.Size.capsuleMinWidth : reeds.width }

    var reeds: Reeds {
        switch self {
        case .normal: Reeds(size: CGSize(width: 64, height: 28), sides: 20)
        case .small: Reeds(size: CGSize(width: 56, height: 22), sides: 14)
        case .tiny: Reeds(size: CGSize(width: 32, height: 13), sides: 6, zoom: 0.6)
        }
    }

    /// The field of reeds in this size.
    struct Reeds: Equatable {
        let size: CGSize
        /// The room beside the field, where a loud voice bends the reeds to.
        var sides: CGFloat = 0
        /// The tiny field is the same one, seen from further away: with reeds
        /// as wide as elsewhere it would have room for six.
        var zoom = 1.0

        var width: CGFloat { size.width + sides * 2 }

        /// The reeds stand on the lower edge of the field and most are half as high as it. This much
        /// higher they are in the middle of the capsule.
        var lift: CGFloat { (size.height * 0.15).rounded() }
    }
}

@MainActor
protocol OverlaySizeConfiguring: AnyObject {
    var size: DictationOverlaySize { get set }
    /// Shows the window for a moment where it will stand, as large as it will
    /// be: who changes its size or its place sees what was chosen.
    func showSample()
}
