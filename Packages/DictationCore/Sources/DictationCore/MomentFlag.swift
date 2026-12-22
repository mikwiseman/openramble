import Foundation

/// A single timestamped moment flag dropped during a live recording or review.
public struct MomentFlag: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public var offsetSeconds: TimeInterval
    public var label: String?
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        offsetSeconds: TimeInterval,
        label: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.offsetSeconds = max(0, offsetSeconds)
        self.label = label?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.createdAt = createdAt
    }

    /// Normalized `0...1` position along a waveform of `totalDuration` seconds.
    public func normalizedPosition(totalDuration: TimeInterval) -> Double {
        guard totalDuration > 0 else { return 0 }
        return min(1, max(0, offsetSeconds / totalDuration))
    }

    public var formattedTimestamp: String {
        Self.formatTimestamp(offsetSeconds)
    }

    public static func formatTimestamp(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hours = total / 3_600
        let minutes = (total % 3_600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%02d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }
}

/// Chronologically ordered collection of `MomentFlag` markers with waveform
/// positioning and transcript timestamp lookup.
public struct MomentFlagTimeline: Codable, Sendable, Equatable {
    public private(set) var flags: [MomentFlag]

    public init(flags: [MomentFlag] = []) {
        self.flags = flags.sorted { lhs, rhs in
            if lhs.offsetSeconds != rhs.offsetSeconds {
                return lhs.offsetSeconds < rhs.offsetSeconds
            }
            return lhs.createdAt < rhs.createdAt
        }
    }

    @discardableResult
    public mutating func addFlag(
        at offsetSeconds: TimeInterval,
        label: String? = nil,
        createdAt: Date = Date()
    ) -> MomentFlag {
        let flag = MomentFlag(offsetSeconds: offsetSeconds, label: label, createdAt: createdAt)
        flags.append(flag)
        flags.sort { lhs, rhs in
            if lhs.offsetSeconds != rhs.offsetSeconds {
                return lhs.offsetSeconds < rhs.offsetSeconds
            }
            return lhs.createdAt < rhs.createdAt
        }
        return flag
    }

    public mutating func updateLabel(id: UUID, label: String?) {
        guard let index = flags.firstIndex(where: { $0.id == id }) else { return }
        flags[index].label = label?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    }

    public mutating func remove(id: UUID) {
        flags.removeAll { $0.id == id }
    }

    public func normalizedPositions(totalDuration: TimeInterval) -> [(flag: MomentFlag, position: Double)] {
        flags.map { ($0, $0.normalizedPosition(totalDuration: totalDuration)) }
    }

    /// Finds the utterance covering `flag.offsetSeconds`, or the nearest
    /// utterance within `toleranceSeconds`.
    public func matchingUtterance(
        for flag: MomentFlag,
        in utterances: [MeetingUtterance],
        toleranceSeconds: TimeInterval = 5.0
    ) -> MeetingUtterance? {
        guard !utterances.isEmpty else { return nil }
        let target = flag.offsetSeconds

        // 1. Direct containment match (most recent start wins on overlapping turns).
        if let containing = utterances
            .filter({ $0.start <= target && target <= $0.end })
            .max(by: { $0.start < $1.start }) {
            return containing
        }

        // 2. Nearest boundary within tolerance.
        let maxTolerance = max(0, toleranceSeconds)
        var best: (utterance: MeetingUtterance, distance: TimeInterval)? = nil
        for utterance in utterances {
            let distance: TimeInterval
            if target < utterance.start {
                distance = utterance.start - target
            } else {
                distance = target - utterance.end
            }
            guard distance <= maxTolerance else { continue }
            if best == nil || distance < best!.distance {
                best = (utterance, distance)
            }
        }
        return best?.utterance
    }
}

/// A note typed next to a recording in 0.64, when recordings had a notepad.
/// Nothing writes one now; the ones people wrote are still read and shown.
public struct ManualNoteBullet: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let text: String
    public let offsetSeconds: TimeInterval?

    public init(id: UUID = UUID(), text: String, offsetSeconds: TimeInterval? = nil) {
        self.id = id
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        self.offsetSeconds = offsetSeconds.map { max(0, $0) }
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
