import DictationCore
import Foundation

/// What the list shows: everything said, or one kind of it.
///
/// Dictations and recordings were two windows with two lists, and a person
/// looking for something they said had to know which kind it was first. Here
/// they are one list by day, newest first, with one search over both.
enum LibraryScope: String, CaseIterable, Identifiable {
    case all
    case dictations
    case recordings

    var id: Self { self }

    /// Count the two stores before a search. The live row always stands apart.
    static func canChoose(_ dictations: [HistoryEntry], _ recordings: [MeetingRecordingMetadata]) -> Bool {
        !dictations.isEmpty && !recordings.isEmpty
    }

    /// Left and right are physical keys. The words follow the language.
    func moved(right: Bool, rightToLeft: Bool) -> Self {
        let words = Self.allCases
        guard let here = words.firstIndex(of: self) else { return self }
        let next = here + (right == rightToLeft ? -1 : 1)
        return words.indices.contains(next) ? words[next] : self
    }

    var title: String {
        switch self {
        case .all: return L10n.tr("All")
        case .dictations: return L10n.tr("Dictations")
        case .recordings: return L10n.tr("Recordings")
        }
    }
}

/// One thing that was said: a dictation, or a recording.
enum LibraryItem: Identifiable, Equatable {
    case dictation(HistoryEntry)
    case recording(MeetingRecordingMetadata)

    var id: UUID {
        switch self {
        case let .dictation(entry): return entry.id
        case let .recording(recording): return recording.id
        }
    }

    var date: Date {
        switch self {
        case let .dictation(entry): return entry.date
        case let .recording(recording): return recording.startedAt
        }
    }
}

enum LibraryIndex {
    /// Keep the reading position in the filtered list. Prefer the next
    /// surviving row, falling back to the row above at the end.
    static func neighbour(to removed: Set<UUID>, in order: [UUID]) -> UUID? {
        guard let index = order.firstIndex(where: removed.contains) else { return nil }
        return order[index...].first { !removed.contains($0) } ?? order[..<index].last
    }
}

extension WaitingWords {
    /// How to stop the block from coming back, for the one cause that has a
    /// lasting fix the person can make: a terminal's Secure Keyboard Entry.
    /// Said only in the window, never on the take block, where the answer
    /// that works now is all there is room for.
    var lastingFix: String? {
        guard case let .typingProtected(holder?) = cause,
              Self.terminals.contains(holder)
        else { return nil }
        return L10n.tr("To stop this, turn off Secure Keyboard Entry in %@'s menu.", holder)
    }

    /// The apps whose menu has Secure Keyboard Entry, by the name macOS shows
    /// in each of its languages.
    private static let terminals: Set<String> = [
        "Terminal", "Terminale", "Terminál", "Pääte", "Терминал", "Термінал", "Τερματικό", "המסוף",
        "الوحدة الطرفية", "टर्मिनल", "เทอร์มินัล", "ターミナル", "터미널", "终端", "終端機", "iTerm2", "iTerm",
    ]
}
