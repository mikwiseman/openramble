import AppKit
import SwiftUI

/// Live input alone has an accent. Shape and the adjacent state label
/// distinguish writing, completion and the need for attention.
enum StatusColorRole: CaseIterable, Equatable {
    case recording
    case processing
    case success
    case attention

    var color: Color {
        switch self {
        case .recording: return Bauspiel.Palette.live
        case .processing, .success, .attention: return Bauspiel.Palette.ink
        }
    }

    var nsColor: NSColor {
        switch self {
        case .recording: return Bauspiel.NSPalette.live
        case .processing, .success, .attention: return Bauspiel.NSPalette.ink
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
