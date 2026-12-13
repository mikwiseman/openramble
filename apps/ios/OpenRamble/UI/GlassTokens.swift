import UIKit
import SwiftUI

/// WAI Paper, shared on the iPhone, the
/// Mac, Windows and Linux.
///
/// Generated from design/tokens.json by scripts/generate-tokens.py. Do not edit.
///
/// The names are the same on every Apple platform and the values are this
/// platform's own: `Bauspiel.Size.control` is 44 here.
enum Bauspiel {
    /// Every edge sits on a 4 pt grid.
    static let grid: CGFloat = 4

    /// Adaptive Paper colours for light, dark and increased contrast.
    enum Palette {
        static let page = Color(uiColor: UIPalette.page)
        static let card = Color(uiColor: UIPalette.card)
        static let soft = Color(uiColor: UIPalette.soft)
        static let soft2 = Color(uiColor: UIPalette.soft2)
        static let soft3 = Color(uiColor: UIPalette.soft3)
        static let divider = Color(uiColor: UIPalette.divider)
        static let edge = Color(uiColor: UIPalette.edge)
        static let caption = Color(uiColor: UIPalette.caption)
        static let secondary = Color(uiColor: UIPalette.secondary)
        static let grey = Color(uiColor: UIPalette.grey)
        static let ink = Color(uiColor: UIPalette.ink)
        static let ink2 = Color(uiColor: UIPalette.ink2)
        static let ink3 = Color(uiColor: UIPalette.ink3)
        static let onInk = Color(uiColor: UIPalette.onInk)
        static let live = Color(uiColor: UIPalette.live)
        static let danger = Color(uiColor: UIPalette.danger)
        static let dangerTint = Color(uiColor: UIPalette.dangerTint)
        static let red = Color(uiColor: UIPalette.red)
        static let redRim = Color(uiColor: UIPalette.redRim)
        static let blue = Color(uiColor: UIPalette.blue)
        static let green = Color(uiColor: UIPalette.green)
        static let yellow = Color(uiColor: UIPalette.yellow)
        static let yellowRim = Color(uiColor: UIPalette.yellowRim)
        static let yellowEdge = Color(uiColor: UIPalette.yellowEdge)
        static let onYellow = Color(uiColor: UIPalette.onYellow)
        static let keyFace = Color(uiColor: UIPalette.keyFace)
        static let keyEdge = Color(uiColor: UIPalette.keyEdge)
        static let onKeyEdge = Color(uiColor: UIPalette.onKeyEdge)
    }

