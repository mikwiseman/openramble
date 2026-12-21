import Foundation

/// Active audio playback route used to decide whether background media should
/// pause during dictation.
public enum MediaOutputRoute: String, Codable, Sendable, Equatable, CaseIterable {
    case speakers
    case bluetooth
    case wired
    case other
}

/// Per-output auto-pause preferences.
public struct MediaAutoPauseRules: Codable, Sendable, Equatable {
    public var pauseOnSpeakers: Bool
    public var pauseOnBluetooth: Bool
    public var pauseOnWired: Bool
    public var pauseOnOther: Bool
    public var resumeAfterDictation: Bool
    public var resumeDelaySeconds: TimeInterval

    public init(
        pauseOnSpeakers: Bool = true,
        pauseOnBluetooth: Bool = true,
        pauseOnWired: Bool = false,
        pauseOnOther: Bool = false,
        resumeAfterDictation: Bool = true,
        resumeDelaySeconds: TimeInterval = 0.35
    ) {
        self.pauseOnSpeakers = pauseOnSpeakers
        self.pauseOnBluetooth = pauseOnBluetooth
        self.pauseOnWired = pauseOnWired
        self.pauseOnOther = pauseOnOther
        self.resumeAfterDictation = resumeAfterDictation
        self.resumeDelaySeconds = max(0, resumeDelaySeconds)
    }

    public func shouldPause(for route: MediaOutputRoute) -> Bool {
        switch route {
        case .speakers:
            return pauseOnSpeakers
        case .bluetooth:
            return pauseOnBluetooth
        case .wired:
            return pauseOnWired
        case .other:
            return pauseOnOther
        }
    }
}

/// Media remote command returned by `MediaAutoPausePolicy`.
public enum MediaPlaybackAction: Sendable, Equatable {
    case pauseMedia
    case resumeMedia
    case none
}

/// Pure state machine ensuring OpenRamble ONLY resumes media that it actually
/// paused at the start of the dictation session, respecting per-output rules
/// and manual user overrides during a ramble.
public struct MediaAutoPausePolicy: Sendable, Equatable {
    public var rules: MediaAutoPauseRules
    public private(set) var didPauseMediaForCurrentSession: Bool
    public private(set) var pausedAtRoute: MediaOutputRoute?
    public private(set) var userManuallyChangedMediaDuringSession: Bool

    public init(rules: MediaAutoPauseRules = MediaAutoPauseRules()) {
        self.rules = rules
        self.didPauseMediaForCurrentSession = false
        self.pausedAtRoute = nil
        self.userManuallyChangedMediaDuringSession = false
    }

    public mutating func onDictationStarted(
        isMediaActivelyPlaying: Bool,
        outputRoute: MediaOutputRoute
    ) -> MediaPlaybackAction {
        userManuallyChangedMediaDuringSession = false
        guard isMediaActivelyPlaying, rules.shouldPause(for: outputRoute) else {
            didPauseMediaForCurrentSession = false
            pausedAtRoute = nil
            return .none
        }
        didPauseMediaForCurrentSession = true
        pausedAtRoute = outputRoute
        return .pauseMedia
    }

    /// Records external playback state changes during an active dictation. If the
    /// user manually unpauses media mid-ramble, we avoid toggling it on finish.
    public mutating func onExternalMediaStateChanged(isNowPlaying: Bool) {
        guard didPauseMediaForCurrentSession else { return }
        if isNowPlaying {
            userManuallyChangedMediaDuringSession = true
        }
    }

    public mutating func onDictationEnded(isMediaCurrentlyPlaying: Bool = false) -> MediaPlaybackAction {
        let shouldResume = didPauseMediaForCurrentSession
            && rules.resumeAfterDictation
            && !userManuallyChangedMediaDuringSession
            && !isMediaCurrentlyPlaying
        reset()
        return shouldResume ? .resumeMedia : .none
    }

    public mutating func reset() {
        didPauseMediaForCurrentSession = false
        pausedAtRoute = nil
        userManuallyChangedMediaDuringSession = false
    }
}
