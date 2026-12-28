/// The first of up to two times the recognizer hears a dictation it isn't
/// sure of, for whoever goes on with that text at once.
public struct FirstListen: Sendable {
    /// What it heard at first. It listens again when this returns, on the same
    /// thread: whoever may spare it that can keep it a moment.
    public let heard: @Sendable (ASRResult) -> Void
    /// Whether what is written by now is enough. Asked again and again while it
    /// listens, so a lock and nothing else.
    public let isEnough: @Sendable () -> Bool

    /// Whether the other one reads the same sound, so that he can be given what
    /// the recognizer has worked out of it. He begins before he is asked then.
    public let isSameSound: Bool
    /// Where it doesn't: the recognizer has looked at the sound and writes, which
    /// leaves the graphics processor to others. The other one can begin.
    public let hasLooked: @Sendable () -> Void
    /// Only the first pass over the recording, with Lock and without hints.
    public var lockedFrames: (@Sendable (EncoderTapFrames) -> Void)?

    public init(
        isSameSound: Bool = true, heard: @escaping @Sendable (ASRResult) -> Void,
        isEnough: @escaping @Sendable () -> Bool, hasLooked: @escaping @Sendable () -> Void = {}
    ) {
        self.isSameSound = isSameSound
        self.hasLooked = hasLooked
        self.heard = heard
        self.isEnough = isEnough
    }

    /// For a reading of which nobody needs anything before it is through.
    static let alone = FirstListen(isSameSound: false, heard: { _ in }, isEnough: { false })

    /// For a reading somebody listens to who only takes its numbers.
    static let unasked = FirstListen(heard: { _ in }, isEnough: { false })

    /// Of the reading that is asked for in this task.
    @TaskLocal public static var current: FirstListen?
}