    /// The same colours as `UIColor`, for drawing outside SwiftUI.
    enum UIPalette {
        static var page: UIColor { swatch(0xFFFFFF, dark: 0x131110) }
        static var card: UIColor { swatch(0xFBFAF8, dark: 0x1A1816) }
        static var soft: UIColor { swatch(0xF3F0ED, dark: 0x22201D) }
        static var soft2: UIColor { swatch(0xEFECE8, dark: 0x292724) }
        static var soft3: UIColor { swatch(0xE7E3DF, dark: 0x312F2B) }
        static var divider: UIColor { swatch(0xDBD7D2, dark: 0x3A3734) }
        static var edge: UIColor { swatch(0x8A8580, dark: 0x8D8883, lightContrast: 0x55504B, darkContrast: 0xC8C3BE) }
        static var caption: UIColor { swatch(0x6E6A64, dark: 0xAFAAA4, lightContrast: 0x55504B, darkContrast: 0xC8C3BE) }
        static var secondary: UIColor { swatch(0x55504B, dark: 0xC8C3BE, lightContrast: 0x1B1916, darkContrast: 0xEAE7E4) }
        static var grey: UIColor { swatch(0x55504B, dark: 0xC8C3BE, lightContrast: 0x1B1916, darkContrast: 0xEAE7E4) }
        static var ink: UIColor { swatch(0x1B1916, dark: 0xEAE7E4) }
        static var ink2: UIColor { swatch(0x34312D, dark: 0xDBD7D2) }
        static var ink3: UIColor { swatch(0x494540, dark: 0xCBC6C1) }
        static var onInk: UIColor { swatch(0xFBFAF8, dark: 0x131110) }
        static var live: UIColor { swatch(0xB82A19, dark: 0xFF8171, lightContrast: 0x912014, darkContrast: 0xFFA196) }
        static var danger: UIColor { swatch(0x91322C, dark: 0xFDB6AD, lightContrast: 0x741C15, darkContrast: 0xFFCEC6) }
        static var dangerTint: UIColor { swatch(0xFDE9E7, dark: 0x36201D) }
        static var red: UIColor { swatch(0xB82A19, dark: 0xFF8171, lightContrast: 0x912014, darkContrast: 0xFFA196) }
        static var redRim: UIColor { swatch(0x912014, dark: 0xFFA196, lightContrast: 0x741C15, darkContrast: 0xFFCEC6) }
        static var blue: UIColor { swatch(0x1B1916, dark: 0xEAE7E4) }
        static var green: UIColor { swatch(0x1B1916, dark: 0xEAE7E4) }
        static var yellow: UIColor { swatch(0x1B1916, dark: 0xEAE7E4) }
        static var yellowRim: UIColor { swatch(0x55504B, dark: 0xC8C3BE) }
        static var yellowEdge: UIColor { swatch(0x1B1916, dark: 0xEAE7E4) }
        static var onYellow: UIColor { swatch(0xFBFAF8, dark: 0x131110) }
        static var keyFace: UIColor { swatch(0xFBFAF8, dark: 0x312F2B) }
        static var keyEdge: UIColor { swatch(0x55504B, dark: 0xAFAAA4) }
        static var onKeyEdge: UIColor { swatch(0xFFFFFF, dark: 0x131110) }

        private static func swatch(
            _ light: UInt32, dark: UInt32, lightContrast: UInt32? = nil, darkContrast: UInt32? = nil
        ) -> UIColor {
            UIColor { traits in
                let contrast = traits.accessibilityContrast == .high
                if traits.userInterfaceStyle == .dark {
                    return rgb(contrast ? darkContrast ?? dark : dark)
                }
                return rgb(contrast ? lightContrast ?? light : light)
            }
        }

        private static func rgb(_ hex: UInt32) -> UIColor {
            UIColor(
                red: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: 1
            )
        }
    }

    /// Corner radii in points. Inset panels fit inside a 24-point window.
    enum Radius {
        static let small: CGFloat = 2
        static let block: CGFloat = 12
        static let large: CGFloat = 24
        static let pane: CGFloat = 16
    }

    /// Line widths, the same on every platform.
    enum Line {
        /// One ring everywhere, in ink, never a meaning colour.
        static let focusRing: CGFloat = 2
        /// The ring stands this far clear of the block.
        static let focusGap: CGFloat = 3
        /// A field's writing line, in grey.
        static let field: CGFloat = 1.5
        /// The writing line, in ink, while you are in the field.
        static let fieldFocus: CGFloat = 3
        /// The ink bar at the leading edge of a chosen row.
        static let selectionBar: CGFloat = 3
        /// The edge every soft block gains with Increase Contrast.
        static let contrastEdge: CGFloat = 1
        /// The edge of the chosen segment.
        static let segmentEdge: CGFloat = 1
        /// The ink slab under a quiet action's word.
        static let quietUnderline: CGFloat = 2
        /// The capsule's edge when it is solid.
        static let capsuleEdge: CGFloat = 1.5
    }

