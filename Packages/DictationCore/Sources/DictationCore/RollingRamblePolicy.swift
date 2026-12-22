import Foundation

/// One immutable take clip inside a rolling ramble chain.
public struct RambleSegment: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let index: Int
    public let createdAt: Date
    public let duration: TimeInterval
    public let transcript: String
    public let audioRelativePath: String?

    public init(
        id: UUID = UUID(),
        index: Int,
        createdAt: Date,
        duration: TimeInterval,
        transcript: String,
        audioRelativePath: String? = nil
    ) {
        self.id = id
        self.index = max(0, index)
        self.createdAt = createdAt
        self.duration = max(0, duration)
        self.transcript = transcript
        self.audioRelativePath = audioRelativePath
    }
}

/// How consecutive segments inside one rolling ramble join into a unified transcript.
public enum RollingRambleJoinStyle: String, Codable, Sendable, Equatable, CaseIterable {
    case space
    case paragraph
}

/// Immutable segment-grouped chain representing one continuous rolling ramble
/// identified by a single `rambleID`.
public struct RollingRambleChain: Codable, Sendable, Equatable, Identifiable {
    public let rambleID: UUID
    public var id: UUID { rambleID }
    public let segments: [RambleSegment]
    public let joinStyle: RollingRambleJoinStyle

    public init(
        rambleID: UUID = UUID(),
        segments: [RambleSegment],
        joinStyle: RollingRambleJoinStyle = .space
    ) {
        self.rambleID = rambleID
        self.segments = segments
        self.joinStyle = joinStyle
    }

    public var createdAt: Date {
        segments.first?.createdAt ?? Date(timeIntervalSince1970: 0)
    }

    public var lastUpdatedAt: Date {
        guard let last = segments.last else { return Date(timeIntervalSince1970: 0) }
        return last.createdAt.addingTimeInterval(last.duration)
    }

    public var combinedDuration: TimeInterval {
        segments.reduce(0) { $0 + $1.duration }
    }

    public var combinedTranscript: String {
        RollingRamblePolicy(joinStyle: joinStyle).joinTranscripts(segments.map(\.transcript))
    }

    /// Cumulative timeline offset in seconds at the start of `segments[index]`.
    public func segmentStartOffset(at index: Int) -> TimeInterval {
        guard index > 0 else { return 0 }
        let bounded = min(index, segments.count)
        return segments.prefix(bounded).reduce(0) { $0 + $1.duration }
    }

    /// Cumulative timeline offset in seconds for a specific segment ID.
    public func segmentStartOffset(for segmentID: UUID) -> TimeInterval? {
        guard let index = segments.firstIndex(where: { $0.id == segmentID }) else { return nil }
        return segmentStartOffset(at: index)
    }

    /// Resolves a combined chain timestamp back to its owning immutable clip
    /// and local offset inside that clip.
    public func segment(atCombinedOffset offset: TimeInterval) -> (segment: RambleSegment, localOffset: TimeInterval)? {
        guard !segments.isEmpty else { return nil }
        let clamped = max(0, offset)
        var elapsed: TimeInterval = 0
        for (idx, segment) in segments.enumerated() {
            let segmentEnd = elapsed + segment.duration
            let isLast = idx == segments.count - 1
            if clamped < segmentEnd || isLast {
                let local = min(segment.duration, max(0, clamped - elapsed))
                return (segment, local)
            }
            elapsed = segmentEnd
        }
        return nil
    }

    /// This chain with `text` as its words, when the saved take has been
    /// corrected or recognized again since the last part. Where the parts meet
    /// is no longer known then, so the first one carries them all; the times
    /// stay, and with them how long the take can be continued.
    public func holding(_ text: String) -> RollingRambleChain {
        guard text != combinedTranscript else { return self }
        return RollingRambleChain(
            rambleID: rambleID,
            segments: segments.enumerated().map { index, segment in
                RambleSegment(
                    id: segment.id,
                    index: segment.index,
                    createdAt: segment.createdAt,
                    duration: segment.duration,
                    transcript: index == 0 ? text : "",
                    audioRelativePath: segment.audioRelativePath
                )
            },
            joinStyle: joinStyle
        )
    }

    /// Returns a new immutable chain with an additional clip appended under the same `rambleID`.
    public func appending(
        segmentID: UUID = UUID(),
        createdAt: Date,
        duration: TimeInterval,
        transcript: String,
        audioRelativePath: String? = nil
    ) -> RollingRambleChain {
        let next = RambleSegment(
            id: segmentID,
            index: segments.count,
            createdAt: createdAt,
            duration: duration,
            transcript: transcript,
            audioRelativePath: audioRelativePath
        )
        return RollingRambleChain(
            rambleID: rambleID,
            segments: segments + [next],
            joinStyle: joinStyle
        )
    }
}

/// Pure policy governing rolling ramble continuation ("Continue / Append to Last Take").
public struct RollingRamblePolicy: Sendable, Equatable {
    /// Default 45-minute continuation eligibility window (2,700 seconds).
    public static let defaultContinuationWindow: TimeInterval = 45 * 60

    public let continuationWindow: TimeInterval
    public let joinStyle: RollingRambleJoinStyle

    public init(
        continuationWindow: TimeInterval = defaultContinuationWindow,
        joinStyle: RollingRambleJoinStyle = .space
    ) {
        self.continuationWindow = max(0, continuationWindow)
        self.joinStyle = joinStyle
    }

    public func canContinue(_ chain: RollingRambleChain, at now: Date) -> Bool {
        guard !chain.segments.isEmpty else { return false }
        let delta = now.timeIntervalSince(chain.lastUpdatedAt)
        return now >= chain.createdAt && delta <= continuationWindow
    }

    public func remainingContinuationWindow(for chain: RollingRambleChain, at now: Date) -> TimeInterval {
        guard !chain.segments.isEmpty else { return 0 }
        let elapsed = max(0, now.timeIntervalSince(chain.lastUpdatedAt))
        return max(0, continuationWindow - elapsed)
    }

    public func joinTranscripts(_ parts: [String]) -> String {
        let cleaned = parts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return "" }
        let separator = joinStyle == .paragraph ? "\n\n" : " "
        return cleaned.joined(separator: separator)
    }

    /// Appends to `existing` when within the continuation window (or when
    /// `forceContinue` is true), otherwise starts a fresh chain with a new `rambleID`.
    public func continueOrStart(
        existing: RollingRambleChain?,
        newSegmentID: UUID = UUID(),
        createdAt: Date,
        duration: TimeInterval,
        transcript: String,
        audioRelativePath: String? = nil,
        forceContinue: Bool = false
    ) -> (chain: RollingRambleChain, didContinue: Bool) {
        if let existing, !existing.segments.isEmpty,
           forceContinue || canContinue(existing, at: createdAt) {
            let updated = existing.appending(
                segmentID: newSegmentID,
                createdAt: createdAt,
                duration: duration,
                transcript: transcript,
                audioRelativePath: audioRelativePath
            )
            return (updated, true)
        }

        let first = RambleSegment(
            id: newSegmentID,
            index: 0,
            createdAt: createdAt,
            duration: duration,
            transcript: transcript,
            audioRelativePath: audioRelativePath
        )
        return (
            RollingRambleChain(segments: [first], joinStyle: joinStyle),
            false
        )
    }
}
