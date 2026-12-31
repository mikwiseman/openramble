/// Whether the words of a take stay in History instead of being typed, because
/// the take as a whole doesn't sound like the person.
///
/// Nobody is asked. With History off only their sound stays, until Ramble quits.
/// On 44 people nobody had measured before, 2 of 554 of their own takes would
/// have waited, and two thirds of the words of a stranger alone. English only: in
/// Russian it hasn't been counted yet.
public enum OtherVoice {
    /// The larger of two likenesses, of the recorded and of the cleaned take, below
    /// which it is somebody else.
    public static let leastLikeness: Float = 0.28
    /// So little voice says too little about whose it is.
    public static let fewestWords = 5

    /// The decision for one take, made on the spoken words before commands,
    /// selection edits, or snippet expansions act on them.
    public enum Outcome: Equatable, Sendable {
        case allow
        case hold
    }

    public static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).count { $0.contains { $0.isLetter || $0.isNumber } }
    }

    /// Without a number the words are typed.
    public static func waits(_ text: String, likeness: Float?) -> Bool {
        guard let likeness, likeness.isFinite, wordCount(text) >= fewestWords else { return false }
        return likeness < leastLikeness
    }

    /// Whether `spoken` is eligible to be held, before waiting for a likeness score.
    public static func mayHold(
        spoken: String,
        acceptedFromCamera: Bool = false,
        isEnglish: (String) -> Bool
    ) -> Bool {
        !acceptedFromCamera
            && wordCount(spoken) >= fewestWords
            && SecondEar.language(of: spoken, isEnglish: isEnglish) == .english
    }

    /// Decides once on the spoken words whether the finished take must wait for
    /// a click. Words actually accepted from the camera are exempt.
    public static func decide(
        spoken: String,
        likeness: Float?,
        acceptedFromCamera: Bool = false,
        isEnglish: (String) -> Bool
    ) -> Outcome {
        guard mayHold(spoken: spoken, acceptedFromCamera: acceptedFromCamera, isEnglish: isEnglish),
              waits(spoken, likeness: likeness)
        else { return .allow }
        return .hold
    }

    /// The question, asked beside the reading so that nobody waits for it.
    final class Question: Sendable {
        private let known = MeasurementBox<Float?>()
        private let asking: Task<Float?, Never>

        init(_ ask: @escaping @Sendable () async -> Float?) {
            asking = Task.detached(priority: .userInitiated) { [known] in
                let answer = await ask()
                known.set(answer)
                return answer
            }
        }

        /// At most `limit` longer: a late answer is none.
        func answer(in scope: TakeScope, upTo limit: Duration = .milliseconds(150)) async -> Float? {
            if let known = known.get() { return known }
            return await scope.checkSpeaker(upTo: limit) { [asking] in await asking.value }
        }

        deinit { asking.cancel() }
    }
}
