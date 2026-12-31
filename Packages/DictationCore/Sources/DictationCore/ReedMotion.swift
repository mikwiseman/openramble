import Foundation

/// When a field of reeds moves. The page tells it its size, what is happening
/// and how loud it is, and asks it for the next picture; it says whether there
/// is more to come.
///
/// The same rules as `apps/desktop/ui/field.js`: a new recording starts from
/// bare ground, a page of another size keeps the moment, and nothing runs once
/// the field is bare.
@MainActor
public final class ReedMotion {
    public private(set) var field: ReedField?
    public private(set) var phase = ReedField.Phase.resting
    /// How loud the microphone is now, 0 to 1. It is set as often as sound
    /// arrives and read once for every picture.
    public var level = 0.0
    /// How dark its lines of writing are.
    public var written = 0.1

    public let size: ReedField.Size
    /// Whether a microphone stands behind this field. Without one it is only a
    /// picture: no sun, because the sun says that the microphone is open, and a
    /// light breeze in place of a voice.
    public let hears: Bool
    /// Only the stage of a recording has a sun, and its glow needs room above
    /// the field.
    public var hasSun: Bool { size == .stage && hears }
    public var sky: Double { hasSun ? ReedField.sky : 0 }
    private let seed: UInt32
    private var last: TimeInterval?

    public init(size: ReedField.Size, seed: UInt32 = 7, hears: Bool = true) {
        self.size = size
        self.hears = hears
        self.seed = seed
    }

    /// How often the field needs another picture.
    public enum Pace: Sendable {
        case none, slow, full

        public var picturesPerSecond: Int {
            switch self {
            case .none: return 0
            case .slow: return 20
            case .full: return 60
            }
        }
    }

    /// Whether another picture would differ from the last. Lines of writing lie
    /// still, and so do bare ground and a paused field once the wind is gone.
    public var isMoving: Bool {
        guard let field else { return phase != .resting }
        switch phase {
        case .resting: return !field.isBare
        case .writing: return field.grown < 1 || field.lying < 1
        case .listening: return true
        // A page that does not record comes to rest.
        case .paused: return !field.isBreathing(phase)
        }
    }

    /// Nothing is drawn that nobody would see: while no voice is heard the reeds
    /// only breathe, too slowly to need every picture. With Reduce Motion they
    /// stand, and only a sun has something to show.
    public func pace(still: Bool = false) -> Pace {
        guard isMoving else { return .none }
        if still, field != nil { return hasSun && phase == .listening ? .slow : .none }
        return field?.isBreathing(phase) == true ? .slow : .full
    }

    /// How many of the `wanted` pictures a second a processor is asked for that
    /// needs `cost` seconds to paint one. It should have two thirds of its time
    /// for everything else, and fewer pictures move as fast.
    public nonisolated static func affordable(_ wanted: Int, at cost: TimeInterval) -> Int {
        [60, 40, 30, 20].first { $0 <= wanted && Double($0) * cost <= 1.0 / 3 } ?? min(wanted, 15)
    }

    public func turn(to next: ReedField.Phase) {
        guard next != phase else { return }
        // The last field is gone: a new recording starts from bare ground.
        if phase == .resting { clear() }
        phase = next
        if next != .listening { level = 0 }
    }

    /// Bare ground at once, for a surface that has already left the screen.
    public func clear() {
        field = nil
        last = nil
        level = 0
        phase = .resting
    }

    /// Brings the field to `time`, on a page of this many points. `still` is
    /// Reduce Motion: the reeds stand, and only the sun says how loud it is.
    public func move(width: Double, height: Double, at time: TimeInterval, still: Bool = false) {
        guard width > 0, height > 0, isMoving || field != nil else { return }
        let isNew = field == nil
        if field?.width != width || field?.height != height {
            field = field?.replanted(width: width, height: height, seed: seed)
                ?? .planted(width: width, height: height, size: size, seed: seed)
        }
        // The microphone doesn't hear yet, or no more, so the reeds grow without a sun. It comes up when it does.
        if isNew, phase != .listening { field?.setSun(down: 1) }
        field?.written = written
        if still {
            field?.stand(level: hears ? level : 0, phase: phase)
        } else {
            let wind = hears ? level : ReedField.breeze(at: field?.time ?? 0)
            field?.step(max(0, time - (last ?? time)), level: wind, phase: phase)
        }
        last = time
    }

    /// A hand moves over the reeds at `x`, `speed` points a second.
    public func brush(at x: Double, speed: Double) { field?.brush(at: x, speed: speed) }
}

extension ReedField {
    /// The field stands as this phase has it, and nothing but its own breath
    /// moves it.
    func isBreathing(_ phase: Phase) -> Bool {
        let settled = phase == .listening && down == 0 || phase == .paused && down == 1
        return settled && grown == 1 && lying == 0 && level < 0.01
            && reeds.allSatisfy { abs($0.speed) < 0.15 }
    }

    /// The loudness of a sound, from its average power: 0 is a quiet room, at
    /// -50 dBFS, and 1 a voice close to the microphone, at -15. Every platform
    /// hears by this scale, so the wind is the same everywhere.
    public static func loudness(decibels: Double) -> Double {
        decibels.isFinite ? min(1, max(0, (decibels + 50) / 35)) : 0
    }

    /// How far the highest sample of about a tenth of a second stands over the average, in
    /// decibels: in the middle of 2,028 such moments of speech.
    static let peakOverAverage = 11.4

    /// The same where only that highest sample is known.
    public static func loudness(peak: Float) -> Double {
        loudness(decibels: 20 * log10(Double(max(0, peak))) - peakOverAverage)
    }
}

/// The wind that a voice makes in the listening window. Loudness alone leaves the reeds still
/// under a whisper, and whoever whispers for the first time takes that for not being heard. So
/// a sound also counts by how far it stands over the room it is made in. A steady noise is the
/// room itself and moves nothing.
public struct ReedWind: Sendable, Equatable {
    /// Quieter than this no room is taken to be, in dBFS: some microphones send plain silence
    /// between two words, and a rustle would stand high over that.
    static let quietest = -66.0
    /// How loud a room can be before anything was heard, so that a take that begins with a
    /// voice doesn't take the voice for the room.
    static let loudestAtFirst = -48.0
    /// So many decibels over the room say nothing yet.
    static let unnoticed = 6.0
    /// And so many are as much as a whisper ever moves.
    static let clear = 21.0
    /// A voice bends the reeds further than any whisper.
    static let whisper = 0.55

    /// How loud it is while nobody speaks, in dBFS.
    private(set) var room: Double?

    public init() {}

    /// - Parameter seconds: How long this sound was, or how long ago the last one came.
    public mutating func blow(decibels: Double, for seconds: TimeInterval) -> Double {
        let loud = decibels.isFinite ? max(Self.quietest, decibels) : Self.quietest
        var room = room ?? min(loud, Self.loudestAtFirst)
        // The gaps between words say how loud the room is, and the words don't.
        room += (loud - room) * (1 - exp(-min(1, max(0, seconds)) / (loud < room ? 0.15 : 9)))
        self.room = room
        let over = (loud - room - Self.unnoticed) / (Self.clear - Self.unnoticed)
        return max(ReedField.loudness(decibels: decibels), min(1, max(0, over)) * Self.whisper)
    }

    /// The same where only the highest sample is known, as in `ReedField.loudness(peak:)`.
    public mutating func blow(peak: Float, for seconds: TimeInterval) -> Double {
        blow(decibels: 20 * log10(Double(max(0, peak))) - ReedField.peakOverAverage, for: seconds)
    }
}
