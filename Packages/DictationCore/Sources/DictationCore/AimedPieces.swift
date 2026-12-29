import Foundation

/// A long take, aimed piece by piece while it grows.
///
/// The network that aims a MacBook's three microphones hears half a minute at
/// most. Up to there a take is aimed as a whole when it is over. A longer one is
/// aimed on its way, a piece at every pause in which one leaves for the
/// recognizers and one where nobody has paused for a while (`places`), each
/// with some of the sound before it. Then the network knows who is in front of
/// the laptop even where the person only thinks.
///
/// What was aimed once stays as it is: somebody has read it already.
///
/// Pure: the sound and the network come in, the take as it is read goes out.
public struct AimedPieces: Sendable {
    /// A piece, where it lies in the take, and what the network thinks of its window.
    public struct Piece: Sendable, Equatable {
        public let range: Range<Int>
        public let sound: [Float]
        public let signs: AimSigns?
    }

    /// The aimed sound of a window of the take, as long as the window.
    public typealias Aim = (_ window: Range<Int>) -> (sound: [Float], signs: AimSigns?)?

    /// So much can be aimed at once.
    public static let longest = Int(ThreeMicSettings.maxOfflineSeconds) * 16_000
    /// So much of the sound before a piece is heard with it. On 13 practice rambles
    /// beside louder colleagues, with a piece at least every 12 s, that was no worse
    /// than all the network can hear with one every 25 s (16.5 and 21.0 wrong words
    /// of 100, 54.4 without aiming), and less is left to do when the key goes up.
    public static let before = 8 * 16_000
    /// So long is a take held in memory (`RecordingPCMBuffer`). Of a longer one only
    /// the last pieces are kept here, too.
    static let mostHeld = 5 * 60 * 16_000
    /// No piece is made louder or softer by more than 12 dB.
    static let mostCorrected: Float = 4

    /// Where a piece ends in which nobody pauses.
    public static var places: QuietestPlace { QuietestPlace(longest: 12 * 16_000, reach: 6 * 16_000) }

    /// What was aimed so far, in its order.
    public private(set) var pieces: [Piece] = []
    /// Up to here everything has left, aimed or not.
    public private(set) var end: Int
    /// The first moment that can be aimed. What one microphone heard before the
    /// others began stays as it is.
    private let begin: Int

    public init(from begin: Int = 0) { (self.begin, end) = (begin, begin) }

    /// What the network thinks of every piece. As in a take that is aimed as a whole, the
    /// first one stands for the moment before it, too, in which one microphone listened.
    public var signs: [(range: Range<Int>, signs: AimSigns)] {
        pieces.compactMap { piece in
            piece.signs.map { ((piece.range.lowerBound == begin ? 0 : piece.range.lowerBound)..<piece.range.upperBound, $0) }
        }
    }

    /// Aims what was heard since the last piece, and keeps it.
    public mutating func aim(until goal: Int, by aim: Aim) {
        guard goal > end else { return }
        pieces = aimed(from: end, until: goal, by: aim)
        end = goal
        if goal > Self.mostHeld { pieces.removeAll { $0.range.upperBound <= goal - Self.longest } }
    }

    /// The take from `start` on as it is to be read.
    ///
    /// - Parameters:
    ///   - heard: what the first microphone heard there. It stays where nothing can be aimed.
    ///   - stays: false for a pause that may not be the end of anything.
    public mutating func sound(_ heard: [Float], from start: Int, stays: Bool, by aim: Aim) -> [Float] {
        let goal = start + heard.count
        if stays { self.aim(until: goal, by: aim) }
        var sound = heard
        for piece in (stays ? pieces : aimed(from: end, until: goal, by: aim)).reversed() {
            guard piece.range.upperBound > start else { break }
            let part = piece.range.clamped(to: start..<goal)
            guard !part.isEmpty else { continue }
            let from = part.lowerBound - piece.range.lowerBound
            sound.replaceSubrange(part.lowerBound - start..<part.upperBound - start, with: piece.sound[from..<from + part.count])
        }
        return sound
    }

    /// From where on the raw sound has to be kept, when the take has `count` samples.
    public func needed(of count: Int) -> Int { count > Self.longest ? max(0, end - Self.before) : 0 }

    /// The pieces and what follows them.
    private func aimed(from start: Int, until goal: Int, by aim: Aim) -> [Piece] {
        var all = pieces, at = start
        while at < goal {
            let from = max(begin, at - Self.before)
            let window = from..<min(goal, from + Self.longest)
            let range = at..<window.upperBound
            if let new = aim(window), new.sound.count == window.count {
                let gain = Self.gain(of: new.sound, at: window, beside: all)
                all.append(Piece(range: range, sound: new.sound[(at - window.lowerBound)...].map { $0 * gain }, signs: new.signs))
            }
            at = range.upperBound
        }
        return all
    }

    /// The network makes every window as loud as the first microphone was in it, also one
    /// in which only others talk. So that the take keeps one loudness, the window is made
    /// as loud as the take is where both have the same moments. The first piece that isn't
    /// "nobody" sets it.
    private static func gain(of new: [Float], at window: Range<Int>, beside pieces: [Piece]) -> Float {
        var before: Float = 0, now: Float = 0
        for piece in pieces.drop(while: { ($0.signs?.nobody ?? 0) >= 0.5 }).reversed() {
            let shared = piece.range.clamped(to: window)
            guard !shared.isEmpty else { break }
            for sample in piece.sound[(shared.lowerBound - piece.range.lowerBound)..<(shared.upperBound - piece.range.lowerBound)] { before += sample * sample }
            for sample in new[(shared.lowerBound - window.lowerBound)..<(shared.upperBound - window.lowerBound)] { now += sample * sample }
        }
        guard before > 0, now > 0 else { return 1 }
        return min(mostCorrected, max(1 / mostCorrected, (before / now).squareRoot()))
    }
}
