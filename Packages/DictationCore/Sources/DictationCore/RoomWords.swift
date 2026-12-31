/// Words that the model made out of a quiet room.
///
/// A meeting is listened to for as long as it lasts, also while nobody talks.
/// Out of such a stretch the model now and then writes a whole sentence, often
/// in a language that nobody speaks. It is less sure of it than of anything a
/// person said, however quiet and far away.
public enum RoomWords {
    /// Mean certainty of the words, each as sure as its least certain piece.
    /// Six invented sentences reached 0.70 at most, 303 pieces of quiet speech
    /// in English and Russian never less than 0.79.
    static let sure = 0.75

    /// Whether it is worth asking how sure the model was: four words or more,
    /// out of a sound with less than half a second as loud as a voice close by.
    /// Of a short "That's it." it is often no surer than of nothing.
    public static func mayBe(_ text: String, of samples: [Float]) -> Bool {
        guard text.split(whereSeparator: \.isWhitespace).count >= 4 else { return false }
        let loud = MeetingSegmentPolicy.Parameters.meeting.speech.speechPeak, block = 1_600
        var blocks = 0
        for start in stride(from: 0, to: samples.count, by: block)
        where samples[start..<min(start + block, samples.count)].contains(where: { abs($0) >= loud }) {
            blocks += 1
            if blocks == 5 { return false }
        }
        return true
    }

    /// Whether nobody said these words. Words without a certainty stay.
    public static func made(_ words: [ASRResult.Word]) -> Bool {
        let certainties = words.compactMap(\.confidence)
        guard !words.isEmpty, certainties.count == words.count else { return false }
        return certainties.reduce(0, +) / Double(words.count) < sure
    }
}
