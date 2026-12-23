import DictationCore
import Foundation

/// Consecutive paragraphs from one audio source or diarized speaker. Paragraph identity and timing stay intact.
struct TranscriptSection: Identifiable {
    private(set) var utterances: [MeetingUtterance]
    var id: UUID { utterances[0].id }
    var channel: MeetingChannel { utterances[0].channel }
    var speakerID: String? { utterances[0].speakerID }

    static func make(_ utterances: [MeetingUtterance]) -> [Self] {
        var sections: [Self] = []
        for utterance in utterances.sorted(by: { $0.start < $1.start }) {
            if let last = sections.last,
               last.channel == utterance.channel,
               last.speakerID == utterance.speakerID {
                sections[sections.count - 1].utterances.append(utterance)
            } else {
                sections.append(Self(utterances: [utterance]))
            }
        }
        return sections
    }
}

/// Only an explicit scroll or return-to-latest changes whether new text follows.
struct TranscriptFollowState {
    private(set) var followsLatest = true

    mutating func userScrolled(distanceFromBottom: CGFloat) {
        followsLatest = distanceFromBottom <= 24
    }
    mutating func returnToLatest() { followsLatest = true }
}
