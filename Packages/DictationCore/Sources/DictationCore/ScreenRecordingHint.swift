/// One invitation after the first sound recording. Closing the app before the
/// window comes forward keeps the invitation. Closing it while reading does not.
public enum ScreenRecordingHint: String, Sendable {
    case waiting, pending, showing, done

    public var stored: String { self == .showing ? Self.done.rawValue : rawValue }

    public init(saved: String?, hasScreenOptions: Bool, recordings: [MeetingRecordingMetadata]) {
        if hasScreenOptions {
            self = .done
        } else if let saved, let previous = Self(rawValue: saved) {
            self = previous
        } else {
            // Before this hint existed, the person may already have recorded.
            let used = recordings.contains { Self.waiting.afterSaving($0) != .waiting }
            self = used ? .done : .waiting
        }
    }

    /// Only a successful save counts. A file brought in was recorded elsewhere.
    public func afterSaving(_ recording: MeetingRecordingMetadata) -> Self {
        guard !recording.isImported else { return self }
        if recording.captureKind == .screen { return .done }
        guard self == .waiting, recording.endReason == .stoppedByUser else { return self }
        return .pending
    }

    public func canShow(isIdle: Bool, inFront: Bool, hasOtherNote: Bool) -> Bool {
        (self == .pending || self == .showing) && isIdle && inFront && !hasOtherNote
    }
}
