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

/// One manual bullet typed by the user in the live hybrid notepad during a call.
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

/// Weaves a user's manual call bullets, timestamped moment flags, and speaker
/// turns into a single coherent note where **manual bullets always anchor the output**.
public enum HybridMeetingNotesBlender {
    public struct BlendedSection: Sendable, Equatable {
        public let anchorNote: String
        public let offsetSeconds: TimeInterval?
        public let linkedFlags: [MomentFlag]
        public let supportingTurns: [MeetingUtterance]

        public init(
            anchorNote: String,
            offsetSeconds: TimeInterval?,
            linkedFlags: [MomentFlag],
            supportingTurns: [MeetingUtterance]
        ) {
            self.anchorNote = anchorNote
            self.offsetSeconds = offsetSeconds
            self.linkedFlags = linkedFlags
            self.supportingTurns = supportingTurns
        }
    }

    public struct BlendedNotes: Sendable, Equatable {
        public let anchoredSections: [BlendedSection]
        public let unanchoredFlags: [MomentFlag]
        public let markdown: String

        public init(
            anchoredSections: [BlendedSection],
            unanchoredFlags: [MomentFlag],
            markdown: String
        ) {
            self.anchoredSections = anchoredSections
            self.unanchoredFlags = unanchoredFlags
            self.markdown = markdown
        }
    }

    public static func blend(
        manualBullets: [ManualNoteBullet],
        flags: [MomentFlag],
        utterances: [MeetingUtterance],
        speakerNames: [String: String] = [:],
        channelNames: [MeetingChannel: String] = MeetingTranscriptFormatter.defaultNames,
        windowSeconds: TimeInterval = 30.0
    ) -> BlendedNotes {
        let timeline = MomentFlagTimeline(flags: flags)
        let sortedUtterances = utterances.sorted { $0.start < $1.start }
        let cleanBullets = manualBullets.filter { !$0.text.isEmpty }
        let effectiveWindow = max(1, windowSeconds)

        var claimedFlagIDs = Set<UUID>()
        var claimedUtteranceIDs = Set<UUID>()
        var sections: [BlendedSection] = []

        for bullet in cleanBullets {
            var linkedFlags: [MomentFlag] = []
            var supportingTurns: [MeetingUtterance] = []

            if let offset = bullet.offsetSeconds {
                let lower = max(0, offset - effectiveWindow)
                let upper = offset + effectiveWindow

                for flag in timeline.flags where !claimedFlagIDs.contains(flag.id) {
                    if flag.offsetSeconds >= lower && flag.offsetSeconds <= upper {
                        linkedFlags.append(flag)
                        claimedFlagIDs.insert(flag.id)
                    }
                }
                for utterance in sortedUtterances where !claimedUtteranceIDs.contains(utterance.id) {
                    let overlapsWindow = utterance.end >= lower && utterance.start <= upper
                    if overlapsWindow {
                        supportingTurns.append(utterance)
                        claimedUtteranceIDs.insert(utterance.id)
                    }
                }
            } else {
                // Lexical anchor match for untimestamped manual notes.
                let queryTokens = lexicalTokens(bullet.text)
                if !queryTokens.isEmpty {
                    let ranked = sortedUtterances
                        .filter { !claimedUtteranceIDs.contains($0.id) }
                        .compactMap { utterance -> (MeetingUtterance, Double)? in
                            let turnTokens = lexicalTokens(utterance.text)
                            let overlap = queryTokens.intersection(turnTokens).count
                            guard overlap > 0 else { return nil }
                            let score = Double(overlap) / Double(max(1, queryTokens.count))
                            return (utterance, score)
                        }
                        .sorted { $0.1 > $1.1 }

                    for match in ranked.prefix(2) {
                        supportingTurns.append(match.0)
                        claimedUtteranceIDs.insert(match.0.id)
                        for flag in timeline.flags where !claimedFlagIDs.contains(flag.id) {
                            if flag.offsetSeconds >= match.0.start - 5 && flag.offsetSeconds <= match.0.end + 5 {
                                linkedFlags.append(flag)
                                claimedFlagIDs.insert(flag.id)
                            }
                        }
                    }
                }
            }

            sections.append(BlendedSection(
                anchorNote: bullet.text,
                offsetSeconds: bullet.offsetSeconds,
                linkedFlags: linkedFlags,
                supportingTurns: supportingTurns
            ))
        }

        let unanchoredFlags = timeline.flags.filter { !claimedFlagIDs.contains($0.id) }
        let markdown = renderMarkdown(
            sections: sections,
            unanchoredFlags: unanchoredFlags,
            timeline: timeline,
            utterances: sortedUtterances,
            speakerNames: speakerNames,
            channelNames: channelNames
        )
        return BlendedNotes(
            anchoredSections: sections,
            unanchoredFlags: unanchoredFlags,
            markdown: markdown
        )
    }

    private static func renderMarkdown(
        sections: [BlendedSection],
        unanchoredFlags: [MomentFlag],
        timeline: MomentFlagTimeline,
        utterances: [MeetingUtterance],
        speakerNames: [String: String],
        channelNames: [MeetingChannel: String]
    ) -> String {
        var lines: [String] = []

        if !sections.isEmpty {
            lines.append("## Notes")
            lines.append("")
            for section in sections {
                if let offset = section.offsetSeconds {
                    lines.append("- **\(section.anchorNote)** `[\(MomentFlag.formatTimestamp(offset))]`")
                } else {
                    lines.append("- **\(section.anchorNote)**")
                }
                for flag in section.linkedFlags {
                    let label = flag.label ?? "Flagged moment"
                    lines.append("  - Flag `[\(flag.formattedTimestamp)]`: \(label)")
                }
                for turn in section.supportingTurns {
                    let speaker = displaySpeaker(for: turn, speakerNames: speakerNames, channelNames: channelNames)
                    lines.append("  - **\(speaker)** `[\(MomentFlag.formatTimestamp(turn.start))]`: \(turn.text)")
                }
            }
        }

        if !unanchoredFlags.isEmpty {
            if !lines.isEmpty { lines.append("") }
            lines.append("## Flagged Moments")
            lines.append("")
            for flag in unanchoredFlags {
                let label = flag.label ?? "Moment"
                if let matched = timeline.matchingUtterance(for: flag, in: utterances) {
                    let speaker = displaySpeaker(for: matched, speakerNames: speakerNames, channelNames: channelNames)
                    lines.append("- `[\(flag.formattedTimestamp)]` **\(label)** — **\(speaker):** \(matched.text)")
                } else {
                    lines.append("- `[\(flag.formattedTimestamp)]` **\(label)**")
                }
            }
        }

        return lines.joined(separator: "\n")
    }

    private static func displaySpeaker(
        for utterance: MeetingUtterance,
        speakerNames: [String: String],
        channelNames: [MeetingChannel: String]
    ) -> String {
        if let speakerID = utterance.speakerID {
            if let mapped = speakerNames[speakerID]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !mapped.isEmpty {
                return mapped
            }
            return speakerID
        }
        return channelNames[utterance.channel] ?? (utterance.channel == .microphone ? "You" : "Others")
    }

    private static func lexicalTokens(_ text: String) -> Set<String> {
        let stopWords: Set<String> = [
            "the", "and", "for", "with", "that", "this", "from", "into", "about",
            "check", "note", "bug", "что", "это", "как", "для", "при", "или",
        ]
        let pieces = text.lowercased().split { !$0.isLetter && !$0.isNumber }
        return Set(pieces.map(String.init).filter { $0.count >= 3 && !stopWords.contains($0) })
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
