import DictationCore
import SwiftUI

/// The small line of reeds in a row of the list: how it was said, and by its
/// length how long. It stands still, and until its loudness is known there is
/// nothing to see.
struct RowLine: View {
    static let height: CGFloat = 18
    /// Points between two reeds.
    static let gap = 3.4
    /// The last reed leans over the end of the line.
    private static let lean = 10.0

    /// How loud each part was, first to last, as `ReedLine` takes it.
    let wind: [UInt8]?
    let seconds: Double
    /// Another number, another small lean of the reeds.
    var seed: UInt32 = 7

    /// The width of the reeds. Longer is wider, though not in step, and an hour
    /// still leaves room for the time and the app.
    static func room(for seconds: Double) -> Double {
        let reeds = (Double(ReedLine.reeds(in: seconds)) * 0.36).rounded()
        return gap * min(32, max(Double(ReedLine.short), reeds))
    }

    /// The same for the same item, today and after the next launch.
    static func seed(of id: UUID) -> UInt32 {
        let bytes = id.uuid
        return UInt32(bytes.0) << 24 | UInt32(bytes.1) << 16 | UInt32(bytes.2) << 8 | UInt32(bytes.3)
    }

    var body: some View {
        if let wind, !wind.isEmpty {
            Canvas { context, size in
                let line = ReedLine(
                    wind: wind, room: Double(size.width) - Self.lean, height: Double(size.height), gap: Self.gap, seed: seed
                )
                let ink = Bauspiel.Palette.ink.resolve(in: context.environment).cgColor
                context.withCGContext { line.draw(in: $0, ink: ink) }
            }
            .frame(maxWidth: CGFloat(Self.room(for: seconds) + Self.lean))
            .frame(height: Self.height)
            .accessibilityHidden(true)
        }
    }
}

extension LibraryItem {
    /// How loud each part of it was, or `nil` while that is not known. The list
    /// asks here and nowhere else, so this is the one line to change when the
    /// loudness has a store. Every row in sight asks each time it is drawn: the
    /// answer has to come from memory.
    @MainActor
    func wind(in state: AppState) -> [UInt8]? {
        nil
    }

    var seconds: Double? {
        switch self {
        case let .dictation(entry): RowWords.length(entry.durationSeconds)
        case let .recording(recording): recording.duration
        }
    }
}
