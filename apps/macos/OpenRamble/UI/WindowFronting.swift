import AppKit

/// Bring a just-opened window in front of every other application.
///
/// OpenRamble launches with `LSUIElement`, so macOS does not always raise its
/// windows on its own — especially when the user runs it in the menu bar alone.
/// `NSApp.activate()` alone is not enough either: SwiftUI creates a window
/// *after* the menu action returns, so activation lands on an app that has no
/// window yet, and the window then appears behind whatever the person was just
/// working in.
///
/// So the raise has to wait for the window to exist, and activation policy has
/// to follow both open (or minimized) windows and the user's chosen
/// `AppPresence`. Every policy decision lives in `WindowRaiser` and
/// `DockMenuPolicy` so `WindowRaiserTests` and `AppPresenceTests` pin it
/// without needing a window server.
@MainActor
protocol Raisable {
    /// Whether this window is one the person can work in (visible or minimized).
    ///
    /// Main-capable is the honest criterion: the dictation panel and HUDs are
    /// borderless non-activating `NSPanel`s and can never become main, so they
    /// are excluded by construction. What is left is the one window and what
    /// others put in front of the person, such as the question about an update.
    var isRaisableWindow: Bool { get }
    /// Whether the window is currently minimized in the Dock.
    var isMiniaturizedWindow: Bool { get }
    /// Un-minimize if needed, put it in front, and make it key.
    func raiseToFront()
}

extension Raisable {
    var isMiniaturizedWindow: Bool { false }
}

extension NSWindow: Raisable {
    var isRaisableWindow: Bool { canBecomeMain && (isVisible || isMiniaturized) }
    var isMiniaturizedWindow: Bool { isMiniaturized }

    func raiseToFront() {
        if isMiniaturized {
            deminiaturize(nil)
        }
        // `orderFrontRegardless` is the part that works from an accessory app
        // whose activation may still be a moment away.
        orderFrontRegardless()
        makeKeyAndOrderFront(nil)
    }
}

/// Pure rules for window raising, activation policy, and reopening via the app icon.
@MainActor
enum WindowRaiser {
    /// How many turns to look before giving up. Far longer than SwiftUI needs;
    /// the cap exists so a window that never appears cannot leave anything
    /// looking forever — "nothing ticks at rest" applies here too.
    static let maximumAttempts = 10

    enum Step: Equatable {
        /// Found and raised — stop.
        case raised
        /// Not there yet — look again on the next turn.
        case retry
        /// Out of attempts. Nothing raised, nothing left running.
        case giveUp
    }

    /// What clicking OpenRamble's app icon (Dock, Applications, Spotlight,
    /// Launchpad) should do while OpenRamble is already running.
    enum ReopenAction: Equatable {
        /// A window is open or minimized — surface it, with the page it has.
        case raiseExisting
        /// None is, and the first run is not finished — open it on Welcome.
        case openWelcome
        /// None is — open it on Home.
        case openRamble
    }

    /// Which activation policy suits this set of windows and idle presence.
    ///
    /// Any open (or minimized) main-capable window needs `.regular` so macOS
    /// grants activation and keeps the window reachable. Once no windows
    /// remain, the policy falls back to whatever the person chose in Settings.
    static func policy(
        for windows: [any Raisable],
        presence: AppPresence = .menuBar
    ) -> NSApplication.ActivationPolicy {
        if windows.contains(where: \.isRaisableWindow) || presence.showsDockIcon {
            return .regular
        }
        return .accessory
    }

    /// Decide what a reopen event should open or surface.
    static func reopenAction(
        onboardingCompleted: Bool,
        windows: [any Raisable]
    ) -> ReopenAction {
        if windows.contains(where: \.isRaisableWindow) { return .raiseExisting }
        return onboardingCompleted ? .openRamble : .openWelcome
    }

    /// Bring existing main windows forward on app reopen.
    ///
    /// Matches standard macOS Dock-click behavior: if any window is already
    /// visible, raise visible windows and leave intentionally minimized ones in
    /// the Dock; if every main window is minimized, deminiaturize them.
    @discardableResult
    static func raiseExisting(windows: [any Raisable]) -> Bool {
        let eligible = windows.filter(\.isRaisableWindow)
        guard !eligible.isEmpty else { return false }
        let visible = eligible.filter { !$0.isMiniaturizedWindow }
        let targets = visible.isEmpty ? eligible : visible
        targets.forEach { $0.raiseToFront() }
        return true
    }

