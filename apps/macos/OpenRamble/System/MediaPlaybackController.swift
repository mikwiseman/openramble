import AppKit
import CoreAudio
import DictationCore
import Foundation

/// Platform boundary for observing and toggling local media playback without
/// touching the network or disturbing active window focus.
public protocol MediaTransportDriving: Sendable {
    func isMediaActivelyPlaying() -> Bool
    func activePlayerCount() -> Int
    func activeOutputRoute() -> MediaOutputRoute
    func sendPause()
    func sendResume()
}

public extension MediaTransportDriving {
    func activePlayerCount() -> Int { isMediaActivelyPlaying() ? 1 : 0 }
}

/// No-op driver used in unit tests so test runs never touch the Mac's real audio playback.
public struct NoOpMediaTransportDriver: MediaTransportDriving {
    public init() {}
    public func isMediaActivelyPlaying() -> Bool { false }
    public func activeOutputRoute() -> MediaOutputRoute { .other }
    public func sendPause() {}
    public func sendResume() {}
}

/// A process Core Audio lists as playing, listening, or both.
struct AudioProcess: Equatable, Sendable {
    let bundleID: String?
    let isPlaying: Bool
    let isUsingMicrophone: Bool
}

/// Whether something the play key can pause is playing.
///
/// The key is one toggle for the whole Mac. Sent while only a call or a game
/// makes sound, it starts the music that was paused before the call. So only
/// a player counts.
///
/// A browser does not. It goes on sending silence for up to ten seconds after
/// a pause, and nothing Core Audio says tells that from a playing tab: someone
/// who pauses a video and starts to dictate would have it started again.
enum PausableMedia {
    /// Apps whose sound the play key pauses, lower-cased. Their helpers count
    /// as them: Spotify plays from one.
    private static let players: Set<String> = [
        "com.apple.music",
        "com.apple.tv",
        "com.apple.podcasts",
        "com.apple.quicktimeplayerx",
        "com.spotify.client",
        "com.tidal.desktop",
        "com.deezer.deezer-desktop",
        "com.amazon.music",
        "com.coppertino.vox",
        "ru.yandex.desktop.music",
        "org.videolan.vlc",
        "com.colliderli.iina",
        "io.mpv",
        "tv.plex.desktop",
    ]

    static func isPlaying(_ processes: [AudioProcess]) -> Bool {
        activePlayerCount(processes) > 0
    }

    static func activePlayerCount(_ processes: [AudioProcess]) -> Int {
        let inCall = Set(processes.filter(\.isUsingMicrophone).compactMap(player))
        return Set(processes.filter(\.isPlaying).compactMap(player)).subtracting(inCall).count
    }

    /// Whether something is heard, apart from music that was just paused: a
    /// player goes on sending silence for a while.
    static func isHeard(_ processes: [AudioProcess], isMusicPaused: Bool) -> Bool {
        var paused: String?
        for process in processes where process.isPlaying {
            guard isMusicPaused, let app = player(process) else { return true }
            if let paused, paused != app { return true }
            paused = app
        }
        return false
    }

    /// Protect a listener in a known calling app even with its microphone off.
    /// A browser's output alone could just as well be music or a video.
    static func isInCall(_ processes: [AudioProcess]) -> Bool {
        processes.contains { process in
            if process.isUsingMicrophone && process.bundleID != "com.apple.CoreSpeech" { return true }
            guard process.isPlaying, let id = process.bundleID else { return false }
            let app = CallDetectionPolicy.appBundleID(for: id)
            return app == "com.apple.avconferenced" || CallDetectionPolicy.dedicatedCallApps[app] != nil
        }
    }

    /// Whether a call began after the sound went down. A calling app plays its
    /// message sounds too, and one of them must not end the quiet for the rest
    /// of a take. From there on only a microphone tells.
    static func hasCallBegun(_ processes: [AudioProcess]) -> Bool {
        isInCall(processes.filter(\.isUsingMicrophone))
    }

    private static func player(_ process: AudioProcess) -> String? {
        guard let id = process.bundleID?.lowercased() else { return nil }
        return players.first { id == $0 || id.hasPrefix($0 + ".") }
    }
}

/// Strictly local CoreAudio + HID media-key driver.
/// Asks Core Audio which processes play (no TCC prompts, zero network calls)
/// and emits local media play/pause only when explicitly commanded.
public struct SystemMediaTransportDriver: MediaTransportDriving {
    /// `NX_KEYTYPE_PLAY` from `IOKit/hidsystem/ev_keymap.h`.
    private static let nxKeyTypePlay = 16

    public init() {}

    public func isMediaActivelyPlaying() -> Bool {
        activePlayerCount() > 0
    }

    public func activePlayerCount() -> Int {
        guard #available(macOS 14.2, *) else { return 0 }
        return PausableMedia.activePlayerCount(AudioInputDevices.audioProcesses())
    }

