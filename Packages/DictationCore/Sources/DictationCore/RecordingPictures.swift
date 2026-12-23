import Foundation

/// Which moments of a screen recording an agent should see.
///
/// Somebody shows a fault and says "this one jumps away". The words alone don't
/// tell what "this one" is, so the text for an agent gets pictures. A moment is
/// worth one where the screen, once it stands still, looks different from the
/// picture before it. Nothing here listens for words such as "here": that would
/// be a list for every language, and people point without them too.
///
/// Pure: small gray pictures and the times of the sentences go in, moments come
/// out. Reading the film is the app's part.
public enum RecordingPictures {
    /// The size and the pace of the small pictures that are compared.
    public static let width = 96
    public static let height = 54
    public static let perSecond = 4
    /// More than this no agent reads with care, and an hour of film stays small.
    public static let most = 24

    /// One picture, and the sentence it belongs to.
    public struct Moment: Equatable, Sendable {
        /// Which of the sentences, in the order they were given.
        public var sentence: Int
        /// In seconds of the film.
        public var time: TimeInterval

        public init(sentence: Int, time: TimeInterval) {
            self.sentence = sentence
            self.time = time
        }
    }

    /// A picture on the disk, for the text.
    public struct Picture: Equatable, Sendable {
        public var time: TimeInterval
        public var path: String

        public init(time: TimeInterval, path: String) {
            self.time = time
            self.path = path
        }
    }

    // The picture is compared in cells of 6 x 6 dots, so that a small button is
    // not lost in a large screen. All limits are mean differences in one cell,
    // from 0 to 255.
    private static let cell = 6
    private static let columns = width / cell
    private static let rows = height / cell
    /// Below this nothing moves: only the film's own noise.
    private static let still: Float = 1.5
    /// The page changed.
    private static let turned: Float = 6
    /// Only the pointer went somewhere. Worth a picture where a sentence ends:
    /// that is where people point.
    private static let pointed: Float = 1

    /// - Parameters:
    ///   - frames: `width` x `height` gray dots each, `perSecond` a second from
    ///     the start of the film.
    ///   - sentences: when each was said, in order. What happened between two of
    ///     them belongs to the later one.
    public static func moments(
        in frames: [[UInt8]], sentences: [ClosedRange<TimeInterval>], most: Int = most
    ) -> [Moment] {
        guard frames.count > 1, frames.allSatisfy({ $0.count == width * height }) else { return [] }
        let steps = (1..<frames.count).map { change(frames[$0 - 1], frames[$0]) }
        // A camera picture in a corner or a film on the page moves all the
        // time. It is not what changed.
        let isAlive = (0..<rows * columns).map { place in
            steps.count { $0[place] >= still } * 2 > steps.count
        }
        func largest(_ change: [Float]) -> Float {
            zip(change, isAlive).reduce(0) { $1.1 ? $0 : max($0, $1.0) }
        }
        let rests = steps.map { largest($0) < still }

        var found: [Moment] = []
        var strictness: Float = 1
        repeat {
            found = []
            var shown: [UInt8]?
            var from = 0
            for (number, sentence) in sentences.enumerated() {
                let end = min(Int((sentence.upperBound * Double(perSecond)).rounded(.up)), frames.count - 1)
                guard end > from else { continue }
                // The last frame of each stretch in which nothing moves, or the
                // end of the sentence where nothing ever rests.
                var stops = (from + 1...end).filter { rests[$0 - 1] && ($0 == end || !rests[$0]) }
                if stops.isEmpty { stops = [end] }
                for stop in stops {
                    let limit = (stop == stops.last ? pointed : turned) * strictness
                    if let shown, largest(change(shown, frames[stop])) < limit { continue }
                    shown = frames[stop]
                    found.append(Moment(sentence: number, time: Double(stop) / Double(perSecond)))
                }
                from = end
            }
            strictness *= 1.5
        } while found.count > most
        return found
    }

    /// The mean difference in each cell.
    private static func change(_ one: [UInt8], _ other: [UInt8]) -> [Float] {
        var sums = [Int](repeating: 0, count: rows * columns)
        for row in 0..<height {
            for column in 0..<width {
                let dot = row * width + column
                sums[row / cell * columns + column / cell] += abs(Int(one[dot]) - Int(other[dot]))
            }
        }
        return sums.map { Float($0) / Float(cell * cell) }
    }
}
