import DictationCore
import SwiftUI

/// The days as a field, one reed for each, as tall as the words said that day.
/// A finger or a pointer that moves along it is a hand in the grass: the reeds
/// give way, and `day` is the one under it. When the hand is gone no day is
/// read out, and today stands in full ink.
struct DayField: View {
    let words: [Int]
    /// How deep each of them bends (`YearDay.winds`). Without it they stand.
    var winds: [Double] = []
    @Binding var day: Int?

    /// A reed at the end of the field leans out of it.
    var sides = 20.0
    /// The reed in full ink while no hand is there. Without it that is the last
    /// one, today.
    var resting: Int?
    /// A part of the words of each reed. The field then stands in water: what is
    /// said is above it, and the part lies in its reflection.
    var below: [Int]?

    @State private var reeds = DayReeds()
    /// Where the hand is. A new place is a new picture.
    @State private var hand: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        GeometryReader { place in
            FieldSurface(ink: Bauspiel.Palette.ink, sides: sides) {
                reeds.isStill ? 0 : 60
            } picture: { [words, winds, below, day, resting, hand, sides, still] width, height, time in
                reeds.move(words, winds, below: below, beyond: sides, width: width, height: height, at: time, still: still)
                return reeds.drawing(readingOut: hand == nil ? day ?? resting ?? words.indices.last : day)
            }
            .padding(.horizontal, -sides)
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
    /// The part that lies in the water.
    private var part: ReedField?
    private var words: [Int] = []
    private var winds: [Double] = []
    private var below: [Int]?
    private var last: TimeInterval?

    var isStill: Bool { (field?.isStill ?? false) && (part?.isStill ?? true) }

    func drawing(readingOut day: Int?) -> (any ReedDrawing)? {
        field?.chosen = day
        part?.chosen = day
        guard let field, let part else { return field }
        return Pond(field: field, part: part)
    }

    func move(
        _ days: [Int], _ bends: [Double], below share: [Int]?, beyond: Double, width: Double, height: Double,
        at time: TimeInterval, still: Bool
    ) {
        guard width > 0, height > 0, !days.isEmpty else { return }
        // The water lies in the middle, so both sides of it have one measure.
        let tall = share == nil ? height : height / 2
        if field?.width != width || field?.height != tall || days != words || bends != winds || share != below {
            let isGrown = field?.grown == 1
            field = .planted(days: days, winds: bends, width: width, height: tall, beyond: beyond)
            part = share.map {
                .planted(days: $0, winds: bends, best: days.max(), width: width, height: tall, beyond: beyond)
            }
            // Another width is not another spring.
            if still || isGrown { stand() }
            (words, winds, below) = (days, bends, share)
        }
        if !still {
            let seconds = max(0, time - (last ?? time))
            field?.step(seconds, level: 0)
            part?.step(seconds, level: 0)
        }
        last = isStill ? nil : time
    }

    private func stand() {
        field?.stand(level: 0, phase: .listening)
        part?.stand(level: 0, phase: .listening)
    }

    /// The water moves with the reeds, so a hand reaches both.
    func brush(at x: CGFloat, speed: Double) {
        field?.brush(at: x, speed: speed)
        part?.brush(at: x, speed: speed)
    }
}

/// Reeds at the water: all of the words above it, pale in the reflection, and in
/// the reflection the part of them that somebody asks about.
private struct Pond: ReedDrawing {
    let field: ReedField
    let part: ReedField

    func draw(in context: CGContext, paint: ReedField.Paint) {
        let water = field.height
        context.setFillColor(paint.ink.copy(alpha: 0.22) ?? paint.ink)
        context.fill(CGRect(x: 0, y: water - 0.5, width: field.width, height: 1))
        // The foot of a reed is round and reaches over the water. Both sides end
        // at it, or each reed would have a dark knot where they meet.
        let air = CGRect(x: -field.width, y: -water, width: field.width * 3, height: water * 2)
        context.saveGState()
        context.clip(to: air)
        field.draw(in: context, paint: paint)
        context.restoreGState()
        context.saveGState()
        context.translateBy(x: 0, y: water * 2)
        context.scaleBy(x: 1, y: -1)
        context.clip(to: air)
        context.saveGState()
        context.setAlpha(0.28)
        field.draw(in: context, paint: paint)
        context.restoreGState()
        part.draw(in: context, paint: paint)
        context.restoreGState()
    }
}
