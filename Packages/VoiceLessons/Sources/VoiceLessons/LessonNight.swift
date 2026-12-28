import Foundation

/// When Ramble learns: whether a lesson may start now, and whether a running
/// one may go on. The app reads the Mac and fills this in; nothing here does.
public struct LessonNight: Equatable, Sendable {
    /// How long nobody has spoken to Ramble or touched the Mac.
    static let quiet: TimeInterval = 10 * 60
    /// The taught version, the shipped size again, and what a lesson keeps
    /// beside it while it works.
    public static let space: Int64 = 5_000_000_000
    /// Dictations it takes the first time, and new ones for every time after.
    static let firstMinutes = 20.0
    static let moreMinutes = 10.0
    /// One lesson a night, also when the nights are not at the same hour.
    static let apart: TimeInterval = 20 * 3600

    public var isOnCharger = false
    public var isLowPower = false
    /// The Mac is so warm that macOS slows it down.
    public var isHot = false
    /// Ramble listens, writes, records or plays something.
    public var isBusy = false
    /// Another app keeps the display on: a film, a call, a talk.
    public var isWatched = false
    public var sinceDictation: TimeInterval = 0
    public var sinceTouch: TimeInterval = 0
    /// `nil` if the disk does not say.
    public var freeBytes: Int64?
    public var hasTeacher = false
    /// Minutes of the dictations that still have their sound.
    public var minutes = 0.0
    /// The minutes among them that no lesson has heard yet.
    public var newMinutes = 0.0
    /// `nil` before the first lesson.
    public var sinceLesson: TimeInterval?
    /// Minutes that the last lesson was short of. It leaves out what others
    /// say, so its own count can be too little where this one was enough.
    public var missing = 0.0

    public init() {}

    /// What a lesson waits for.
    public enum Wait: Equatable, Sendable {
        case teacher
        case minutes(have: Double, need: Double)
        case space
        case charger
        case lowPower
        /// Quiet, a cool Mac or the next night. It comes without anybody doing
        /// something for it.
        case time
    }

    /// `nil` if a lesson may start. What the person can change comes first, so
    /// the page names it. Their own click on "Learn now" does not wait for the
    /// night, and for everything else it does.
    public func wait(asked: Bool = false) -> Wait? {
        if !hasTeacher { return .teacher }
        if minutes < Self.firstMinutes { return .minutes(have: minutes, need: Self.firstMinutes) }
        let need = max(Self.moreMinutes, missing)
        if sinceLesson != nil, newMinutes < need { return .minutes(have: newMinutes, need: need) }
        if let freeBytes, freeBytes < Self.space { return .space }
        if !isOnCharger { return .charger }
        if isLowPower { return .lowPower }
        if asked { return nil }
        if let sinceLesson, sinceLesson < Self.apart { return .time }
        return isHot || isBusy || isWatched || min(sinceDictation, sinceTouch) < Self.quiet ? .time : nil
    }

    /// Whether a lesson only waits for the Mac to be left alone. Then it is
    /// worth keeping the Mac awake those few minutes: it would fall asleep
    /// first, and stay so until morning.
    public var isNear: Bool {
        var later = self
        later.isHot = false
        later.isBusy = false
        later.isWatched = false
        later.sinceDictation = Self.quiet
        later.sinceTouch = Self.quiet
        return later.wait() == nil
    }

    /// What a running lesson does.
    public enum Duty: Equatable, Sendable {
        case work
        /// Stands still, keeps what it has, and goes on afterwards.
        case rest
        /// Ends, and starts from the beginning another time.
        case end
    }

    public var duty: Duty {
        if !isOnCharger || isLowPower { return .end }
        return isBusy || isHot ? .rest : .work
    }
}
