import AppKit
import SwiftUI

/// Ramble Neutral, shared on the Mac, the
/// iPhone, Windows and Linux.
///
/// Generated from design/tokens.json by scripts/generate-tokens.py. Do not edit.
///
/// The names are the same on every Apple platform and the values are this
/// platform's own: `Bauspiel.Size.control` is 28 here.
enum Bauspiel {
    /// Every edge sits on a 4 pt grid.
    static let grid: CGFloat = 4

    /// Adaptive Neutral colours for light, dark and increased contrast.
    enum Palette {
        static let page = Color(nsColor: NSPalette.page)
        static let card = Color(nsColor: NSPalette.card)
        /// The window itself, under its one sheet.
        static let ground = Color(nsColor: NSPalette.ground)
        /// The page that lies on the ground.
        static let sheet = Color(nsColor: NSPalette.sheet)
        /// The chosen row on the ground.
        static let raised = Color(nsColor: NSPalette.raised)
        /// Fields, soft buttons and a row under the pointer, on ground and sheet alike.
        static let well = Color(nsColor: NSPalette.well)
        /// The same under the pointer or pressed.
        static let wellHi = Color(nsColor: NSPalette.wellHi)
        /// Between two rows on the sheet.
        static let hairline = Color(nsColor: NSPalette.hairline)
        static let soft = Color(nsColor: NSPalette.soft)
        static let soft2 = Color(nsColor: NSPalette.soft2)
        static let soft3 = Color(nsColor: NSPalette.soft3)
        static let divider = Color(nsColor: NSPalette.divider)
        static let edge = Color(nsColor: NSPalette.edge)
        static let caption = Color(nsColor: NSPalette.caption)
        static let secondary = Color(nsColor: NSPalette.secondary)
        static let grey = Color(nsColor: NSPalette.grey)
        static let ink = Color(nsColor: NSPalette.ink)
        static let ink2 = Color(nsColor: NSPalette.ink2)
        static let ink3 = Color(nsColor: NSPalette.ink3)
        static let onInk = Color(nsColor: NSPalette.onInk)
        static let live = Color(nsColor: NSPalette.live)
        static let danger = Color(nsColor: NSPalette.danger)
        static let dangerTint = Color(nsColor: NSPalette.dangerTint)
        static let keyFace = Color(nsColor: NSPalette.keyFace)
        static let keyEdge = Color(nsColor: NSPalette.keyEdge)
        static let onKeyEdge = Color(nsColor: NSPalette.onKeyEdge)
        /// Neutral base under floating controls on the Stage.
        static let tone = Color(nsColor: NSPalette.tone)
        /// Glow under the record control; decorative only.
        static let aura = Color(nsColor: NSPalette.aura)
        /// Upper stop of the glass fill and the ring round the record control.
        static let glassHi = Color(nsColor: NSPalette.glassHi)
    }