    /// Match a SwiftUI `Window` scene ID against an `NSWindow.identifier`.
    ///
    /// SwiftUI uses the exact scene ID for single-instance `Window` scenes and
    /// `<id>-AppWindow-N` for multi-instance scenes; accepting both avoids
    /// brittle misses across macOS releases.
    static func matches(windowIdentifier: String?, sceneID: String) -> Bool {
        guard let windowIdentifier else { return false }
        return windowIdentifier == sceneID || windowIdentifier.hasPrefix("\(sceneID)-")
    }

    /// Delay before the next lookup attempt, in milliseconds, or `nil` when
    /// attempts are exhausted. The first few turns run immediately on the next
    /// run-loop pass; later attempts wait a short frame budget so a window
    /// created after menu dismissal is still caught.
    static func retryDelayMilliseconds(forAttempt attempt: Int) -> Int? {
        guard attempt + 1 < maximumAttempts else { return nil }
        return attempt < 4 ? 0 : 25
    }

    /// One attempt. Pure, so the rule is testable without a window server.
    @discardableResult
    static func step(
        windows: [any Raisable],
        attempt: Int,
        maximumAttempts: Int = maximumAttempts
    ) -> Step {
        let raisable = windows.filter(\.isRaisableWindow)
        guard raisable.isEmpty else {
            raisable.forEach { $0.raiseToFront() }
            return .raised
        }
        return attempt + 1 < maximumAttempts ? .retry : .giveUp
    }
}

/// Items offered when right-clicking OpenRamble's Dock icon: the window, and
/// what can be done to a recording from any app.
///
/// Pure data so tests pin every recording state without instantiating `NSMenu`.
enum DockMenuAction: Equatable {
    case openRamble
    case separator
    case startRecording
    case startScreenRecording
    case pauseRecording
    case resumeRecording
    case stopRecording
    case recordingStatus(String)
}

enum DockMenuPolicy {
    static func items(recordingState: AppState.MeetingState) -> [DockMenuAction] {
        var rows: [DockMenuAction] = [.openRamble, .separator]
        switch recordingState {
        case .idle:
            rows.append(contentsOf: [.startRecording, .startScreenRecording])
        case .recording:
            rows.append(contentsOf: [.pauseRecording, .stopRecording])
        case .paused:
            rows.append(contentsOf: [.resumeRecording, .stopRecording])
        case .starting:
            rows.append(.recordingStatus(L10n.tr("Starting recording")))
        case .stopping:
            rows.append(.recordingStatus(L10n.tr("Saving recording")))
        }
        return rows
    }
}

@MainActor
enum WindowFronting {
    /// Live only while a main window is open (or being raised), so the observer
    /// costs nothing when the app is idle in the background.
    private static var closeObserver: (any NSObjectProtocol)?

    /// Scene IDs currently being raised. Keeps activation `.regular` when some
    /// window closes while the requested one is still materializing.
    private static var pendingRaises: Set<String> = []

    /// Reads the user's current `AppPresence` whenever windows close or a raise
    /// finishes. Wired once at app launch by `AppDelegate`.
    static var idlePresence: (@MainActor () -> AppPresence)?

