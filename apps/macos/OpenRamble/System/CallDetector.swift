import AppKit
import Foundation

/// Inputs to the local botless call detector on a single poll tick.
public struct CallDetectionSignal: Sendable, Equatable {
    /// Only processes actually reading input, never the list of open apps.
    public let microphoneUsers: [String?]
    public let openRambleBusy: Bool
    public let unidentifiedCall: Bool

    public init(microphoneUsers: [String?], openRambleBusy: Bool = false, unidentifiedCall: Bool = false) {
        self.microphoneUsers = microphoneUsers
        self.openRambleBusy = openRambleBusy
        self.unidentifiedCall = unidentifiedCall
    }
}

/// Output transition from `CallDetectionPolicy.evaluate(_:)`.
public enum CallDetectionEvent: Sendable, Equatable {
    case none
    /// Present the unobtrusive "Record locally?" banner. `appName` is non-nil
    /// only when the microphone identifies one dedicated calling app.
    case present(appName: String?)
    case dismiss
}

/// Pure, deterministic state machine for botless call detection.
///
/// Wait for the same microphone source on consecutive polls. Switching
/// windows must neither relabel a call nor clear the user's dismissal.
public struct CallDetectionPolicy: Sendable {
    public static let dedicatedCallApps: [String: String] = [
        "us.zoom.xos": "Zoom",
        "com.microsoft.teams2": "Teams",
        "com.microsoft.teams": "Teams",
        "com.tinyspeck.slackmacgap": "Slack",
        "com.apple.FaceTime": "FaceTime",
        "ru.keepcoder.Telegram": "Telegram",
        "org.telegram.desktop": "Telegram",
        "com.tdesktop.Telegram": "Telegram",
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
    private var source: Source?
    private var snoozedApps = Set<String>()

    private struct Source: Equatable, Sendable {
        let apps: Set<String>
        let name: String?
    }

    public init(requiredConsecutiveTicks: Int = 2) {
        self.requiredConsecutiveTicks = max(1, requiredConsecutiveTicks)
    }

    public mutating func evaluate(_ signal: CallDetectionSignal) -> CallDetectionEvent {
        let next = Self.callSource(signal)
        let changed = next != source
        let dismiss = isPresented && (changed || signal.openRambleBusy)
        if changed {
            // An overlapping client must not make a snoozed call nag again.
            snoozedApps.formIntersection(next?.apps ?? [])
            source = next
            activeTicks = 0
            isPresented = false
        }
        if signal.openRambleBusy, next != nil { snooze() }
        guard let next, snoozedApps.isEmpty, !isPresented else {
            return dismiss ? .dismiss : .none
        }
        activeTicks += 1
        if activeTicks >= requiredConsecutiveTicks {
            isPresented = true
            return .present(appName: next.name)
        }
        return dismiss ? .dismiss : .none
    }

    public mutating func snooze() {
        isPresented = false
        snoozedApps = source?.apps ?? []
        activeTicks = 0
    }

    public mutating func reset() {
        self = Self(requiredConsecutiveTicks: requiredConsecutiveTicks)
    }

    /// Chromium and Electron can put either side of a call in an audio helper.
    static func appBundleID(for id: String) -> String {
        let bundle = id.components(separatedBy: ".helper.").first ?? id
        return bundle.hasSuffix(".helper") ? String(bundle.dropLast(".helper".count)) : bundle
    }

    private static func callSource(_ signal: CallDetectionSignal) -> Source? {
        if signal.unidentifiedCall { return Source(apps: ["unknown"], name: nil) }
        var apps = Set<String>()
        var hasUnknown = false
        for id in signal.microphoneUsers {
            guard let id else { hasUnknown = true; continue }
            let base = appBundleID(for: id)
            // A second, identified recorder (e.g. Codex dictation) is not
            // evidence of a call, even while a messenger retains its input.
            if let name = dedicatedCallApps[base] {
                apps.insert(name)
            } else if browserBundleIDs.contains(base) {
                apps.insert(base)
            } else {
                return nil
            }
        }
        guard !apps.isEmpty else { return nil }
        let name = apps.count == 1 && !hasUnknown ? apps.first : nil
        return Source(apps: apps, name: name.flatMap { browserBundleIDs.contains($0) ? nil : $0 })
    }
}

/// Watches locally for active conferencing calls, on by default.
///
/// Zero bots, zero calendar access, zero audio captured until the user clicks
/// Record. When the person turns it off, no timer exists at all.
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
        wake()
    }

    /// Nobody can see the offer now. What is known of the call stays, so a
    /// call that was waved away is not offered again when the person is back.
    func rest() {
        timer?.invalidate()
        timer = nil
    }

    /// Goes on after `rest()`. Does nothing while the offer is turned off.
    func wake() {
        guard onPresent != nil, timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: pollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tick()
            }
        }
        // An offer may come a little later; macOS then wakes the processor
        // once for us and for others.
        timer?.tolerance = pollInterval / 3
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        autoDismissTask?.cancel()
        autoDismissTask = nil
        let wasPresented = policy.isPresented
        policy.reset()
        if wasPresented { onDismiss?() }
        onPresent = nil
        onDismiss = nil
        isOpenRambleBusy = nil
    }

    func dismissCurrentCall() {
        autoDismissTask?.cancel()
        autoDismissTask = nil
        policy.snooze()
        onDismiss?()
    }

    /// The audio system answers each question from another process, and on a
    /// busy Mac it takes its time. The main thread, which hears the dictation
    /// key, must not wait for it.
    private static let queue = DispatchQueue(label: "is.waiwai.dictation.call-detector", qos: .utility)
    private var isLooking = false

    private func tick() {
        guard isRunning, !isLooking else { return }
        isLooking = true
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        Self.queue.async { [weak self] in
            let microphoneUsers: [String?]
            let possibleCall: Bool
            if #available(macOS 14.2, *) {
                microphoneUsers = AudioInputDevices.microphoneUsers()
                possibleCall = false
            } else {
                // Older macOS only reports device activity. Never guess a name.
                microphoneUsers = []
                possibleCall = CallDetectionPolicy.dedicatedCallApps[front] != nil
                    && AudioInputDevices.isAnyMicrophoneActive()
            }
            Task { @MainActor [weak self] in
                self?.judge(microphoneUsers, possibleCall: possibleCall)
            }
        }
    }

    private func judge(_ microphoneUsers: [String?], possibleCall: Bool) {
        isLooking = false
        // Turned off, or nobody there any more, while the system answered.
        guard isRunning else { return }
        let event = policy.evaluate(CallDetectionSignal(
            microphoneUsers: microphoneUsers,
            openRambleBusy: isOpenRambleBusy?() ?? false,
            unidentifiedCall: possibleCall
        ))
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
