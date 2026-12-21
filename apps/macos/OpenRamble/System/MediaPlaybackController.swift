import AppKit
import CoreAudio
import DictationCore
import Foundation

/// Platform boundary for observing and toggling local media playback without
/// touching the network or disturbing active window focus.
public protocol MediaTransportDriving: Sendable {
    func isMediaActivelyPlaying() -> Bool
    func activeOutputRoute() -> MediaOutputRoute
    func sendPause()
    func sendResume()
}

/// No-op driver used in unit tests so test runs never touch the Mac's real audio playback.
public struct NoOpMediaTransportDriver: MediaTransportDriving {
    public init() {}
    public func isMediaActivelyPlaying() -> Bool { false }
    public func activeOutputRoute() -> MediaOutputRoute { .other }
    public func sendPause() {}
    public func sendResume() {}
}

/// Strictly local CoreAudio + HID media-key driver.
/// Queries hardware output running state via public CoreAudio APIs (no TCC prompts,
/// zero network calls) and emits local media play/pause only when explicitly commanded.
public struct SystemMediaTransportDriver: MediaTransportDriving {
    /// `NX_KEYTYPE_PLAY` from `IOKit/hidsystem/ev_keymap.h`.
    private static let nxKeyTypePlay = 16

    public init() {}

    public func isMediaActivelyPlaying() -> Bool {
        AudioInputDevices.isDefaultOutputRunning()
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
    }

    public var rules: MediaAutoPauseRules {
        get { policy.rules }
        set { policy.rules = newValue }
    }

    public var didPauseMediaForCurrentSession: Bool {
        policy.didPauseMediaForCurrentSession
    }

    public func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        if !enabled {
            pendingResumeTask?.cancel()
            pendingResumeTask = nil
            policy.reset()
        }
    }

    public func handleDictationStarted() {
        pendingResumeTask?.cancel()
        pendingResumeTask = nil
        guard isEnabled else {
            policy.reset()
            return
        }
        let playing = driver.isMediaActivelyPlaying()
        let route = driver.activeOutputRoute()
        let action = policy.onDictationStarted(
            isMediaActivelyPlaying: playing,
            outputRoute: route
        )
        if action == .pauseMedia {
            driver.sendPause()
        }
    }

    public func handleExternalMediaStateChanged(isNowPlaying: Bool) {
        policy.onExternalMediaStateChanged(isNowPlaying: isNowPlaying)
    }

    public func handleDictationEnded() {
        pendingResumeTask?.cancel()
        pendingResumeTask = nil
        guard isEnabled else {
            policy.reset()
            return
        }
        let delay = policy.rules.resumeDelaySeconds
        let currentlyPlaying = driver.isMediaActivelyPlaying()
        let action = policy.onDictationEnded(isMediaCurrentlyPlaying: currentlyPlaying)
        guard action == .resumeMedia else { return }

        if delay <= 0 {
            driver.sendResume()
            return
        }
        let driver = self.driver
        pendingResumeTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(Int((delay * 1_000).rounded())))
            guard !Task.isCancelled else { return }
            if !driver.isMediaActivelyPlaying() {
                driver.sendResume()
            }
        }
    }

    /// Synchronous test helper bypassing sleep timers when delay is 0.
    func handleDictationEndedImmediatelyForTests() {
        pendingResumeTask?.cancel()
        pendingResumeTask = nil
        guard isEnabled else {
            policy.reset()
            return
        }
        let action = policy.onDictationEnded(isMediaCurrentlyPlaying: driver.isMediaActivelyPlaying())
        if action == .resumeMedia {
            driver.sendResume()
        }
    }
}