    /// The same colours as `NSColor`, for drawing outside SwiftUI.
    enum NSPalette {
        static var page: NSColor { swatch(rgb(0xFFFFFF), dark: rgb(0x121316)) }
        static var card: NSColor { swatch(rgb(0xF9FAFB), dark: rgb(0x191A1E)) }
        static var ground: NSColor { swatch(rgb(0xEEF0F4), dark: rgb(0x0F1013)) }
        static var sheet: NSColor { swatch(rgb(0xFFFFFF), dark: rgb(0x191A1E)) }
        static var raised: NSColor { swatch(rgb(0xFFFFFF), dark: rgb(0x24262C)) }
        static var well: NSColor { swatch(rgba(0x191A1E, 0.055), dark: rgba(0xFFFFFF, 0.07)) }
        static var wellHi: NSColor { swatch(rgba(0x191A1E, 0.095), dark: rgba(0xFFFFFF, 0.12)) }
        static var hairline: NSColor { swatch(rgba(0x191A1E, 0.09), dark: rgba(0xFFFFFF, 0.09)) }
        static var soft: NSColor { swatch(rgb(0xF1F3F6), dark: rgb(0x22252A)) }
        static var soft2: NSColor { swatch(rgb(0xEBEEF2), dark: rgb(0x292C32)) }
        static var soft3: NSColor { swatch(rgb(0xE3E6EB), dark: rgb(0x31343A)) }
        static var divider: NSColor { swatch(rgb(0xD7DBE1), dark: rgb(0x3A3D44)) }
        static var edge: NSColor { swatch(rgb(0x858A92), dark: rgb(0x8D939C), lightContrast: rgb(0x555A63), darkContrast: rgb(0xBCBFC5)) }
        static var caption: NSColor { swatch(rgb(0x656972), dark: rgb(0xA9B0BA), lightContrast: rgb(0x555A63), darkContrast: rgb(0xBCBFC5)) }
        static var secondary: NSColor { swatch(rgb(0x555A63), dark: rgb(0xBCBFC5), lightContrast: rgb(0x191A1E), darkContrast: rgb(0xF5F5F6)) }
        static var grey: NSColor { swatch(rgb(0x555A63), dark: rgb(0xBCBFC5), lightContrast: rgb(0x191A1E), darkContrast: rgb(0xF5F5F6)) }
        static var ink: NSColor { swatch(rgb(0x191A1E), dark: rgb(0xF5F5F6)) }
        static var ink2: NSColor { swatch(rgb(0x34373D), dark: rgb(0xD7DBE1)) }
        static var ink3: NSColor { swatch(rgb(0x43474F), dark: rgb(0xCACED5)) }
        static var onInk: NSColor { swatch(rgb(0xF9FAFB), dark: rgb(0x121316)) }
        static var live: NSColor { swatch(rgb(0xB82A19), dark: rgb(0xFF8171), lightContrast: rgb(0x912014), darkContrast: rgb(0xFFA196)) }
        static var danger: NSColor { swatch(rgb(0x91322C), dark: rgb(0xFDB6AD), lightContrast: rgb(0x741C15), darkContrast: rgb(0xFFCEC6)) }
        static var dangerTint: NSColor { swatch(rgb(0xFDE9E7), dark: rgb(0x36201D)) }
        static var keyFace: NSColor { swatch(rgb(0xF9FAFB), dark: rgb(0x31343A)) }
        static var keyEdge: NSColor { swatch(rgb(0x555A63), dark: rgb(0xA9B0BA)) }
        static var onKeyEdge: NSColor { swatch(rgb(0xFFFFFF), dark: rgb(0x121316)) }
        static var tone: NSColor { swatch(rgb(0xF8F9FB), dark: rgb(0x16181D)) }
        static var aura: NSColor { swatch(rgba(0xCAD1DB, 0.46), dark: rgba(0x59606F, 0.26)) }
        static var glassHi: NSColor { swatch(rgba(0xFFFFFF, 0.52), dark: rgba(0x4D525B, 0.44)) }

        private static func swatch(
            _ light: NSColor, dark: NSColor, lightContrast: NSColor? = nil, darkContrast: NSColor? = nil
        ) -> NSColor {
            NSColor(name: nil) { appearance in
                let names: [NSAppearance.Name] = [
                    .aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
                ]
                switch appearance.bestMatch(from: names) {
                case .darkAqua?: return dark
                case .accessibilityHighContrastAqua?: return lightContrast ?? light
                case .accessibilityHighContrastDarkAqua?: return darkContrast ?? dark
                default: return light
                }
            }
        }

        static func rgb(_ hex: UInt32) -> NSColor {
            rgba(hex, 1)
        }

        static func rgba(_ hex: UInt32, _ alpha: CGFloat) -> NSColor {
            NSColor(
                srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: alpha
            )
        }

        static func adaptive(_ light: NSColor, dark: NSColor) -> NSColor {
            swatch(light, dark: dark)
        }
    }

    /// App icon and resting record control colours.
    enum Brand {
        static let tileStart = Color(nsColor: NSPalette.adaptive(NSPalette.rgb(0xFFE86A), dark: NSPalette.rgb(0xFFE86A)))
        static let tileEnd = Color(nsColor: NSPalette.adaptive(NSPalette.rgb(0xFFB418), dark: NSPalette.rgb(0xFFB418)))
        static let letter = Color(nsColor: NSPalette.adaptive(NSPalette.rgb(0x131322), dark: NSPalette.rgb(0x131322)))
        static let dot = Color(nsColor: NSPalette.adaptive(NSPalette.rgb(0xFF3B30), dark: NSPalette.rgb(0xFF3B30)))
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
        /// The capsule's edge when it is solid.
        static let capsuleEdge: CGFloat = 1.5
    }

