import Foundation

/// Preserve the locale's spelling, capitalisation and shortcut names.
/// Compact state labels omit trailing ellipses.
enum LabelCase {
    static func text(_ label: String) -> String {
        var text = label.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasSuffix("…") {
            text.removeLast()
        } else if text.hasSuffix("...") {
            text.removeLast(3)
        }
        return text
    }
}
