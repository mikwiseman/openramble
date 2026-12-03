import UIKit
import SwiftUI

/// Bauspiel: the visual language OpenRamble speaks on the iPhone, the
/// Mac, Windows and Linux.
///
/// Generated from design/tokens.json by scripts/generate-tokens.py. Do not edit.
///
/// The names are the same on every Apple platform and the values are this
/// platform's own: `Bauspiel.Size.control` is 44 here.
enum Bauspiel {
    /// Every edge sits on a 4 pt grid.
    static let grid: CGFloat = 4

    /// One colour, one meaning: red is your voice, blue the app is working, green
    /// done, yellow the app needs you; they only ever fill a sign, and nothing is
    /// printed on red, green or blue. Everything else is ink. Each colour follows
    /// light, dark and Increase Contrast by itself.
    enum Palette {
        /// The ground.
        static let page = Color(uiColor: UIPalette.page)
        /// Everything else; also the accent and the focus ring.
        static let ink = Color(uiColor: UIPalette.ink)
        /// An ink block under the pointer.
        static let ink2 = Color(uiColor: UIPalette.ink2)
        /// An ink block pressed.
        static let ink3 = Color(uiColor: UIPalette.ink3)
        /// The lightest words: notes, meta, words still being heard.
        static let grey = Color(uiColor: UIPalette.grey)
        /// A block you can push.
        static let soft = Color(uiColor: UIPalette.soft)
        /// A soft block under the pointer.
        static let soft2 = Color(uiColor: UIPalette.soft2)
        /// A soft block pressed; an empty progress block.
        static let soft3 = Color(uiColor: UIPalette.soft3)
        /// The one line colour, 3:1 on page and on soft; with Increase Contrast every soft block gains a 1 pt edge in it.
        static let edge = Color(uiColor: UIPalette.edge)
        /// A word on an ink block.
        static let onInk = Color(uiColor: UIPalette.onInk)
        /// Your voice.
        static let red = Color(uiColor: UIPalette.red)
        /// The rim under the record and stop blocks, and their face while pressed under Reduce Motion.
        static let redRim = Color(uiColor: UIPalette.redRim)
        /// The app is working.
        static let blue = Color(uiColor: UIPalette.blue)
        /// Done.
        static let green = Color(uiColor: UIPalette.green)
        /// The app needs you.
        static let yellow = Color(uiColor: UIPalette.yellow)
        static let yellowRim = Color(uiColor: UIPalette.yellowRim)
        /// Yellow is weak on a light page, so its sign stands on an ink edge.
        static let yellowEdge = Color(uiColor: UIPalette.yellowEdge)
        /// The mark inside the yellow sign.
        static let onYellow = Color(uiColor: UIPalette.onYellow)
        /// The dictation key cap.
        static let keyFace = Color(uiColor: UIPalette.keyFace)
        /// The key cap's outline and rim, one colour, darker than its face.
        static let keyEdge = Color(uiColor: UIPalette.keyEdge)
        /// The key's word while held under Reduce Motion.
        static let onKeyEdge = Color(uiColor: UIPalette.onKeyEdge)
    }

    /// The same colours as `UIColor`, for drawing outside SwiftUI.
    enum UIPalette {
        static var page: UIColor { swatch(0xFBFAF6, dark: 0x161616) }
        static var ink: UIColor { swatch(0x161616, dark: 0xFBFAF6) }
        static var ink2: UIColor { swatch(0x33322F, dark: 0xEDEAE2) }
        static var ink3: UIColor { swatch(0x45433E, dark: 0xD9D5CB) }
        static var grey: UIColor { swatch(0x615F59, dark: 0xA5A29A, lightContrast: 0x45433E, darkContrast: 0xC9C6BE) }
        static var soft: UIColor { swatch(0xE9E5DA, dark: 0x302F2B) }
        static var soft2: UIColor { swatch(0xDDD8CB, dark: 0x3B3A36) }
        static var soft3: UIColor { swatch(0xD0CABC, dark: 0x474641) }
        static var edge: UIColor { swatch(0x85817A, dark: 0x7F7C75, lightContrast: 0x6B6962, darkContrast: 0xA5A29A) }
        static var onInk: UIColor { swatch(0xFBFAF6, dark: 0x161616) }
        static var red: UIColor { swatch(0xE03A26, dark: 0xF0503A, lightContrast: 0xB82A19, darkContrast: 0xFF6B57) }
        static var redRim: UIColor { swatch(0xA82616, dark: 0xB5382A, lightContrast: 0x7A1A0E, darkContrast: 0xC0402D) }
        static var blue: UIColor { swatch(0x2456C8, dark: 0x4C7BEA, lightContrast: 0x1B46A8, darkContrast: 0x7FA2F2) }
        static var green: UIColor { swatch(0x2F8F5B, dark: 0x45AE74, lightContrast: 0x1F6B41, darkContrast: 0x5FC78D) }
        static var yellow: UIColor { swatch(0xF4C21C, dark: 0xF7CD3A) }
        static var yellowRim: UIColor { swatch(0xC99A0A, dark: 0xC9A21F) }
        static var yellowEdge: UIColor { swatch(0x161616, dark: 0xF7CD3A) }
        static var onYellow: UIColor { swatch(0x161616, dark: 0x161616) }
        static var keyFace: UIColor { swatch(0xFBFAF6, dark: 0x474641) }
        static var keyEdge: UIColor { swatch(0x161616, dark: 0x000000) }
        static var onKeyEdge: UIColor { swatch(0xFBFAF6, dark: 0xFBFAF6) }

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

