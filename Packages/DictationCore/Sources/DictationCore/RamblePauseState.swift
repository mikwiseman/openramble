import Foundation

/// One paused interval inside an active ramble session.
public struct PauseSpan: Codable, Sendable, Equatable {
    public var start: Date
    public var end: Date?

    public init(start: Date, end: Date? = nil) {
        self.start = start
        self.end = end
    }

    public func duration(asOf now: Date) -> TimeInterval {
        let effectiveEnd = end ?? now
        return max(0, effectiveEnd.timeIntervalSince(start))
    }
}

/// What the Spacebar should do while a ramble is active.
public enum SpacebarInterceptionDecision: Sendable, Equatable {
    case pauseRecording
    case resumeRecording
    case passThrough
}

/// Recoverable snapshot captured when a user cancels an active ramble (e.g. accidental Esc).
public struct CanceledDraftSnapshot: Sendable, Equatable {
    public let id: UUID
    public let canceledAt: Date
    public let activeSpeechDuration: TimeInterval
    public let pauseCount: Int
    public let audioURL: URL?
    public let partialTranscript: String?
    public let targetBundleIdentifier: String?

    public init(
        id: UUID,
        canceledAt: Date,
        activeSpeechDuration: TimeInterval,
        pauseCount: Int,
        audioURL: URL? = nil,
        partialTranscript: String? = nil,
        targetBundleIdentifier: String? = nil
    ) {
        self.id = id
        self.canceledAt = canceledAt
        self.activeSpeechDuration = activeSpeechDuration
        self.pauseCount = pauseCount
        self.audioURL = audioURL
        self.partialTranscript = partialTranscript
        self.targetBundleIdentifier = targetBundleIdentifier
    }
}

/// Pure pause/resume state machine for long-form rambles.
///
/// Tracks active speech time excluding paused spans, decides Spacebar
/// pause/resume interception in hands-free mode, and gives back what an Esc
/// cancels, so an accidental cancel never destroys a long take.
public struct RamblePauseState: Sendable, Equatable {
    public enum Phase: String, Codable, Sendable, Equatable {
        case idle
        case recording
        case paused
        case finished
        case canceled
    }

    public private(set) var sessionID: UUID
    public private(set) var phase: Phase
    public private(set) var startedAt: Date?
    public private(set) var endedAt: Date?
    public private(set) var pauseSpans: [PauseSpan]

    public init() {
        self.sessionID = UUID()
        self.phase = .idle
        self.startedAt = nil
        self.endedAt = nil
        self.pauseSpans = []
    }

    public var isPaused: Bool { phase == .paused }
    public var isActive: Bool { phase == .recording || phase == .paused }

    public mutating func start(sessionID: UUID = UUID(), at now: Date) {
        self.sessionID = sessionID
        self.phase = .recording
        self.startedAt = now
        self.endedAt = nil
        self.pauseSpans = []
    }

    @discardableResult
    public mutating func pause(at now: Date) -> Bool {
        guard phase == .recording else { return false }
        phase = .paused
        pauseSpans.append(PauseSpan(start: now, end: nil))
        return true
    }

    @discardableResult
    public mutating func resume(at now: Date) -> Bool {
        guard phase == .paused else { return false }
        closeOpenPauseSpan(at: now)
        phase = .recording
        return true
    }

    @discardableResult
    public mutating func finish(at now: Date) -> TimeInterval {
        guard isActive else { return activeSpeechDuration(asOf: now) }
        closeOpenPauseSpan(at: now)
        endedAt = now
        phase = .finished
        return activeSpeechDuration(asOf: now)
    }

    /// Cancels the active session and returns a recoverable snapshot if any speech,
    /// audio URL, or partial transcript existed.
    @discardableResult
    public mutating func cancel(
        at now: Date,
        audioURL: URL? = nil,
        partialTranscript: String? = nil,
        targetBundleIdentifier: String? = nil
    ) -> CanceledDraftSnapshot? {
        guard isActive else { return nil }
        closeOpenPauseSpan(at: now)
        endedAt = now
        let speechDuration = activeSpeechDuration(asOf: now)
        let trimmedTranscript = partialTranscript?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasContent = speechDuration > 0
            || audioURL != nil
            || (trimmedTranscript?.isEmpty == false)
        phase = .canceled

        guard hasContent else { return nil }
        return CanceledDraftSnapshot(
            id: sessionID,
            canceledAt: now,
            activeSpeechDuration: speechDuration,
            pauseCount: pauseSpans.count,
            audioURL: audioURL,
            partialTranscript: trimmedTranscript?.isEmpty == true ? nil : trimmedTranscript,
            targetBundleIdentifier: targetBundleIdentifier
        )
    }

    public func totalPausedDuration(asOf now: Date) -> TimeInterval {
        let reference = endedAt ?? now
        return pauseSpans.reduce(0) { total, span in
            total + span.duration(asOf: reference)
        }
    }

    public func activeSpeechDuration(asOf now: Date) -> TimeInterval {
        guard let startedAt else { return 0 }
        let reference = endedAt ?? now
        let elapsed = max(0, reference.timeIntervalSince(startedAt))
        let paused = totalPausedDuration(asOf: reference)
        return max(0, elapsed - paused)
    }

    public func spacebarDecision(
        isHandsFreeMode: Bool,
        interceptSpacebar: Bool = true
    ) -> SpacebarInterceptionDecision {
        guard isHandsFreeMode, interceptSpacebar else { return .passThrough }
        switch phase {
        case .recording:
            return .pauseRecording
        case .paused:
            return .resumeRecording
        case .idle, .finished, .canceled:
            return .passThrough
        }
    }

    private mutating func closeOpenPauseSpan(at now: Date) {
        guard let lastIndex = pauseSpans.indices.last, pauseSpans[lastIndex].end == nil else {
            return
        }
        let clampedEnd = max(pauseSpans[lastIndex].start, now)
        pauseSpans[lastIndex].end = clampedEnd
    }
}
