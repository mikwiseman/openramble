import AppKit
import SwiftUI

/// One meaning per colour, everywhere in the app.
///
/// The four colours are signs, not decoration: each fills a sign and nothing
/// else. No word is printed in them and no word sits on them, and none of them
/// tints a block. Everything else is ink on the page.
///
/// - `recording` — red: your voice, the microphone capturing. Never danger.
/// - `processing` — blue: words being written down.
/// - `success` — green: done, kept, allowed.
/// - `attention` — yellow: something needs you, and your work is safe.
enum StatusColorRole: CaseIterable, Equatable {
    case recording
    case processing
    case success
    case attention

    var color: Color {
        switch self {
        case .recording: return Bauspiel.Palette.red
        case .processing: return Bauspiel.Palette.blue
        case .success: return Bauspiel.Palette.green
        case .attention: return Bauspiel.Palette.yellow
        }
    }

    var nsColor: NSColor {
        switch self {
        case .recording: return Bauspiel.NSPalette.red
        case .processing: return Bauspiel.NSPalette.blue
        case .success: return Bauspiel.NSPalette.green
        case .attention: return Bauspiel.NSPalette.yellow
        }
    }

    /// The sign that carries this colour.
    var sign: Sign {
        switch self {
        case .recording: return .sky
        case .processing: return .dots
        case .success: return .done
        case .attention: return .need
        }
    }
}