    /// Watch for the last window closing, and reconcile the activation policy.
    private static func observeWindowClosing() {
        guard closeObserver == nil else { return }
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: nil,
            queue: .main
        ) { notification in
            // The closing window is still in `NSApp.windows` and still reports
            // itself visible, so it has to be excluded by hand — otherwise the
            // app would stay in the Dock after its last window is gone when
            // running in menu-bar-only mode.
            //
            // Read here, on the notification's own queue (`.main`), so nothing
            // of the notification crosses into the task below.
            let closing = notification.object as? NSWindow
            Task { @MainActor in
                syncActivationPolicy(excluding: closing)
            }
        }
    }

    private static func stopObservingWindowClosing() {
        guard let closeObserver else { return }
        NotificationCenter.default.removeObserver(closeObserver)
        self.closeObserver = nil
    }

    /// Reconcile AppKit's activation policy with open windows and `presence`.
    ///
    /// Safe to call from tests where `NSApp` is `nil`, at launch from
    /// `applicationDidFinishLaunching`, when changing `AppPresence` in
    /// Settings, and when any window closes.
    static func syncActivationPolicy(
        presence: AppPresence? = nil,
        excluding closing: NSWindow? = nil
    ) {
        guard let app = NSApp else { return }
        let effectivePresence = presence ?? idlePresence?() ?? SettingsDefaults.presence
        let remaining = app.windows.filter { $0 !== closing }
        let hasRaisable = remaining.contains(where: \.isRaisableWindow)
        let target: NSApplication.ActivationPolicy = pendingRaises.isEmpty
            ? WindowRaiser.policy(for: remaining, presence: effectivePresence)
            : .regular

        if hasRaisable || !pendingRaises.isEmpty {
            observeWindowClosing()
        } else {
            stopObservingWindowClosing()
        }

        if app.activationPolicy() != target {
            app.setActivationPolicy(target)
        }
    }

    /// Surface already-open (or minimized) windows when the app is reopened.
    @discardableResult
    static func raiseExistingWindows() -> Bool {
        guard let app = NSApp else { return false }
        let promotedFromAccessory = app.activationPolicy() != .regular
        if promotedFromAccessory {
            app.setActivationPolicy(.regular)
        }
        observeWindowClosing()
        app.activate(ignoringOtherApps: true)
        let raised = WindowRaiser.raiseExisting(windows: app.windows)
        if raised, promotedFromAccessory {
            // Give WindowServer one run-loop turn after `.accessory -> .regular`
            // so the raise is never dropped during the policy transition.
            DispatchQueue.main.async {
                app.activate(ignoringOtherApps: true)
                WindowRaiser.raiseExisting(windows: app.windows)
            }
        }
        return raised
    }

    /// How things stand before the window comes forward, or nil when the person
    /// is in it already.
    static func visit(to id: String) -> WindowVisit? {
        guard let app = NSApp else { return nil }
        let isOpen = app.windows.contains {
            $0.isRaisableWindow && WindowRaiser.matches(windowIdentifier: $0.identifier?.rawValue, sceneID: id)
        }
        let front = NSWorkspace.shared.frontmostApplication
        let other = front == NSRunningApplication.current ? nil : front
        return isOpen && other == nil ? nil : WindowVisit(wasClosed: !isOpen, from: other)
    }

    /// Bring the requested window forward as soon as it exists.
    ///
    /// The app is activated on every attempt, not only on success: a person
    /// who clicked a menu item or app icon expects OpenRamble to be the front
    /// app even in the fraction of a second before its window materializes.
    static func raiseOpenedWindow(id: String, attempt: Int = 0) {
        guard let app = NSApp else { return }
        if attempt == 0 {
            pendingRaises.insert(id)
        }

        // The policy change is the part that works, and it is not decoration.
        //
        // Activation on macOS is cooperative: `activate` *asks* the app in
        // front to yield, and an accessory app — one with no Dock icon — is
        // not granted the front. A regular app is granted it, so the app
        // stays regular while any main window is open (and at rest whenever
        // `AppPresence.showsDockIcon` is true).
        let promotedFromAccessory = app.activationPolicy() != .regular
        if promotedFromAccessory {
            app.setActivationPolicy(.regular)
        }
        app.activate(ignoringOtherApps: true)
        observeWindowClosing()

        // Only the requested one: raising every window could cover it with the
        // question about an update.
        let windows = app.windows.filter {
            WindowRaiser.matches(windowIdentifier: $0.identifier?.rawValue, sceneID: id)
        }
        switch WindowRaiser.step(windows: windows, attempt: attempt) {
        case .raised:
            pendingRaises.remove(id)
            if promotedFromAccessory {
                DispatchQueue.main.async {
                    app.activate(ignoringOtherApps: true)
                    let refreshed = app.windows.filter {
                        WindowRaiser.matches(windowIdentifier: $0.identifier?.rawValue, sceneID: id)
                    }
                    WindowRaiser.step(windows: refreshed, attempt: 0)
                }
            }
            return
        case .giveUp:
            pendingRaises.remove(id)
            syncActivationPolicy()
            return
        case .retry:
            guard let delay = WindowRaiser.retryDelayMilliseconds(forAttempt: attempt) else {
                pendingRaises.remove(id)
                syncActivationPolicy()
                return
            }
            let next: @Sendable () -> Void = {
                Task { @MainActor in
                    raiseOpenedWindow(id: id, attempt: attempt + 1)
                }
            }
            if delay == 0 {
                DispatchQueue.main.async(execute: next)
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay), execute: next)
            }
        }
    }
}
