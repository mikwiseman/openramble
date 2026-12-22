import DictationCore
import SwiftUI

/// The days as a field, one reed for each, as tall as the words said that day.
/// A finger or a pointer that moves along it is a hand in the grass: the reeds
/// give way, and `day` is the one under it. When the hand is gone no day is
/// read out, and today stands in full ink.
struct DayField: View {
    let words: [Int]
    @Binding var day: Int?

    /// A reed at the end of the field leans out of it.
    fileprivate static let sides = 20.0

    @State private var reeds = DayReeds()
    /// Where the hand is. A new place is a new picture.
    @State private var hand: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        GeometryReader { place in
            FieldSurface(ink: Bauspiel.Palette.ink, sides: Self.sides) {
                reeds.isStill ? 0 : 60
            } picture: { [words, day, hand, still] width, height, time in
                reeds.move(words, width: width, height: height, at: time, still: still)
                return reeds.field(readingOut: hand == nil ? day ?? words.indices.last : day)
            }
            .padding(.horizontal, -Self.sides)
            .frame(width: place.size.width)
            .contentShape(.rect)
            .modifier(Strokes { touch($0, width: place.size.width) })
        }
    }

    private func touch(_ stroke: Strokes.Stroke?, width: CGFloat) {
        guard let stroke, width > 0, !words.isEmpty else {
            (hand, day) = (nil, nil)
            return
        }
        if !still { reeds.brush(at: stroke.x, speed: stroke.speed) }
        hand = stroke.x
        let under = Int(min(stroke.x / width, 0.9999) * CGFloat(words.count))
        if day != under { day = under }
    }
}

/// The same field on paper, all grown and at rest: for a picture to share,
/// which a layer of its own is never part of.
struct DayFieldPicture: View {
    let words: [Int]
    @Environment(\.self) private var environment

    var body: some View {
        Canvas { context, size in
            let width = size.width - DayField.sides * 2
            var field = ReedField.planted(days: words, width: width, height: size.height)
            field.stand(level: 0, phase: .listening)
            context.withCGContext { canvas in
                let isMirrored = environment.layoutDirection == .rightToLeft
                canvas.translateBy(x: isMirrored ? DayField.sides + width : DayField.sides, y: 0)
                if isMirrored { canvas.scaleBy(x: -1, y: 1) }
                let ink = Bauspiel.Palette.ink.resolve(in: environment).cgColor
                field.draw(in: canvas, paint: .init(ink: ink))
            }
        }
        .padding(.horizontal, -DayField.sides)
    }
}

extension Date.FormatStyle {
    /// For a date that stands first, with nothing before it.
    var startingALine: Self {
        var style = self
        style.capitalizationContext = .beginningOfSentence
        return style
    }
}

/// "87,290 words" with the number large and the word small beside it, in the
/// order of the language.
func largeCount(_ text: String, face: String, size: CGFloat) -> AttributedString {
    guard let first = text.firstIndex(where: \.isNumber), let last = text.lastIndex(where: \.isNumber) else {
        return AttributedString(text)
    }
    var number = AttributedString(text[first...last])
    number.font = .custom(face, fixedSize: size)
    number.tracking = size * -0.02
    number.foregroundColor = Bauspiel.Palette.ink
    return AttributedString(text[..<first]) + number + AttributedString(text[text.index(after: last)...])
}

/// The field between two pictures.
@MainActor
private final class DayReeds {
    private var field: ReedField?
    private var words: [Int] = []
    private var last: TimeInterval?

    var isStill: Bool { field?.isStill ?? false }

    func field(readingOut day: Int?) -> ReedField? {
        field?.chosen = day
        return field
    }

    func move(_ days: [Int], width: Double, height: Double, at time: TimeInterval, still: Bool) {
        guard width > 0, height > 0, !days.isEmpty else { return }
        if field?.width != width || field?.height != height || days != words {
            let isGrown = field?.grown == 1
            field = .planted(days: days, width: width, height: height)
            // Another width is not another spring.
            if still || isGrown { field?.stand(level: 0, phase: .listening) }
            words = days
        }
        if !still { field?.step(max(0, time - (last ?? time)), level: 0) }
        last = isStill ? nil : time
    }

    func brush(at x: CGFloat, speed: Double) { field?.brush(at: x, speed: speed) }
}