    /// Platform dimensions in points.
    enum Size {
        static let control: CGFloat = 28
        static let controlWide: CGFloat = 28
        static let target: CGFloat = 28
        static let buttonMinWidth: CGFloat = 56
        static let buttonPadding: CGFloat = 12
        static let buttonGap: CGFloat = 8
        static let quietPadding: CGFloat = 6
        static let record: CGFloat = 28
        static let stop: CGFloat = 24
        static let iconBlock: CGFloat = 28
        static let icon: CGFloat = 16
        static let keyCap: CGFloat = 24
        static let keyCapRim: CGFloat = 2
        static let keyCapPadding: CGFloat = 7
        static let segment: CGFloat = 24
        static let segmentPadding: CGFloat = 10
        static let trayInset: CGFloat = 2
        static let fieldPadding: CGFloat = 8
        static let rowPaddingVertical: CGFloat = 6
        static let rowPaddingHorizontal: CGFloat = 8
        static let progressBlock: CGFloat = 12
        static let progressGap: CGFloat = 4
        static let capsuleHeight: CGFloat = 44
        static let capsuleRadius: CGFloat = 22
        static let capsuleMinWidth: CGFloat = 120
        static let capsuleMaxWidth: CGFloat = 420
        static let capsuleSmallHeight: CGFloat = 32
        static let capsuleTinyHeight: CGFloat = 18
    }

    /// Onest Regular for reading and Medium for emphasis.
    enum Typography {
        /// Onest Medium.
        static let labelFace = "Onest-Medium"
        /// Emphasis under Bold Text.
        static let labelFaceBoldText = "Onest-Bold"
        /// Onest Regular, the text face: one family for the app's words and the person's.
        static let textFace = "Onest-Regular"
        /// Onest Medium: the text face when Bold Text is on.
        static let textFaceBoldText = "Onest-Medium"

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

            /// The font. `boldText` is `legibilityWeight == .bold`. Letters
            /// Onest lacks, Greek and Hebrew among them, come from the system
            /// font at the same weight (`design/OnestCascade.swift`).
            func font(boldText: Bool = false) -> Font {
                let font: Font = switch face {
                case .label: OnestCascade.font(boldText ? Typography.labelFaceBoldText : Typography.labelFace, size: size)
                case .system: .system(size: size)
                case .text: OnestCascade.font(boldText ? Typography.textFaceBoldText : Typography.textFace, size: size)
                }
                return tabular ? font.monospacedDigit() : font
            }
        }

