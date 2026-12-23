import DictationCore
import SwiftUI

/// The line of a dictation that can be listened along, on Mac and iPhone: a
/// press or a drag plays from there, what was heard is dark, and a gust goes
/// through the reeds at the place that is heard. It takes any width and any
/// height, and knows nothing of the page around it: the sound is given to it,
/// and it asks for a place in it. For the keyboard and for VoiceOver there has
/// to be a Play button beside it.
struct LinePlayer: View {
    let id: UUID
    let file: URL
    var height = 28.0
    /// Points between two reeds. They stand as far apart as the width lets them.
    var gap: ClosedRange<Double> = 3...4.5
    var thickness = ReedLine.thickness
    /// The line goes from one end of its row to the other, however short the
    /// sound is: each reed is a shorter moment then.
    var fills = false
    /// The dictation was made a moment ago: its line grows.
    var isNew = false
    var isPlaying = false
    /// Places that were flagged, 0 to 1.
    var marks: [Double] = []
    /// What the line stands on. Each mark has a little of it around itself.
    var ground = Bauspiel.Palette.page
    /// How much of the sound has been heard, 0 to 1, and `nil` while it is at
    /// rest. Asked once for every picture while it plays.
    var heard: @MainActor () -> Double? = { nil }
    /// A hand has taken hold of the line. The sound waits until `seek`.
    var hold: () -> Void = {}
    /// Where the hand is, 0 to 1, and `nil` once it has let go.
    var follow: (Double?) -> Void = { _ in }
    /// Play from here, 0 to 1.
    let seek: (Double) -> Void

    @State private var measured: [UInt8]?
    /// The sound leaves no line: a thin rule stands in its place.
    @State private var isEmpty = false
    /// Where a hand holds the line, 0 to 1. The system lets go of it too, as
    /// when a drag turns into the way back to the list.
    @GestureState private var hand: Double?
    @Environment(\.layoutDirection) private var direction
    @Environment(\.colorSchemeContrast) private var contrast

    /// The points between two of `reeds` in `room`.
    static func gap(_ reeds: Int, in room: Double, height: Double, _ range: ClosedRange<Double>) -> Double {
        let free = (room - LineView.reach(height)) / Double(max(1, reeds))
        return min(range.upperBound, max(range.lowerBound, free))
    }

    /// The fewest reeds with which a line goes from end to end of `room`.
    static func reeds(across room: Double, height: Double, _ range: ClosedRange<Double>) -> Int {
        max(ReedLine.short, Int(((room - LineView.reach(height)) / range.upperBound).rounded(.up)))
    }

    /// The place, 0 to 1, of a hand that is `x` from the left of a row of
    /// `width`, in which the line is `length` long. In Hebrew it begins at the right.
    static func share(at x: Double, of length: Double, in width: Double, isMirrored: Bool) -> Double {
        min(1, max(0, (isMirrored ? width - x : x) / max(1, length)))
    }

    private struct Ask: Equatable { let file: URL, least: Int }

    var body: some View {
        GeometryReader { place in
            let room = place.size.width
            let least = fills ? Self.reeds(across: room, height: height, gap) : ReedLine.short
            ZStack(alignment: .leading) {
                if let wind = measured ?? LineShelf.shared.known(id, atLeast: least) {
                    line(wind, room: room)
                } else if isEmpty {
                    rule(room)
                }
            }
            .frame(width: room, height: height, alignment: .leading)
            .task(id: Ask(file: file, least: least)) {
                let found = await LineShelf.shared.wind(of: id, in: file, atLeast: least)
                guard !Task.isCancelled else { return }
                withAnimation(isNew ? nil : .easeOut(duration: 0.2)) {
                    measured = found
                    isEmpty = found == nil
                }
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
        .onChange(of: hand) { before, now in
            if before == nil, now != nil { hold() }
            follow(now)
        }
    }

    private func line(_ wind: [UInt8], room: Double) -> some View {
        let line = LineView(
            wind: wind, height: height, gap: Self.gap(wind.count, in: room, height: height, gap), thickness: thickness,
            grows: isNew, isPlaying: isPlaying && hand == nil, played: { [hand] in hand ?? heard() }
        )
        let width = min(room, line.width)
        return line
            .frame(width: width)
            .modifier(held(line.length(in: width), in: width))
            .transition(.opacity)
    }

    /// Where a sound that never changes is, such as the hum of a fan.
    private func rule(_ room: Double) -> some View {
        TimelineView(.animation(paused: !isPlaying || hand != nil)) { _ in
            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(contrast == .increased ? Bauspiel.Palette.edge : Bauspiel.Palette.divider)
                    .frame(height: contrast == .increased ? 1 : 0.5)
                if let place = hand ?? heard() {
                    Capsule().fill(Bauspiel.Palette.ink).frame(width: max(2, room * min(1, max(0, place))), height: 2)
                }
            }
            .frame(width: room, height: height)
        }
        .modifier(held(room, in: room))
        .transition(.opacity)
    }

    private func held(_ length: Double, in width: Double) -> Held {
        Held(marks: LineMarks(places: marks, length: length, ground: ground), hand: $hand, seek: seek) {
            Self.share(at: $0, of: length, in: width, isMirrored: direction == .rightToLeft)
        }
    }

    /// What a hand does to it.
    private struct Held: ViewModifier {
        let marks: LineMarks
        let hand: GestureState<Double?>
        let seek: (Double) -> Void
        let share: (Double) -> Double

        func body(content: Content) -> some View {
            content
                .overlay(alignment: .leading) { marks }
                // A finger is wider than the line is tall.
                .contentShape(Rectangle().inset(by: -8))
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .updating(hand) { drag, hand, _ in hand = share(drag.location.x) }
                        .onEnded { seek(share($0.location.x)) }
                )
                .help(L10n.tr("Play this audio"))
        }
    }
}

/// The flags of a dictation on its line.
struct LineMarks: View {
    static let width = 4.0
    static let height = 18.0

    /// 0 to 1.
    let places: [Double]
    /// Points from the first reed to the last.
    let length: Double
    let ground: Color

    /// How far from the beginning of the line a mark stands. The first and the
    /// last one stay on it.
    static func start(of place: Double, on length: Double) -> Double {
        min(max(0, length - width), max(0, min(1, max(0, place)) * length - width / 2))
    }

    var body: some View {
        ZStack(alignment: .leading) {
            ForEach(Array(places.enumerated()), id: \.offset) { _, place in
                Capsule()
                    .fill(Bauspiel.Palette.ink)
                    .frame(width: Self.width, height: Self.height)
                    .padding(.horizontal, 2)
                    .background(ground, in: Capsule())
                    .padding(.leading, Self.start(of: place, on: length))
                    .padding(.horizontal, -2)
            }
        }
        .allowsHitTesting(false)
    }
}
