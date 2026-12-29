import SwiftUI

/// The sizes the one window writes in, all Onest. Large is for what the person
/// says and for the sentence on Home; everything else is one of three small
/// sizes.
enum WindowType {
    typealias Role = Bauspiel.Typography.Role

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

    /// The larger what was said is, the shorter it is.
    static func said(_ text: String) -> Role { text.count <= 140 ? words : wordsLong }
}

enum WindowSize {
    /// Round what floats and holds more than a line.
    static let paneRadius: CGFloat = 20
    static let paneInset: CGFloat = 8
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
    /// The foot of a page, where the voice is: the days on Home, the line of
    /// what was said, and the field while it is being said.
    static let days: CGFloat = 300
    static let line: CGFloat = 152
    static let live: CGFloat = 480
    static let sun: CGFloat = 132
}

extension View {
    /// Text in one of the window's sizes, in one of the inks.
    func written(_ role: WindowType.Role, _ ink: Color = Bauspiel.Palette.ink) -> some View {
        bauspiel(role).foregroundStyle(ink)
    }
}