        /// Say anything.
        static let display = Role(face: .text, size: 28, lineHeight: 32, tracking: -0.02, tabular: false)
        /// Your words.
        static let title = Role(face: .text, size: 22, lineHeight: 26, tracking: 0, tabular: false)
        /// This week.
        static let heading = Role(face: .label, size: 15, lineHeight: 20, tracking: 0, tabular: false)
        /// A button's word.
        static let label = Role(face: .label, size: 13, lineHeight: 16, tracking: 0.02, tabular: false)
        /// A switcher segment, a key cap, the capsule.
        static let labelCompact = Role(face: .label, size: 13, lineHeight: 16, tracking: 0.02, tabular: false)
        /// Today, in grey.
        static let smallLabel = Role(face: .label, size: 11, lineHeight: 14, tracking: 0.02, tabular: false)
        /// A running time is the app talking: its digits stand in columns.
        static let timer = Role(face: .label, size: 13, lineHeight: 16, tracking: 0.02, tabular: true)
        /// Words, opened: a take up to 140 characters.
        static let wordsLarge = Role(face: .text, size: 24, lineHeight: 32, tracking: 0, tabular: false)
        /// Words, live and medium takes.
        static let words = Role(face: .text, size: 17, lineHeight: 24, tracking: 0, tabular: false)
        /// Words, long takes and transcripts.
        static let wordsSmall = Role(face: .text, size: 15, lineHeight: 23, tracking: 0, tabular: false)
        /// A field's text, a pop-up's value, a list row, the needs-you sentence.
        static let body = Role(face: .system, size: 13, lineHeight: 16, tracking: 0, tabular: false)
        /// The app's sentences, in grey.
        static let note = Role(face: .system, size: 12, lineHeight: 16, tracking: 0, tabular: false)
        /// Times, sizes, counts, in grey, tabular.
        static let meta = Role(face: .system, size: 11, lineHeight: 14, tracking: 0, tabular: true)
    }

    /// The sizes the one window writes in, all Onest.
    enum WindowType {
        typealias Role = Typography.Role

        /// The sentence on Home, on the page for the screen, and what is read aloud.
        static let sentence = Role(face: .text, size: 38, lineHeight: 52, tracking: -0.02, tabular: false)
        static let sentenceNarrow = Role(face: .text, size: 30, lineHeight: 41, tracking: -0.02, tabular: false)
        static let welcome = Role(face: .text, size: 44, lineHeight: 54, tracking: -0.025, tabular: false)
        /// The name of a page, and of a recording.
        static let title = Role(face: .text, size: 28, lineHeight: 36, tracking: -0.015, tabular: false)
        /// A number that is looked at.
        static let number = Role(face: .text, size: 28, lineHeight: 36, tracking: -0.01, tabular: false)
        /// What was said, up to 140 letters, and what is being said now.
        static let words = Role(face: .text, size: 28, lineHeight: 41, tracking: -0.005, tabular: false)
        /// What was said at length, and a recording.
        static let wordsLong = Role(face: .text, size: 20, lineHeight: 31, tracking: -0.005, tabular: false)
        /// A sentence that explains the page.
        static let lead = Role(face: .text, size: 16, lineHeight: 25, tracking: 0, tabular: false)
        /// A row of Settings, a field, a tab.
        static let text = Role(face: .text, size: 15, lineHeight: 21, tracking: 0, tabular: false)
        static let textStrong = Role(face: .label, size: 15, lineHeight: 21, tracking: 0, tabular: false)
        /// The words of a row in the list.
        static let row = Role(face: .text, size: 14, lineHeight: 19, tracking: 0, tabular: false)
        /// A button, and a place in the list.
        static let button = Role(face: .label, size: 14, lineHeight: 19, tracking: 0, tabular: false)
        /// When and where it was said, and a hint under a setting.
        static let small = Role(face: .text, size: 13, lineHeight: 18, tracking: 0, tabular: false)
        static let smallStrong = Role(face: .label, size: 13, lineHeight: 18, tracking: 0, tabular: false)
        /// The day above its rows and the time in a row.
        static let tiny = Role(face: .text, size: 12, lineHeight: 16, tracking: 0, tabular: false)
    }

    /// The dimensions of the one window, in points.
    enum WindowSize {
        /// Between the sheet and the edge of the window.
        static let margin: CGFloat = 8
        static let sheetRadius: CGFloat = 20
        /// The strip of the window's own buttons.
        static let bar: CGFloat = 52
        static let row: CGFloat = 36
        static let rowRadius: CGFloat = 12
        static let pill: CGFloat = 36
        static let pillLarge: CGFloat = 44
        static let field: CGFloat = 44
        static let settingRow: CGFloat = 52
        static let recordHeight: CGFloat = 50
        static let recordWidth: CGFloat = 264
        /// No page is read wider than this.
        static let page: CGFloat = 860
        /// The foot of a page, where the voice is: the days on Home, the line of what was said, and the field while it is being said.
        static let days: CGFloat = 300
        static let line: CGFloat = 152
        static let live: CGFloat = 480
        static let sun: CGFloat = 132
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
            static let dotsPulse: TimeInterval = 1
            static let crossFade: TimeInterval = 0.12
            static let copiedHold: TimeInterval = 1
            static let stalled: TimeInterval = 10
        }

        /// A flat block goes down this far when pressed.
        static let flatTravel: CGFloat = 1
        /// The capsule moves this far as it leaves.
        static let capsuleTravel: CGFloat = 4
        /// The done sign arrives from this scale.
        static let doneScale: CGFloat = 0.8
        /// The dots' opacity at the bottom of a pulse.
        static let pulseLow: CGFloat = 0.4
    }
}