    /// Platform dimensions in points.
    enum Size {
        static let control: CGFloat = 44
        static let controlWide: CGFloat = 52
        static let target: CGFloat = 44
        static let buttonMinWidth: CGFloat = 72
        static let buttonPadding: CGFloat = 16
        static let buttonGap: CGFloat = 8
        static let quietPadding: CGFloat = 8
        static let record: CGFloat = 84
        static let recordFace: CGFloat = 64
        static let recordRim: CGFloat = 6
        static let recordLift: CGFloat = 2
        static let stop: CGFloat = 72
        static let stopRim: CGFloat = 5
        static let stopRadius: CGFloat = 6
        static let iconBlock: CGFloat = 36
        static let icon: CGFloat = 20
        static let keyCap: CGFloat = 28
        static let keyCapRim: CGFloat = 2
        static let keyCapPadding: CGFloat = 8
        static let switchWidth: CGFloat = 52
        static let switchHeight: CGFloat = 32
        static let switchInset: CGFloat = 3
        static let segment: CGFloat = 40
        static let segmentPadding: CGFloat = 16
        static let trayInset: CGFloat = 2
        static let fieldPadding: CGFloat = 12
        static let rowPaddingVertical: CGFloat = 12
        static let rowPaddingHorizontal: CGFloat = 16
        static let progressBlock: CGFloat = 16
        static let progressGap: CGFloat = 4
        static let capsuleHeight: CGFloat = 36
        static let capsuleRadius: CGFloat = 18
        static let capsuleMinWidth: CGFloat = 192
    }

    /// Geologica Light for reading and Medium for emphasis.
    enum Typography {
        /// Geologica Bauspiel Medium.
        static let labelFace = "GeologicaBauspiel-Medium"
        /// Emphasis under Bold Text.
        static let labelFaceBoldText = "GeologicaBauspiel-Bold"
        /// Geologica Bauspiel Light, the text face: one family for the app's words and the person's.
        static let textFace = "GeologicaBauspiel-Light"
        /// Geologica Bauspiel Medium: the text face when Bold Text is on.
        static let textFaceBoldText = "GeologicaBauspiel-Medium"

        struct Role: Sendable {
            enum Face: Sendable { case label, text, system }

            let face: Face
            /// Points.
            let size: CGFloat
            /// Points, baseline to baseline.
            let lineHeight: CGFloat
            /// Letter spacing as a fraction of the size: `.tracking(size * tracking)`.
            let tracking: CGFloat
            /// Figures stand in columns, so a running number never shakes.
            let tabular: Bool
            /// The Dynamic Type style the role scales with.
            let textStyle: Font.TextStyle

            /// The font, scaled with Dynamic Type. `boldText` is
            /// `legibilityWeight == .bold`: the label face turns Bold, and the
            /// text face turns Medium.
            func font(boldText: Bool = false) -> Font {
                let font: Font = switch face {
                case .label:
                    .custom(
                        boldText ? Typography.labelFaceBoldText : Typography.labelFace,
                        size: size, relativeTo: textStyle
                    )
                case .system: .system(textStyle)
                case .text:
                    .custom(
                        boldText ? Typography.textFaceBoldText : Typography.textFace,
                        size: size, relativeTo: textStyle
                    )
                }
                return tabular ? font.monospacedDigit() : font
            }
        }

        /// Say anything.
        static let display = Role(face: .text, size: 40, lineHeight: 42, tracking: -0.02, tabular: false, textStyle: .largeTitle)
        /// Your words.
        static let title = Role(face: .text, size: 28, lineHeight: 32, tracking: -0.02, tabular: false, textStyle: .title)
        /// This week.
        static let heading = Role(face: .label, size: 20, lineHeight: 24, tracking: 0, tabular: false, textStyle: .title3)
        /// A button's word.
        static let label = Role(face: .label, size: 17, lineHeight: 22, tracking: 0, tabular: false, textStyle: .headline)
        /// A switcher segment, a key cap, the capsule.
        static let labelCompact = Role(face: .label, size: 15, lineHeight: 20, tracking: 0, tabular: false, textStyle: .subheadline)
        /// Today, in grey.
        static let smallLabel = Role(face: .label, size: 13, lineHeight: 18, tracking: 0.02, tabular: false, textStyle: .footnote)
        /// A running time is the app talking: its digits stand in columns.
        static let timer = Role(face: .label, size: 17, lineHeight: 22, tracking: 0, tabular: true, textStyle: .headline)
        /// Words, opened: a take up to 140 characters.
        static let wordsLarge = Role(face: .text, size: 28, lineHeight: 36, tracking: 0, tabular: false, textStyle: .title)
        /// Words, live and medium takes.
        static let words = Role(face: .text, size: 20, lineHeight: 28, tracking: 0, tabular: false, textStyle: .title3)
        /// Words, long takes and transcripts.
        static let wordsSmall = Role(face: .text, size: 17, lineHeight: 26, tracking: 0, tabular: false, textStyle: .body)
        /// A field's text, a pop-up's value, a list row, the needs-you sentence.
        static let body = Role(face: .system, size: 17, lineHeight: 22, tracking: 0, tabular: false, textStyle: .body)
        /// The app's sentences, in grey.
        static let note = Role(face: .system, size: 15, lineHeight: 20, tracking: 0, tabular: false, textStyle: .subheadline)
        /// Times, sizes, counts, in grey, tabular.
        static let meta = Role(face: .system, size: 13, lineHeight: 18, tracking: 0, tabular: true, textStyle: .footnote)
    }