    public func activeOutputRoute() -> MediaOutputRoute {
        AudioInputDevices.defaultOutputMediaRoute()
    }

    public func sendPause() {
        postPlayPauseKey()
    }

    public func sendResume() {
        postPlayPauseKey()
    }

    private func postPlayPauseKey() {
        for keyState in [0xA, 0xB] { // keyDown (0xA), keyUp (0xB)
            let data1 = (Self.nxKeyTypePlay << 16) | (keyState << 8)
            let event = NSEvent.otherEvent(
                with: .systemDefined,
                location: .zero,
                modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(keyState << 8)),
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                subtype: 8,
                data1: data1,
                data2: -1
            )
            event?.cgEvent?.post(tap: .cghidEventTap)
        }
    }
}

/// Coordinates `MediaAutoPausePolicy` with the local media transport so OpenRamble
/// pauses active playback on dictation start and resumes ONLY what it paused.
@MainActor
public final class MediaPlaybackController {
    private let driver: any MediaTransportDriving
    private var policy: MediaAutoPausePolicy
    private var isEnabled: Bool
    nonisolated(unsafe) private var pendingResumeTask: Task<Void, Never>?
    /// A player goes on sending silence for up to ten seconds after a pause.
    /// Until that has been seen to stop, sound says nothing about whether the
    /// person pressed play again.
    private var hasFallenSilent = false
    nonisolated(unsafe) private var silenceWatch: Task<Void, Never>?

    public init(
        driver: any MediaTransportDriving = SystemMediaTransportDriver(),
        rules: MediaAutoPauseRules = MediaAutoPauseRules(),
        isEnabled: Bool = false
    ) {
        self.driver = driver
        self.policy = MediaAutoPausePolicy(rules: rules)
        self.isEnabled = isEnabled
    }

    deinit {
        pendingResumeTask?.cancel()
        silenceWatch?.cancel()
    }

    public var rules: MediaAutoPauseRules {
        get { policy.rules }
        set { policy.rules = newValue }
    }

    private var pausedOnlyPlayer = false

    /// Whether the volume controller can discount all music as a silent tail.
    /// The policy still owes a resume when the key paused one of several.
    public var didPauseMediaForCurrentSession: Bool {
        // After confirmed silence, any playing process is new sound.
        policy.didPauseMediaForCurrentSession && pausedOnlyPlayer && !hasFallenSilent
    }

    public func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        if !enabled { finishPause() }
    }

    public func handleDictationStarted() {
        // The route decides whether to start a pause. A pause already in
        // effect still needs its one resume, even if the route changed.
        pendingResumeTask?.cancel()
        pendingResumeTask = nil
        guard isEnabled, !policy.didPauseMediaForCurrentSession else { return }
        let route = driver.activeOutputRoute()
        let players = driver.activePlayerCount()
        let action = policy.onDictationStarted(
            isMediaActivelyPlaying: players > 0,
            outputRoute: route
        )
        if action == .pauseMedia {
            pausedOnlyPlayer = players == 1
            driver.sendPause()
            hasFallenSilent = false
            silenceWatch?.cancel()
            silenceWatch = Task { [weak self] in
                while !Task.isCancelled, self?.checkForSilence() == false {
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }
    }

    /// Returns whether the paused sound is known to have stopped.
    @discardableResult
    func checkForSilence() -> Bool {
        if !driver.isMediaActivelyPlaying() { hasFallenSilent = true }
        return hasFallenSilent
    }

    /// Playing by the person's own hand, after our pause took effect.
    private var isPlayingAgain: Bool {
        hasFallenSilent && driver.isMediaActivelyPlaying()
    }

    public func handleDictationEnded() {
        guard policy.didPauseMediaForCurrentSession, pendingResumeTask == nil else { return }
        let delay = policy.rules.resumeDelaySeconds
        let playing = isPlayingAgain
        guard delay > 0, policy.rules.resumeAfterDictation, !playing else {
            finishPause(playing: playing)
            return
        }
        pendingResumeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int((delay * 1_000).rounded())))
            guard !Task.isCancelled else { return }
            self?.finishPause()
        }
    }

    /// Keep the pause in the policy until the key is actually due, including
    /// when the setting is turned off or the app quits during the delay.
    private func finishPause(playing: Bool? = nil) {
        pendingResumeTask?.cancel()
        pendingResumeTask = nil
        silenceWatch?.cancel()
        silenceWatch = nil
        guard policy.didPauseMediaForCurrentSession else { return }
        let playingNow = playing ?? isPlayingAgain
        if policy.onDictationEnded(isMediaCurrentlyPlaying: playingNow) == .resumeMedia {
            driver.sendResume()
        }
    }

    func handleDictationEndedImmediatelyForTests() { finishPause() }
}