    /// By the block's short side. A pane is its window's radius minus its inset.
    enum Radius {
        /// Blocks up to 12.
        static let small: CGFloat = 1.5
        /// Blocks from 12 to 56: buttons, fields, switches, icon blocks.
        static let block: CGFloat = 3
        /// Blocks over 56, such as the stop block on iPhone.
        static let large: CGFloat = 6
        /// A pane inside a window: window 20, inset 8, pane 12.
        static let pane: CGFloat = 12
    }

    /// Line widths, the same on every platform.
    enum Line {
        /// One ring everywhere, in ink, never a meaning colour.
        static let focusRing: CGFloat = 2
        /// The ring stands this far clear of the block.
        static let focusGap: CGFloat = 2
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

    /// Points. A block is 44 tall here. The record block's rim is 7% of
    /// the block, at least 2, and it is how far the block travels; stop is the
    /// same block squared at 6/7 the size.
    enum Size {
        static let control: CGFloat = 44
        static let controlWide: CGFloat = 52
        static let target: CGFloat = 44
        static let buttonMinWidth: CGFloat = 72
        static let buttonPadding: CGFloat = 16
        static let buttonGap: CGFloat = 8
        static let quietPadding: CGFloat = 8
        static let record: CGFloat = 84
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

    /// Two faces. The label face is the app talking: short, bold, lowercase
    /// labels and titles. The text face is the platform's own, for the person's
    /// words, the app's sentences and small facts.
    enum Typography {
        /// Geologica Bauspiel Bold, the label face.
        static let labelFace = "GeologicaBauspiel-Bold"
        /// Geologica Bauspiel ExtraBold: the label face when Bold Text is on.
        static let labelFaceBoldText = "GeologicaBauspiel-ExtraBold"

        struct Role: Sendable {
            enum Face: Sendable { case label, text }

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
            /// `legibilityWeight == .bold`: the label face turns ExtraBold, and the
            /// text face follows Bold Text by itself.
            func font(boldText: Bool = false) -> Font {
                let font: Font = switch face {
                case .label:
                    .custom(
                        boldText ? Typography.labelFaceBoldText : Typography.labelFace,
                        size: size, relativeTo: textStyle
                    )
                case .text: .system(textStyle)
                }
                return tabular ? font.monospacedDigit() : font
            }
        }

        /// Say anything.
        static let display = Role(face: .label, size: 40, lineHeight: 42, tracking: -0.02, tabular: false, textStyle: .largeTitle)
        /// Your words.
        static let title = Role(face: .label, size: 28, lineHeight: 32, tracking: -0.02, tabular: false, textStyle: .title)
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
        static let body = Role(face: .text, size: 17, lineHeight: 22, tracking: 0, tabular: false, textStyle: .body)
        /// The app's sentences, in grey.
        static let note = Role(face: .text, size: 15, lineHeight: 20, tracking: 0, tabular: false, textStyle: .subheadline)
        /// Times, sizes, counts, in grey, tabular.
        static let meta = Role(face: .text, size: 13, lineHeight: 18, tracking: 0, tabular: true, textStyle: .footnote)
    }

    /// Short and physical: no single move is longer than 300 ms. Under Reduce
    /// Motion nothing travels: a press swaps the face to the rim colour, shapes
    /// cross-fade in `Seconds.crossFade`, and the writing dots pulse in place.
    enum Motion {
        /// A block goes down: 1 pt for a flat block, its rim for record, stop and the key cap.
        static let press = Animation.timingCurve(0.2, 0, 0, 1, duration: 0.09)
        /// And comes back.
        static let release = Animation.timingCurve(0.34, 1.4, 0.64, 1, duration: 0.15)
        /// A fill changing under the pointer.
        static let quick = Animation.timingCurve(0.25, 0.1, 0.25, 1, duration: 0.14)
        /// A switch's block, a switcher's chosen segment.
        static let slide = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.15)
        /// Record turns into stop: 84 circle to 72 square, the rim comes along.
        static let move = Animation.timingCurve(0.34, 1.4, 0.64, 1, duration: 0.22)
        /// The capsule arrives, from the frame the key goes down.
        static let capsuleIn = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.15)
        /// It fades and moves capsuleTravel as it leaves.
        static let capsuleOut = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.2)
        /// The green disc drops in from doneScale.
        static let doneIn = Animation.timingCurve(0.34, 1.4, 0.64, 1, duration: 0.15)

        /// Every duration, in seconds, for timers and for animations built by hand.
        enum Seconds {
            static let press: TimeInterval = 0.09
            static let release: TimeInterval = 0.15
            static let quick: TimeInterval = 0.14
            static let slide: TimeInterval = 0.15
            static let move: TimeInterval = 0.22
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

/// The Liquid Glass tokens the current screens still read. Delete each one
/// when its last reader is restyled in `Bauspiel`, then this enum.
enum GlassTokens {
    enum Radius {
        static let surface: CGFloat = 24
        static let card: CGFloat = 16
        static let control: CGFloat = 10
        static let chip: CGFloat = 7
    }

    enum Block {
        static let unit: CGFloat = 44
        static let gap: CGFloat = 8
        static let padding: CGFloat = 24
        static let page: CGFloat = 44
        static let column: CGFloat = 620
    }

    enum Space {
        static let tight: CGFloat = 6
        static let inline: CGFloat = 10
        static let stack: CGFloat = 16
        static let section: CGFloat = 24
        static let page: CGFloat = 28
    }

    enum Stroke {
        static let hairline: CGFloat = 0.5
        static let emphasised: CGFloat = 0.75

        static func opacity(increasedContrast: Bool) -> Double {
            increasedContrast ? 0.42 : 0.12
        }
    }

    enum Motion {
        static let controlFeedback: Double = 120 / 1000
        static let surfaceChange: Double = 150 / 1000
    }
}