    /// Short and physical: no single move is longer than 300 ms. Under Reduce
    /// Motion nothing travels: a press swaps the face to the rim colour, shapes
    /// cross-fade in `Seconds.crossFade`, and the writing dots pulse in place.
    enum Motion {
        /// A block goes down: 1 pt for a flat block, its rim for record, stop and the key cap.
        static let press = Animation.timingCurve(0.2, 0, 0, 1, duration: 0.09)
        /// And comes back.
        static let release = Animation.timingCurve(0.22, 1, 0.36, 1, duration: 0.15)
        /// A fill changing under the pointer.
        static let quick = Animation.timingCurve(0.25, 0.1, 0.25, 1, duration: 0.18)
        /// A switch's block, a switcher's chosen segment.
        static let slide = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.15)
        /// Record turns into stop.
        static let move = Animation.timingCurve(0.22, 1, 0.36, 1, duration: 0.24)
        /// The capsule arrives, from the frame the key goes down.
        static let capsuleIn = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.15)
        /// It fades and moves capsuleTravel as it leaves.
        static let capsuleOut = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.2)
        /// Confirmation appears.
        static let doneIn = Animation.timingCurve(0.22, 1, 0.36, 1, duration: 0.15)

        /// Every duration, in seconds, for timers and for animations built by hand.
        enum Seconds {
            static let press: TimeInterval = 0.09
            static let release: TimeInterval = 0.15
            static let quick: TimeInterval = 0.18
            static let slide: TimeInterval = 0.15
            static let move: TimeInterval = 0.24
            static let capsuleIn: TimeInterval = 0.15
            static let capsuleOut: TimeInterval = 0.2
            static let doneIn: TimeInterval = 0.15
            static let settle: TimeInterval = 0.5
            static let skylinePack: TimeInterval = 0.3
            static let skylineHold: TimeInterval = 0.18
            static let skylineStep: TimeInterval = 0.25
            static let dotsLand: TimeInterval = 0.12
            static let dotsStagger: TimeInterval = 0.06
            static let dotsHop: TimeInterval = 0.3
            static let dotsLoop: TimeInterval = 0.9
            static let dotsPulse: TimeInterval = 1
            static let crossFade: TimeInterval = 0.12
            static let doneHold: TimeInterval = 1.5
            static let copiedHold: TimeInterval = 1
            static let stalled: TimeInterval = 10
        }

        /// A flat block goes down this far when pressed.
        static let flatTravel: CGFloat = 1
        /// The capsule moves this far as it leaves.
        static let capsuleTravel: CGFloat = 4
        /// A writing dot drops this far as it lands.
        static let dotsDrop: CGFloat = 4
        /// And hops this high.
        static let dotsHopHeight: CGFloat = 3
        /// The done sign arrives from this scale.
        static let doneScale: CGFloat = 0.8
        /// Stop is the record block at 6/7.
        static let stopScale: CGFloat = 0.857
        /// The dots' opacity at the bottom of a pulse.
        static let pulseLow: CGFloat = 0.4
    }
}
