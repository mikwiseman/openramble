/// Whose text an English take gets where the camera saw a mouth and somebody else
/// is heard, too: the second recognizer's, read with Voice Lock and that mouth.
///
/// Counted once on 23 people and once on 75 others in English meetings. The text
/// stands as it is, and nobody holds it against another one. Only the guard
/// (`EnglishMouthGuard`) is asked first, whether the mouth is that of the voice.
enum EnglishEyesRule {
    /// In steps of 80 ms: with less of a face there is no mouth.
    static let minimumFaceSteps = 13

    /// Below this the mouth is somebody else's, and nothing it says counts. Between
    /// here and the guard's own border nobody can tell, most often because the
    /// person says nothing: then it may only say that he is silent.
    ///
    /// Chosen after the count, on people used already, as `EnglishEyesAnswer.rescue`.
    static let refused: Float = -0.5

    /// Nobody speaks faster. More words than that are the recognizer's own.
    static let wordsPerSecond = 8.0

    enum Belief: Equatable { case believed, unsure, refused }

    enum Choice: Equatable {
        case eyes, lips, silent
        /// The second one's text with the Lock and without the mouth.
        case voice
        /// As if there were no camera.
        case today
    }

    static func belief(_ score: Float, border: Float) -> Belief {
        score >= border ? .believed : score >= refused ? .unsure : .refused
    }

    /// What stands. `lips` is what the first recognizer makes of the same mouth, and
    /// nothing where it wasn't asked: two have to say that he is silent.
    static func choose(_ belief: Belief, eyes: String, lips: String?, seconds: Double) -> Choice {
        if !TaughtEnglish.hasWords(eyes), let lips, !TaughtEnglish.hasWords(lips) { return .silent }
        guard belief == .believed else { return .today }
        return says(eyes, seconds: seconds) ? .eyes : lips.map { says($0, seconds: seconds) } == true ? .lips : .today
    }

    /// Whether anybody could have said that in so many seconds.
    static func says(_ text: String, seconds: Double) -> Bool {
        TaughtEnglish.hasWords(text) && !runaway(text, seconds: seconds) && !loops(text)
    }

    static func runaway(_ text: String, seconds: Double) -> Bool {
        Double(TaughtEnglish.keys(of: text).count) > wordsPerSecond * max(0, seconds)
    }

    /// Whether a text says the same few words again and again.
    static func loops(_ text: String) -> Bool {
        let words = TaughtEnglish.keys(of: text)
        guard words.count >= 12 else { return false }
        for (word, places) in Dictionary(grouping: words.indices, by: { words[$0] }) where places.count * 5 > words.count * 2 {
            // "No eggs, no milk, no sugar": in a list something new comes after it each time.
            let after = places.filter { $0 + 1 < words.count }.map { words[$0 + 1] }
            let different = Set(after).subtracting([word])
            guard different.count * 2 <= after.count else { continue }
            // In "zero zero one, zero zero two..." each pair still leads to a new item.
            let paired = places.count == 2 * different.count && places.last != words.count - 1
                && after.enumerated().allSatisfy { ($0.element == word) == $0.offset.isMultiple(of: 2) }
            if !paired { return true }
        }
        if goesInCircles(words) { return true }
        guard words.count >= 24 else { return false }
        var kept: [[Unicode.Scalar]] = []
        for word in words where !CleanVerbatim.hesitationSounds.contains(String(String.UnicodeScalarView(word))) {
            kept.append(word)
            for length in 1...3 where kept.count >= length * 2 {
                if kept.suffix(length).elementsEqual(kept.dropLast(length).suffix(length)) {
                    kept.removeLast(length)
                    break
                }
            }
        }
        return kept.count * 2 < words.count
    }

    /// Whether four to twelve words come five times in a row.
    private static func goesInCircles(_ words: [[Unicode.Scalar]]) -> Bool {
        (4...12).contains { length in
            var same = 0
            for place in words.indices.dropFirst(length) {
                same = words[place] == words[place - length] ? same + 1 : 0
                if same >= 4 * length { return true }
            }
            return false
        }
    }
}
