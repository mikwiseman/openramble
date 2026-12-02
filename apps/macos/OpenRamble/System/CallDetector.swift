import AppKit
import Foundation

/// Inputs to the local botless call detector on a single poll tick.
public struct CallDetectionSignal: Sendable, Equatable {
    public var microphoneActive: Bool
    public var runningBundleIDs: Set<String>
    public var frontmostBundleID: String?
    public var openRambleBusy: Bool

    public init(
        microphoneActive: Bool,
        runningBundleIDs: Set<String>,
        frontmostBundleID: String? = nil,
        openRambleBusy: Bool = false
    ) {
        self.microphoneActive = microphoneActive
        self.runningBundleIDs = runningBundleIDs
        self.frontmostBundleID = frontmostBundleID
        self.openRambleBusy = openRambleBusy
    }
}

/// Output transition from `CallDetectionPolicy.evaluate(_:)`.
public enum CallDetectionEvent: Sendable, Equatable {
    case none
    /// Present the unobtrusive "Record locally?" banner. `appName` is non-nil
    /// when a dedicated conferencing app (e.g. Zoom, Teams, FaceTime) is running.
    case present(appName: String?)
    case dismiss
}

/// Pure, deterministic state machine for opt-in botless call detection.
///
/// Requires sustained microphone activity alongside a known calling app or
/// browser while OpenRamble itself is idle. Once dismissed or once recording
/// starts, stays quiet until the microphone stops so it never nags twice for
/// the same call.
public struct CallDetectionPolicy: Sendable {
    public static let dedicatedCallApps: [String: String] = [
        "us.zoom.xos": "Zoom",
        "com.microsoft.teams2": "Teams",
        "com.microsoft.teams": "Teams",
        "com.tinyspeck.slackmacgap": "Slack",
        "com.apple.FaceTime": "FaceTime",
        "ru.keepcoder.Telegram": "Telegram",
        "org.telegram.desktop": "Telegram",
        "com.hnc.Discord": "Discord",
        "com.cisco.webexmeetingsapp": "Webex",
        "com.webex.meetingmanager": "Webex",
        "net.whatsapp.WhatsApp": "WhatsApp",
        "com.loom.desktop": "Loom",
        "app.around.desktop": "Around",
    ]

    public static let browserBundleIDs: Set<String> = [
        "com.apple.Safari",
        "com.google.Chrome",
        "company.thebrowser.Browser",
        "com.brave.Browser",
        "org.mozilla.firefox",
        "com.microsoft.edgemac",
        "app.zen-browser.zen",
        "com.vivaldi.Vivaldi",
    ]

    public let requiredConsecutiveTicks: Int
    private var activeTicks = 0
    private(set) var isPresented = false
    private var snoozedUntilSilence = false

    public init(requiredConsecutiveTicks: Int = 2) {
        self.requiredConsecutiveTicks = max(1, requiredConsecutiveTicks)
    }

    public mutating func evaluate(_ signal: CallDetectionSignal) -> CallDetectionEvent {
        if signal.openRambleBusy {
            activeTicks = 0
            snoozedUntilSilence = true
            if isPresented {
                isPresented = false
                return .dismiss
            }
            return .none
        }

        guard signal.microphoneActive else {
            activeTicks = 0
            snoozedUntilSilence = false
            if isPresented {
                isPresented = false
                return .dismiss
            }
            return .none
        }

        guard !snoozedUntilSilence, !isPresented else {
            return .none
        }

        guard let match = Self.matchCallSource(
            runningBundleIDs: signal.runningBundleIDs,
            frontmostBundleID: signal.frontmostBundleID
        ) else {
            activeTicks = 0
            return .none
        }

        activeTicks += 1
        guard activeTicks >= requiredConsecutiveTicks else {
            return .none
        }

        isPresented = true
        return .present(appName: match.appName)
    }

    public mutating func snooze() {
        isPresented = false
        snoozedUntilSilence = true
        activeTicks = 0
    }

    public mutating func reset() {
        activeTicks = 0
        isPresented = false
        snoozedUntilSilence = false
    }

    private struct Match {
        let appName: String?
    }

    private static func matchCallSource(
        runningBundleIDs: Set<String>,
        frontmostBundleID: String?
    ) -> Match? {
        if let frontmostBundleID, let name = dedicatedCallApps[frontmostBundleID] {
            return Match(appName: name)
        }
        let runningDedicated = runningBundleIDs
            .compactMap { id -> (String, String)? in
                guard let name = dedicatedCallApps[id] else { return nil }
                return (id, name)
            }
            .sorted { $0.0 < $1.0 }
        if let first = runningDedicated.first {
            return Match(appName: first.1)
        }
        if !runningBundleIDs.isDisjoint(with: browserBundleIDs) {
            return Match(appName: nil)
        }
        return nil
    }
}

/// Watches locally for active conferencing calls when the user opts in.
///
/// Zero bots, zero calendar access, zero audio captured until the user clicks
/// Record. When disabled (the default), no timer exists at all.
@MainActor
final class CallDetector {
    private let pollInterval: TimeInterval
    private let autoDismissDelay: Duration
    private var policy = CallDetectionPolicy()
    nonisolated(unsafe) private var timer: Timer?
    private var autoDismissTask: Task<Void, Never>?
    private var onPresent: ((String?) -> Void)?
    private var onDismiss: (() -> Void)?
    private var isOpenRambleBusy: (() -> Bool)?

    init(
        pollInterval: TimeInterval = 3.0,
        autoDismissDelay: Duration = .seconds(20)
    ) {
        self.pollInterval = pollInterval
        self.autoDismissDelay = autoDismissDelay
    }

    deinit {
        timer?.invalidate()
    }

    var isRunning: Bool { timer != nil }

    func start(
        isOpenRambleBusy: @escaping () -> Bool,
        onPresent: @escaping (String?) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        stop()
        self.isOpenRambleBusy = isOpenRambleBusy
        self.onPresent = onPresent
        self.onDismiss = onDismiss
        policy.reset()
        timer = Timer.scheduledTimer(withTimeInterval: pollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tick()
            }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        autoDismissTask?.cancel()
        autoDismissTask = nil
        let wasPresented = policy.isPresented
        policy.reset()
        if wasPresented {
            onDismiss?()
        }
    }

    func dismissCurrentCall() {
        autoDismissTask?.cancel()
        autoDismissTask = nil
        policy.snooze()
        onDismiss?()
    }

    private func tick() {
        let busy = isOpenRambleBusy?() ?? false
        let runningApps = NSWorkspace.shared.runningApplications
        let runningIDs = Set(runningApps.compactMap(\.bundleIdentifier))
        let frontmostID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let micActive = busy ? false : AudioInputDevices.isAnyMicrophoneActive()
        let event = policy.evaluate(
            CallDetectionSignal(
                microphoneActive: micActive,
                runningBundleIDs: runningIDs,
                frontmostBundleID: frontmostID,
                openRambleBusy: busy
            )
        )
        switch event {
        case .none:
            break
        case let .present(appName):
            onPresent?(appName)
            scheduleAutoDismiss()
        case .dismiss:
            autoDismissTask?.cancel()
            autoDismissTask = nil
            onDismiss?()
        }
    }

    private func scheduleAutoDismiss() {
        autoDismissTask?.cancel()
        let delay = autoDismissDelay
        autoDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.dismissCurrentCall()
        }
    }
}
