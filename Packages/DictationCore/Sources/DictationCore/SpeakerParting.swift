import Foundation

extension SpeakerClustering {
    /// What it costs to change the speaker, counted in words that would stand
    /// under the wrong name otherwise. People mostly take over where a sentence
    /// ends, and the voices and the words are heard by two models whose times
    /// differ a little: a change in the middle of a sentence needs more proof.
    private enum Change {
        static let afterSentence = 0.3
        static let afterComma = 1.0
        static let inSentence = 2.0
    }

    /// When each word was said, counted from the start of its paragraph, for the
    /// paragraphs in which more than one voice speaks. Only there it matters, so
    /// only these are read once more, in the pieces of the first time: cut
    /// elsewhere, some words are heard differently. `read` gets the sound of a
    /// piece and gives the words with their times.
    public static func wordTimes(
        in utterances: [MeetingUtterance],
        segments: [DiarizationSegment],
        channelsToDiarize: Set<MeetingChannel>,
        sound: [Float],
        read: @Sendable ([Float]) async -> [WordTimestamp]
    ) async -> [UUID: [WordTimestamp]] {
        var heard: [UUID: [WordTimestamp]] = [:]
        for said in utterances where channelsToDiarize.contains(said.channel) && voices(in: said, segments).count > 1 {
            let start = min(sound.count, Int(said.start * 16_000))
            let paragraph = sound[start..<max(start, min(sound.count, Int(said.end * 16_000)))]
            for piece in MeetingSegmentPolicy.pieces(of: paragraph, channel: said.channel) {
                let offset = Double(piece.lowerBound - start) / 16_000
                heard[said.id, default: []] += await read(Array(sound[piece])).map {
                    WordTimestamp(text: $0.text, start: offset + $0.start, end: offset + $0.end)
                }
            }
        }
        return heard
    }

    private static func voices(
        in said: MeetingUtterance, _ segments: [DiarizationSegment]
    ) -> [String: [DiarizationSegment]] {
        Dictionary(grouping: segments.filter { $0.end > said.start && $0.start < said.end }, by: \.speakerID)
    }

    /// Writes who said what, and parts a paragraph where somebody else takes over.
    ///
    /// A paragraph goes on until there is a pause, and in a conversation the
    /// next person often doesn't leave one. No word is changed, added or lost.
    /// The first part keeps the paragraph's identity.
    ///
    /// `heard` holds the words of a paragraph with their times, counted from its
    /// start. Without them the words share its time by their length. Channels
    /// outside `channelsToDiarize` have no speaker: in a call the microphone is
    /// the person, and only the other side is told apart.
    public static func assignSpeakers(
        to utterances: [MeetingUtterance],
        segments: [DiarizationSegment],
        channelsToDiarize: Set<MeetingChannel> = [.microphone, .system],
        heard: [UUID: [WordTimestamp]] = [:]
    ) -> [MeetingUtterance] {
        guard !segments.isEmpty else { return utterances }
        return utterances.flatMap { said -> [MeetingUtterance] in
            guard channelsToDiarize.contains(said.channel) else {
                var own = said
                own.speakerID = nil
                return [own]
            }
            return parts(of: said, segments: segments, heard: heard[said.id] ?? [])
        }
    }

    private static func parts(
        of said: MeetingUtterance, segments: [DiarizationSegment], heard: [WordTimestamp]
    ) -> [MeetingUtterance] {
        let voices = voices(in: said, segments)
        let words = WordFix.tokens(in: said.text)
        guard !words.isEmpty, voices.count > 1 else {
            var whole = said
            whole.speakerID = speaker(for: said.start..<max(said.start, said.end), in: segments)
            return [whole]
        }

        let spans = WordClock(text: said.text, stored: heard, duration: said.end - said.start).spans
            .map { said.start + $0.lowerBound..<said.start + $0.upperBound }
        let speakers = speakersOfWords(words.map(\.text), at: spans, voices: voices)
        var parts: [MeetingUtterance] = []
        var first = 0
        for next in 1...words.count where next == words.count || speakers[next] != speakers[first] {
            var part = said
            if first > 0 {
                part.id = UUID()
                part.start = spans[first].lowerBound
            }
            if next < words.count { part.end = max(part.start, spans[next - 1].upperBound) }
            part.text = String(said.text[words[first].range.lowerBound..<words[next - 1].range.upperBound])
            part.speakerID = speakers[first]
            parts.append(part)
            first = next
        }
        return parts
    }

    /// The likeliest speaker of each word, where every change has its price:
    /// one word that seems to be another's, in the middle of a sentence, is more
    /// often a mistake than a person.
    private static func speakersOfWords(
        _ words: [String], at spans: [Range<TimeInterval>], voices: [String: [DiarizationSegment]]
    ) -> [String] {
        let speakers = voices.keys.sorted()
        func share(_ speaker: String, of span: Range<TimeInterval>) -> Double {
            let together = voices[speaker, default: []].reduce(0.0) {
                $0 + max(0, min(span.upperBound, $1.end) - max(span.lowerBound, $1.start))
            }
            return min(1, together / max(0.05, span.upperBound - span.lowerBound))
        }

        var best = speakers.map { share($0, of: spans[0]) }
        var cameFrom: [[Int]] = []
        for at in 1..<words.count {
            let price = price(after: words[at - 1])
            let top = best.indices.max { best[$0] < best[$1] } ?? 0
            let from = best.indices.map { best[$0] >= best[top] - price ? $0 : top }
            best = best.indices.map { speaker in
                max(best[speaker], best[top] - price) + share(speakers[speaker], of: spans[at])
            }
            cameFrom.append(from)
        }
        var speaker = best.indices.max { best[$0] < best[$1] } ?? 0
        var way = [speaker]
        for from in cameFrom.reversed() {
            speaker = from[speaker]
            way.append(speaker)
        }
        return way.reversed().map { speakers[$0] }
    }

    private static func price(after word: String) -> Double {
        if MeetingUtteranceAssembler.endsSentence(word) { return Change.afterSentence }
        return word.hasSuffix(",") ? Change.afterComma : Change.inSentence
    }
}
